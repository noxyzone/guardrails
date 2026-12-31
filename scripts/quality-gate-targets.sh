#!/usr/bin/env bash
set -euo pipefail

repo=""
mode=""
base=""
head=""
kind=""
range_mode="merge-base"

usage() {
    cat <<'USAGE' >&2
usage: quality-gate-targets.sh --repo PATH (--staged | --changed --base SHA --head SHA [--range-mode merge-base|direct] | --all) --kind KIND

Writes matching paths as a NUL-delimited stream. KIND is one of:
  any actionlint ast_grep gitleaks gofmt localization markdownlint osv oxlint ruff shell
  swift text_spacing treefmt_non_swift typos yamllint zizmor
USAGE
    exit 2
}

select_mode() {
    [[ -z "$mode" ]] || usage
    mode="$1"
}

while (($# > 0)); do
    case "$1" in
    --repo)
        (($# >= 2)) || usage
        repo="$2"
        shift 2
        ;;
    --staged)
        select_mode staged
        shift
        ;;
    --changed)
        select_mode changed
        shift
        ;;
    --all)
        select_mode all
        shift
        ;;
    --base)
        (($# >= 2)) || usage
        base="$2"
        shift 2
        ;;
    --head)
        (($# >= 2)) || usage
        head="$2"
        shift 2
        ;;
    --range-mode)
        (($# >= 2)) || usage
        range_mode="$2"
        shift 2
        ;;
    --kind)
        (($# >= 2)) || usage
        kind="$2"
        shift 2
        ;;
    *) usage ;;
    esac
done

[[ -n "$repo" && -n "$mode" && -n "$kind" ]] || usage
case "$kind" in
any | actionlint | ast_grep | gitleaks | gofmt | localization | markdownlint | osv | oxlint | ruff | shell | swift | text_spacing | treefmt_non_swift | typos | yamllint | zizmor) ;;
*) usage ;;
esac
if [[ "$mode" == "changed" && (-z "$base" || -z "$head") ]]; then
    usage
fi
case "$range_mode" in
direct | merge-base) ;;
*) usage ;;
esac
if [[ "$mode" != "changed" && "$range_mode" != "merge-base" ]]; then
    usage
fi
git -C "$repo" rev-parse --is-inside-work-tree >/dev/null 2>&1 || {
    printf 'error: --repo must identify a Git worktree: %s\n' "$repo" >&2
    exit 2
}

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source_paths="$(mktemp "${TMPDIR:-/tmp}/quality-gate-targets-source.XXXXXX")"
filtered_paths="$(mktemp "${TMPDIR:-/tmp}/quality-gate-targets-filtered.XXXXXX")"
all_paths="$(mktemp "${TMPDIR:-/tmp}/quality-gate-targets-all.XXXXXX")"
shebang_paths="$(mktemp "${TMPDIR:-/tmp}/quality-gate-targets-shebang.XXXXXX")"
listing_file="$(mktemp "${TMPDIR:-/tmp}/quality-gate-targets-listing.XXXXXX")"
trap 'rm -f "$source_paths" "$filtered_paths" "$all_paths" "$shebang_paths" "$listing_file"' EXIT

# file一覧はfileへ書き出し、gitの終了codeを確かめてから読む。途中で失敗した
# 一覧を読むと、読めなかった分が検査の対象から黙って外れるため、全体を失敗にする。
# 条件式の中から呼ばれるとerrexitが効かないので、ここで直接終了する。
write_listing() {
    local status=0
    git -C "$repo" "$@" >"$listing_file" || status=$?
    if [[ "$status" -ne 0 ]]; then
        printf 'error: failed to list %s targets (status %s)\n' "$mode" "$status" >&2
        exit 2
    fi
}

write_scope_paths() {
    local output="$1"
    case "$mode" in
    staged)
        git -C "$repo" -c core.quotepath=false diff -z --cached --name-only --diff-filter=ACMRTD -- >"$output"
        ;;
    changed)
        if [[ "$base" == "0000000000000000000000000000000000000000" ]]; then
            git -C "$repo" -c core.quotepath=false ls-tree -r --name-only -z "$head" -- >"$output"
        elif [[ "$range_mode" == "direct" ]]; then
            git -C "$repo" -c core.quotepath=false diff -z --name-only --diff-filter=ACMRTD "$base..$head" -- >"$output"
        else
            git -C "$repo" -c core.quotepath=false diff -z --name-only --diff-filter=ACMRTD "$base...$head" -- >"$output"
        fi
        ;;
    all)
        git -C "$repo" -c core.quotepath=false ls-files -z >"$output"
        ;;
    esac
}

