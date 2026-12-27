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
trap 'rm -f "$source_paths" "$filtered_paths" "$all_paths"' EXIT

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
    while IFS= read -r -d '' record; do
        [[ -n "$record" ]] || continue
        path="${record#*$'\t'}"
        [[ -n "$path" ]] || continue
        staged_index_paths["p_$path"]=1
    done < <(git -C "$repo" ls-files -s -z)
}

scope_path_exists() {
    local path="$1"
    case "$mode" in
    staged)
        load_staged_index_paths
        [[ -n "${staged_index_paths[p_$path]+x}" ]]
        ;;
    changed)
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
    changed) entry="$(git -C "$repo" ls-tree "$head" -- "$path")" ;;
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
