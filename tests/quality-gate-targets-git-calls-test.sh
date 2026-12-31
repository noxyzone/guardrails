#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TARGETS="$ROOT_DIR/scripts/quality-gate-targets.sh"
FIXTURE="$(mktemp -d)"
trap 'rm -rf -- "$FIXTURE"' EXIT

fail() {
    printf 'FAIL: %s\n' "$*" >&2
    exit 1
}

real_git="$(command -v git)"
git_count_bin="$FIXTURE/git-count-bin"
mkdir -p "$git_count_bin"
{
    printf '%s\n' '#!/usr/bin/env bash' 'set -euo pipefail'
    # shellcheck disable=SC2016
    printf 'printf "%%s\\n" "$*" >>"${GIT_CALL_LOG:?}"\n'
    printf 'exec %q "$@"\n' "$real_git"
} >"$git_count_bin/git"
chmod +x "$git_count_bin/git"

# gitの起動回数を数えながら対象一覧を作る。
run_targets() {
    local repo="$1"
    local kind="$2"
    local log="$3"
    shift 3
    : >"$log"
    GIT_CALL_LOG="$log" PATH="$git_count_bin:$PATH" \
        "$TARGETS" --repo "$repo" "$@" --kind "$kind" >"$FIXTURE/out.bin"
    wc -l <"$log" | tr -d ' '
}

assert_null_paths() {
    local output_file="$1"
    shift
    local expected_file="$FIXTURE/expected.txt"
    local actual_file="$FIXTURE/actual.txt"

    printf '%s\n' "$@" | LC_ALL=C sort >"$expected_file"
    tr '\0' '\n' <"$output_file" | LC_ALL=C sort >"$actual_file"
    cmp -s "$expected_file" "$actual_file" || {
        printf 'expected:\n' >&2
        cat "$expected_file" >&2
        printf 'actual:\n' >&2
        cat "$actual_file" >&2
        fail "target paths differ"
    }
}

# 削除file、symlink、submodule、空白・日本語・引用符・tabを含むpath、
# 拡張子の無いscript、fileからディレクトリへ変わるpathを1つの差分に含める。
repo="$FIXTURE/repo"
mkdir -p "$repo/Sources" "$repo/docs" "$repo/dir with space" "$repo/日本語"
git -C "$repo" init -q
git -C "$repo" config user.email fixture@example.invalid
git -C "$repo" config user.name Fixture
printf 'struct App {}\n' >"$repo/Sources/App.swift"
printf '# plain\n' >"$repo/docs/plain.md"
printf '# deleted\n' >"$repo/docs/deleted.md"
printf 'file at base\n' >"$repo/swap"
printf '#!/usr/bin/env bash\nexit 0\n' >"$repo/tool"
printf 'not a script\n' >"$repo/not-a-script"
git -C "$repo" add -- .
base_commit="$(printf 'base\n' | git -C "$repo" commit-tree "$(git -C "$repo" write-tree)")"

printf 'struct App { let value = 1 }\n' >"$repo/Sources/App.swift"
printf '# plain changed\n' >"$repo/docs/plain.md"
git -C "$repo" update-index --force-remove docs/deleted.md
rm -- "$repo/docs/deleted.md"
git -C "$repo" update-index --force-remove swap
rm -- "$repo/swap"
mkdir -p "$repo/swap"
printf '# inner\n' >"$repo/swap/inner.md"
printf '#!/usr/bin/env bash\nexit 0\n# changed\n' >"$repo/tool"
printf 'not a script\n# changed\n' >"$repo/not-a-script"
printf 'x\n' >"$repo/dir with space/file name.md"
printf 'x\n' >"$repo/日本語/資料.md"
printf 'x\n' >"$repo/quote\"file.txt"
printf 'x\n' >"$repo/"$'tab\tname.txt'
ln -s plain.md "$repo/docs/link.md"
git -C "$repo" add -- \
    Sources/App.swift \
    docs/plain.md \
    docs/link.md \
    swap/inner.md \
    tool \
    not-a-script \
    "dir with space/file name.md" \
    "日本語/資料.md" \
    'quote"file.txt' \
    $'tab\tname.txt'