# stagedのindex列挙を1回にまとめる。path単位でgitを起動すると、数千件の
# ステージで数十秒かかる。
declare -A staged_index_paths=()
staged_index_paths_loaded=0
load_staged_index_paths() {
    [[ "$staged_index_paths_loaded" -eq 0 ]] || return 0
    staged_index_paths_loaded=1
    local record path
    write_listing ls-files -s -z
    while IFS= read -r -d '' record; do
        [[ -n "$record" ]] || continue
        path="${record#*$'\t'}"
        [[ -n "$path" ]] || continue
        staged_index_paths["p_$path"]=1
    done <"$listing_file"
}

# headのtreeも1回にまとめる。path単位の`git cat-file -e`は数千fileの差分で
# 数十秒かかる。`git cat-file -e "$head:$path"`は手元のobject databaseに
# そのpathのobjectが在るかだけを見るため、tree(040000)は在り、gitlink(160000)は
# 親repoにobjectが無ければ在らない。ls-treeのmodeで同じ判定にし、gitlinkだけは
# objectの有無が結果を分けるので従来どおり`git cat-file -e`で確かめる。
declare -A head_tree_modes=()
head_tree_modes_loaded=0
load_head_tree_modes() {
    [[ "$head_tree_modes_loaded" -eq 0 ]] || return 0
    head_tree_modes_loaded=1
    local record meta path
    write_listing ls-tree -r -t -z --full-tree "$head"
    while IFS= read -r -d '' record; do
        [[ -n "$record" ]] || continue
        meta="${record%%$'\t'*}"
        path="${record#*$'\t'}"
        [[ -n "$path" ]] || continue
        head_tree_modes["p_$path"]="${meta%% *}"
    done <"$listing_file"
}

scope_path_exists() {
    local path="$1"
    local object_mode
    case "$mode" in
    staged)
        load_staged_index_paths
        [[ -n "${staged_index_paths[p_$path]+x}" ]]
        ;;
    changed)
        load_head_tree_modes
        object_mode="${head_tree_modes[p_$path]-}"
        [[ -n "$object_mode" ]] || return 1
        # gitlink(160000)は、親repoにそのobjectが在る場合だけ`git cat-file -e`が成功する。
        [[ "$object_mode" != "160000" ]] && return 0
        git -C "$repo" cat-file -e "$head:$path" 2>/dev/null
        ;;
    all)
        return 0
        ;;
    esac
}

write_all_paths() {
    local output="$1"
    case "$mode" in
    changed)
        git -C "$repo" -c core.quotepath=false ls-tree -r --name-only -z "$head" -- >"$output"
        ;;
    *)
        git -C "$repo" -c core.quotepath=false ls-files -z >"$output"
        ;;
    esac
}

is_scope_expansion_path() {
    local path="$1"
    case "$kind:$path" in
    actionlint:.github/actionlint.yaml | \
        ast_grep:sgconfig.yml | ast_grep:.sgconfig.yml | \
        gitleaks:.gitleaks.toml | gitleaks:.gitleaksignore | \
        gofmt:go.mod | \
        markdownlint:.markdownlintignore | markdownlint:.markdownlint-cli2.* | markdownlint:.markdownlint.json* | \
        osv:osv-scanner.toml | osv:osv-scanner.yaml | osv:osv-scanner.yml | osv:.osv-scanner.toml | \
        oxlint:.oxlintrc.json | oxlint:.oxlintrc.jsonc | oxlint:oxlint.config.json | oxlint:oxlint.config.jsonc | \
        ruff:pyproject.toml | ruff:ruff.toml | ruff:.ruff.toml | \
        shell:.shellcheckrc | \
        swift:.swiftformat | swift:.swiftlint.yml | swift:swiftlint.yml | \
        treefmt_non_swift:.editorconfig | treefmt_non_swift:.prettierignore | treefmt_non_swift:.prettierrc* | treefmt_non_swift:prettier.config.* | treefmt_non_swift:treefmt.toml | \
        typos:_typos.toml | typos:.typos.toml | typos:typos.toml | \
        yamllint:.yamllint | yamllint:.yamllint.yml | yamllint:.yamllint.yaml | \
        zizmor:.zizmor.yml | zizmor:zizmor.yml | zizmor:.github/zizmor.yml)
        return 0
        ;;
    esac
    return 1
}