# submodule(gitlink)は`git cat-file -e`と同じ判定にする。親repoにobjectが
# 無い通常のsubmoduleは対象外、objectが在るpathは従来どおり対象になる。
git -C "$repo" update-index --add --cacheinfo "160000,1111111111111111111111111111111111111111,vendor/sub"
git -C "$repo" update-index --add --cacheinfo "160000,$base_commit,vendor/local"
head_commit="$(printf 'head\n' | git -C "$repo" commit-tree "$(git -C "$repo" write-tree)" -p "$base_commit")"
changed=(--changed --base "$base_commit" --head "$head_commit")

"$TARGETS" --repo "$repo" "${changed[@]}" --kind any >"$FIXTURE/any.bin"
assert_null_paths "$FIXTURE/any.bin" \
    "Sources/App.swift" \
    "docs/plain.md" \
    "docs/link.md" \
    "swap" \
    "swap/inner.md" \
    "tool" \
    "not-a-script" \
    "dir with space/file name.md" \
    "日本語/資料.md" \
    'quote"file.txt' \
    "vendor/local" \
    $'tab\tname.txt'

"$TARGETS" --repo "$repo" "${changed[@]}" --kind gitleaks >"$FIXTURE/gitleaks.bin"
assert_null_paths "$FIXTURE/gitleaks.bin" \
    "Sources/App.swift" \
    "docs/plain.md" \
    "docs/link.md" \
    "swap" \
    "swap/inner.md" \
    "tool" \
    "not-a-script" \
    "dir with space/file name.md" \
    "日本語/資料.md" \
    'quote"file.txt' \
    "vendor/local" \
    $'tab\tname.txt'

# 拡張子の無いscriptは先頭行で判定し、先頭行がshebangでないfileは外す。
"$TARGETS" --repo "$repo" "${changed[@]}" --kind shell >"$FIXTURE/shell.bin"
assert_null_paths "$FIXTURE/shell.bin" "tool"

"$TARGETS" --repo "$repo" "${changed[@]}" --kind markdownlint >"$FIXTURE/markdownlint.bin"
assert_null_paths "$FIXTURE/markdownlint.bin" \
    "docs/plain.md" \
    "docs/link.md" \
    "swap/inner.md" \
    "dir with space/file name.md" \
    "日本語/資料.md"

"$TARGETS" --repo "$repo" "${changed[@]}" --kind swift >"$FIXTURE/swift.bin"
assert_null_paths "$FIXTURE/swift.bin" "Sources/App.swift"

"$TARGETS" --repo "$repo" "${changed[@]}" --kind text_spacing >"$FIXTURE/text-spacing.bin"
assert_null_paths "$FIXTURE/text-spacing.bin" \
    "docs/plain.md" \
    "docs/link.md" \
    "swap/inner.md" \
    "dir with space/file name.md" \
    "日本語/資料.md" \
    'quote"file.txt' \
    $'tab\tname.txt'

"$TARGETS" --repo "$repo" "${changed[@]}" --kind actionlint >"$FIXTURE/actionlint.bin"
[[ ! -s "$FIXTURE/actionlint.bin" ]] || fail "workflow以外の差分がactionlintの対象になってはならない"

# file一覧を読むgitが途中で失敗した時は、読めた分だけで進めず、全体を失敗にする。
# 一部を出力してから失敗するgitで、対象が黙って減らない事を確かめる。
failing_git_bin="$FIXTURE/failing-git-bin"
mkdir -p "$failing_git_bin"
{
    printf '%s\n' '#!/usr/bin/env bash' 'set -euo pipefail'
    printf 'real_git=%q\n' "$real_git"
    # shellcheck disable=SC2016
    printf '%s\n' \
        'if [[ " $* " == *"${FAIL_GIT_MATCH:?}"* ]]; then' \
        '    "$real_git" "$@" | head -c 120' \
        '    exit 128' \
        'fi' \
        'exec "$real_git" "$@"'
} >"$failing_git_bin/git"
chmod +x "$failing_git_bin/git"