# 拡張子の無いscriptの判定は、変更fileの数だけ`git show`を起動すると遅い。
# 先頭行の判定に必要なshebangをどこかに含むfileだけをgit grepで絞り込み、
# 実際の先頭行の判定は1fileずつ行う。git grepはpath数が増えても起動回数が
# 増えないよう、引数長で失敗しない範囲へ分けて起動する。
shebang_grep_batch_size=2000
declare -A shebang_candidates=()
shebang_candidates_loaded=0

collect_shebang_candidates() {
    local status=0
    local record
    : >"$shebang_paths"
    GIT_LITERAL_PATHSPECS=1 git -C "$repo" -c core.quotepath=false \
        grep -l -z -E -e '^#!.*(bash|sh|zsh|ksh|dash)([[:space:]]|$)' "$head" -- "$@" >"$shebang_paths" || status=$?
    case "$status" in
    0 | 1) ;;
    *)
        printf 'error: git grep failed while resolving shell script targets (status %s)\n' "$status" >&2
        exit 2
        ;;
    esac
    # revisionを渡したgit grepは`<revision>:<path>`を返すので、渡したrevisionの
    # 接頭辞だけを外す。path側の`:`はそのまま残す。
    while IFS= read -r -d '' record; do
        [[ -n "$record" ]] || continue
        record="${record#"$head":}"
        shebang_candidates["p_$record"]=1
    done <"$shebang_paths"
}

load_shebang_candidates() {
    [[ "$shebang_candidates_loaded" -eq 0 ]] || return 0
    shebang_candidates_loaded=1
    local -a pending=()
    local path
    while IFS= read -r -d '' path; do
        pending+=("$path")
        if ((${#pending[@]} >= shebang_grep_batch_size)); then
            collect_shebang_candidates "${pending[@]}"
            pending=()
        fi
    done <"$filtered_paths"
    if ((${#pending[@]} > 0)); then
        collect_shebang_candidates "${pending[@]}"
    fi
}

matches_kind() {
    local path="$1"
    local object
    local first_line
    case "$kind" in
    any | gitleaks | typos) return 0 ;;
    actionlint | zizmor) [[ "$path" =~ ^\.github/workflows/[^/]+\.(yaml|yml)$ ]] ;;
    ast_grep | swift) [[ "$path" == *.swift ]] ;;
    oxlint)
        [[ "${path##*/}" == eslint.config.* ]] && return 1
        # Oxlintは*.min.jsを自分で外し、残りが0件だと終了1になる。
        [[ "$path" == *.min.js ]] && return 1
        [[ "$path" =~ \.(cjs|js|mjs|ts|tsx)$ ]]
        ;;
    localization) [[ "$path" == *.swift || "$path" == *.xcstrings ]] ;;
    gofmt) [[ "$path" == *.go ]] ;;
    markdownlint) [[ "$path" == *.md ]] ;;
    osv)
        case "${path##*/}" in
        Cargo.lock | Gemfile.lock | Package.resolved | Pipfile.lock | Podfile.lock | bun.lock | bun.lockb | composer.lock | go.mod | go.sum | gradle.lockfile | mix.lock | npm-shrinkwrap.json | package-lock.json | pdm.lock | pnpm-lock.yaml | poetry.lock | pubspec.lock | uv.lock | yarn.lock) return 0 ;;
        *) return 1 ;;
        esac
        ;;
    ruff) [[ "$path" == *.py ]] ;;
    shell)
        # GitZoneが同梱するGitの配布物は、配布元のscriptを書き換えないため対象にしない。
        [[ "$path" =~ ^Vendor/BundledGit/[^/]+/Git/ ]] && return 1
        if [[ "$path" == *.sh ]]; then
            return 0
        fi
        if [[ "$mode" == "all" ]]; then
            first_line=""
            if ! IFS= read -r first_line <"$repo/$path"; then
                [[ -n "$first_line" ]] || return 1
            fi
        else
            if [[ "$mode" == "changed" ]]; then
                # 先頭行を読む対象は、shebangを含むfileだけへ1回のgit grepで絞る。
                # 判定そのものは従来どおり1fileずつ先頭行を読んで行う。
                load_shebang_candidates
                [[ -n "${shebang_candidates[p_$path]+x}" ]] || return 1
                object="$head:$path"
            else
                object=":$path"
            fi
            first_line=""
            if ! IFS= read -r first_line < <(git -C "$repo" show "$object" 2>/dev/null); then
                [[ -n "$first_line" ]] || return 1
            fi
        fi
        [[ "$first_line" =~ ^#!.*(bash|sh|zsh|ksh|dash)([[:space:]]|$) ]]
        ;;
    text_spacing) [[ "$path" =~ \.(css|html|json|jsonc|md|toml|txt|xcstrings|yaml|yml)$ ]] ;;
    treefmt_non_swift) [[ "$path" =~ \.(cjs|css|entitlements|html|ipynb|js|json|jsonc|md|mjs|plist|py|sh|svg|toml|ts|tsx|xcscheme|xcstrings|xctestplan|xcworkspacedata|xml|xsd|yaml|yml)$ ]] ;;
    yamllint) [[ "$path" =~ \.(yaml|yml)$ && ! "$path" =~ ^\.github/workflows/ ]] ;;
    esac
}

write_scope_paths "$source_paths"
"$script_dir/quality-gate-path-filter.sh" --repo "$repo" --null <"$source_paths" >"$filtered_paths"

expand_scope=0
while IFS= read -r -d '' path; do
    if [[ "$path" == *$'\n'* ]]; then
        printf 'error: path contains a newline and cannot be passed safely to quality gate tools: %q\n' "$path" >&2
        exit 2
    fi
    if is_scope_expansion_path "$path"; then
        expand_scope=1
    fi
done <"$filtered_paths"

if [[ "$expand_scope" == 1 ]]; then
    write_all_paths "$all_paths"
    "$script_dir/quality-gate-path-filter.sh" --repo "$repo" --null <"$all_paths" >"$filtered_paths"
fi

# checksumの変更も同じ正本のmanifestへ対応付け、snapshot入力へ含める。
go_manifest_exists() {
    local path="$1"
    local entry
    case "$mode" in
    changed)
        load_head_tree_modes
        case "${head_tree_modes[p_$path]-}" in
        '100644' | '100755') return 0 ;;
        *) return 1 ;;
        esac
        ;;
    *) entry="$(git -C "$repo" ls-files --stage -- "$path")" ;;
    esac
    case "$entry" in
    '100644 '* | '100755 '*) return 0 ;;
    *) return 1 ;;
    esac
}

go_manifest_paths=()
while IFS= read -r -d '' path; do
    if [[ "$path" == *$'\n'* ]]; then
        printf 'error: path contains a newline and cannot be passed safely to quality gate tools: %q\n' "$path" >&2
        exit 2
    fi
    if ! scope_path_exists "$path"; then
        continue
    fi
    if matches_kind "$path"; then
        if [[ "$kind" == osv && ("${path##*/}" == go.sum || "${path##*/}" == go.mod) ]]; then
            if [[ "${path##*/}" == go.sum ]]; then
                path="${path%go.sum}go.mod"
            fi
            if ! go_manifest_exists "$path"; then
                printf 'error: canonical Go manifest missing or non-regular: %s\n' "$path" >&2
                exit 2
            fi
            seen_go_manifest=0
            for go_manifest in "${go_manifest_paths[@]+"${go_manifest_paths[@]}"}"; do
                if [[ "$go_manifest" == "$path" ]]; then
                    seen_go_manifest=1
                    break
                fi
            done
            [[ "$seen_go_manifest" == 0 ]] || continue
            go_manifest_paths+=("$path")
        fi
        printf '%s\0' "$path"
    fi
done <"$filtered_paths"