assert_listing_failure() {
    local match="$1"
    local target_kind="$2"
    shift 2
    local status=0
    FAIL_GIT_MATCH="$match" PATH="$failing_git_bin:$PATH" \
        "$TARGETS" --repo "$repo" "$@" --kind "$target_kind" \
        >"$FIXTURE/failure.bin" 2>"$FIXTURE/failure.err" || status=$?
    [[ "$status" -eq 2 ]] ||
        fail "$target_kind: a failed git listing ($match) must exit 2 (got $status)"
    [[ ! -s "$FIXTURE/failure.bin" ]] ||
        fail "$target_kind: a failed git listing ($match) must not print partial targets"
    grep -Fq 'error: failed to list' "$FIXTURE/failure.err" ||
        fail "$target_kind: a failed git listing ($match) must be reported"
}

assert_listing_failure " ls-tree -r -t " any "${changed[@]}"
assert_listing_failure " ls-tree -r -t " gitleaks "${changed[@]}"
assert_listing_failure " ls-files -s " any --staged

# 起動回数がfile数に比例しない事。拡張子の無いscriptの数は変えずに、
# 対象にならないfileだけを増やす。
build_scale_repo() {
    local target="$1"
    local count="$2"
    local index=0
    mkdir -p "$target"
    git -C "$target" init -q
    git -C "$target" config user.email fixture@example.invalid
    git -C "$target" config user.name Fixture
    local base
    base="$(printf 'base\n' | git -C "$target" commit-tree "$(git -C "$target" write-tree)")"
    while ((index < count)); do
        printf 'struct Scale%s {}\n' "$index" >"$target/scale-$index.swift"
        printf '# scale %s\n' "$index" >"$target/scale-$index.md"
        index=$((index + 1))
    done
    printf '#!/usr/bin/env bash\nexit 0\n' >"$target/run-tool"
    git -C "$target" add -- .
    printf 'head\n' | git -C "$target" commit-tree "$(git -C "$target" write-tree)" -p "$base"
}

small_repo="$FIXTURE/scale-small"
large_repo="$FIXTURE/scale-large"
small_head="$(build_scale_repo "$small_repo" 2)"
large_head="$(build_scale_repo "$large_repo" 20)"

small_any_calls="$(run_targets "$small_repo" any "$FIXTURE/small-any.log" --changed --base "$small_head~1" --head "$small_head")"
large_any_calls="$(run_targets "$large_repo" any "$FIXTURE/large-any.log" --changed --base "$large_head~1" --head "$large_head")"
[[ "$small_any_calls" == "$large_any_calls" ]] ||
    fail "any: git calls must not grow with the number of changed files (small=$small_any_calls large=$large_any_calls)"
[[ "$small_any_calls" -le 8 ]] ||
    fail "any: git calls per run must stay small (got $small_any_calls)"

small_shell_calls="$(run_targets "$small_repo" shell "$FIXTURE/small-shell.log" --changed --base "$small_head~1" --head "$small_head")"
large_shell_calls="$(run_targets "$large_repo" shell "$FIXTURE/large-shell.log" --changed --base "$large_head~1" --head "$large_head")"
[[ "$small_shell_calls" == "$large_shell_calls" ]] ||
    fail "shell: git calls must not grow with the number of changed files (small=$small_shell_calls large=$large_shell_calls)"
[[ "$small_shell_calls" -le 10 ]] ||
    fail "shell: git calls per run must stay small (got $small_shell_calls)"

printf 'PASS\n'
