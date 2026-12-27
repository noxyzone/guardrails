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

repo="$FIXTURE/repo"
mkdir -p "$repo/Sources" "$repo/docs" "$repo/aidlc/spaces/default" "$repo/.codex/tools"
git -C "$repo" init -q
git -C "$repo" config user.email fixture@example.invalid
git -C "$repo" config user.name Fixture
printf 'struct Changed {}\n' >"$repo/Sources/Changed.swift"
printf 'struct Unchanged {}\n' >"$repo/Sources/Unchanged.swift"
printf '# Deleted\n' >"$repo/docs/deleted.md"
printf 'export const renamed = true;\n' >"$repo/rename-old.ts"
printf '# workflow record\n' >"$repo/aidlc/spaces/default/state.md"
printf 'export const managed = true;\n' >"$repo/.codex/tools/aidlc-state.ts"
git -C "$repo" add -- .
base_tree="$(git -C "$repo" write-tree)"
base_commit="$(printf 'base\n' | git -C "$repo" commit-tree "$base_tree")"

printf 'struct Changed { let value = 1 }\n' >"$repo/Sources/Changed.swift"
git -C "$repo" mv -- rename-old.ts $'rename\ttarget.ts'
git -C "$repo" update-index --force-remove docs/deleted.md
printf '# changed workflow record\n' >"$repo/aidlc/spaces/default/state.md"
printf 'export const managed = false;\n' >"$repo/.codex/tools/aidlc-state.ts"
git -C "$repo" add -- Sources/Changed.swift $'rename\ttarget.ts' aidlc/spaces/default/state.md .codex/tools/aidlc-state.ts
head_tree="$(git -C "$repo" write-tree)"
head_commit="$(printf 'head\n' | git -C "$repo" commit-tree "$head_tree" -p "$base_commit")"

changed_output="$FIXTURE/changed.bin"
"$TARGETS" --repo "$repo" --changed --base "$base_commit" --head "$head_commit" --kind any >"$changed_output"
assert_null_paths "$changed_output" \
    ".codex/tools/aidlc-state.ts" \
    "Sources/Changed.swift" \
    "aidlc/spaces/default/state.md" \
    $'rename\ttarget.ts'

git -C "$repo" reset -q
printf 'staged\n' >"$repo/staged.txt"
printf 'unstaged\n' >"$repo/unstaged.txt"
git -C "$repo" add -- staged.txt
staged_output="$FIXTURE/staged.bin"
"$TARGETS" --repo "$repo" --staged --kind any >"$staged_output"
assert_null_paths "$staged_output" "staged.txt"

oxlint_repo="$FIXTURE/oxlint-repo"
mkdir -p "$oxlint_repo"
git -C "$oxlint_repo" init -q
git -C "$oxlint_repo" config user.email fixture@example.invalid
git -C "$oxlint_repo" config user.name Fixture
printf 'export default [];\n' >"$oxlint_repo/eslint.config.js"
printf 'export const source = true;\n' >"$oxlint_repo/source.js"
git -C "$oxlint_repo" add -- eslint.config.js source.js
oxlint_output="$FIXTURE/oxlint.bin"
"$TARGETS" --repo "$oxlint_repo" --staged --kind oxlint >"$oxlint_output"
assert_null_paths "$oxlint_output" "source.js"

# Oxlintは*.min.jsを自分で外し、残りが0件だと終了1になるため、対象一覧に入れない。
minified_repo="$FIXTURE/minified-repo"
mkdir -p "$minified_repo/vendor"
git -C "$minified_repo" init -q
git -C "$minified_repo" config user.email fixture@example.invalid
git -C "$minified_repo" config user.name Fixture
minified_base_commit="$(printf 'base\n' | git -C "$minified_repo" commit-tree "$(git -C "$minified_repo" write-tree)")"
printf 'export const bundled=1;\n' >"$minified_repo/vendor/library.min.js"
git -C "$minified_repo" add -- vendor/library.min.js
minified_only_commit="$(printf 'minified\n' | git -C "$minified_repo" commit-tree "$(git -C "$minified_repo" write-tree)" -p "$minified_base_commit")"
minified_output="$FIXTURE/minified.bin"
minified_changed=(--changed --base "$minified_base_commit" --head "$minified_only_commit")

"$TARGETS" --repo "$minified_repo" --staged --kind oxlint >"$minified_output"
[[ ! -s "$minified_output" ]] || fail "staged minified JS must not reach Oxlint"
"$TARGETS" --repo "$minified_repo" --all --kind oxlint >"$minified_output"
[[ ! -s "$minified_output" ]] || fail "tracked minified JS must not reach Oxlint"
"$TARGETS" --repo "$minified_repo" "${minified_changed[@]}" --kind oxlint >"$minified_output"
[[ ! -s "$minified_output" ]] || fail "changed minified JS must not reach Oxlint"
"$ROOT_DIR/scripts/quality-gate-change-detection.sh" --repo "$minified_repo" "${minified_changed[@]}" --output "$FIXTURE/minified-detection.txt"
grep -Fxq 'oxlint=false' "$FIXTURE/minified-detection.txt" || fail "minified JS alone must not start the Oxlint step"

# 他の検査からは外さない。
for minified_kind in any gitleaks typos; do
    "$TARGETS" --repo "$minified_repo" --staged --kind "$minified_kind" >"$minified_output"
    assert_null_paths "$minified_output" "vendor/library.min.js"
done

printf 'export const source = 1;\n' >"$minified_repo/source.js"
printf 'export const admin = 1;\n' >"$minified_repo/admin.js"
printf 'export const min = 1;\n' >"$minified_repo/min.js"
git -C "$minified_repo" add -- source.js admin.js min.js
"$TARGETS" --repo "$minified_repo" --staged --kind oxlint >"$minified_output"
assert_null_paths "$minified_output" "admin.js" "min.js" "source.js"

go_repo="$FIXTURE/go-repo"
mkdir -p "$go_repo/cmd/app" "$go_repo/internal/sample"
git -C "$go_repo" init -q
git -C "$go_repo" config user.email fixture@example.invalid
git -C "$go_repo" config user.name Fixture
printf 'module example.invalid/fixture\n\ngo 1.25\n' >"$go_repo/go.mod"
printf 'package main\n\nfunc main() {}\n' >"$go_repo/cmd/app/main.go"
printf 'package sample\n' >"$go_repo/internal/sample/sample.go"
git -C "$go_repo" add -- .
go_base_tree="$(git -C "$go_repo" write-tree)"
go_base_commit="$(printf 'go base\n' | git -C "$go_repo" commit-tree "$go_base_tree")"
printf 'package main\n\nfunc main() { println("changed") }\n' >"$go_repo/cmd/app/main.go"
git -C "$go_repo" add -- cmd/app/main.go
go_head_tree="$(git -C "$go_repo" write-tree)"
go_head_commit="$(printf 'go head\n' | git -C "$go_repo" commit-tree "$go_head_tree" -p "$go_base_commit")"
go_changed_output="$FIXTURE/go-changed.bin"
"$TARGETS" --repo "$go_repo" --changed --base "$go_base_commit" --head "$go_head_commit" --kind gofmt >"$go_changed_output"
assert_null_paths "$go_changed_output" "cmd/app/main.go"

printf 'module example.invalid/fixture\n\ngo 1.25.1\n' >"$go_repo/go.mod"
git -C "$go_repo" add -- go.mod
go_config_tree="$(git -C "$go_repo" write-tree)"
go_config_commit="$(printf 'go config\n' | git -C "$go_repo" commit-tree "$go_config_tree" -p "$go_head_commit")"
go_config_output="$FIXTURE/go-config.bin"
"$TARGETS" --repo "$go_repo" --changed --base "$go_head_commit" --head "$go_config_commit" --kind gofmt >"$go_config_output"
assert_null_paths "$go_config_output" "cmd/app/main.go" "internal/sample/sample.go"

printf '#!/usr/bin/env bash\nexit 0\n' >"$repo/tool"
line_number=0
while [[ "$line_number" -lt 20000 ]]; do
    printf ': # padding %s\n' "$line_number" >>"$repo/tool"
    line_number=$((line_number + 1))
done
git -C "$repo" add -- tool
shell_output="$FIXTURE/shell.bin"
"$TARGETS" --repo "$repo" --staged --kind shell >"$shell_output"
assert_null_paths "$shell_output" "tool"

printf 'not a shell script\n' >"$repo/all-mode-tool"
git -C "$repo" add -- all-mode-tool
printf '#!/usr/bin/env bash\nexit 0\n' >"$repo/all-mode-tool"
all_shell_output="$FIXTURE/all-shell.bin"
"$TARGETS" --repo "$repo" --all --kind shell >"$all_shell_output"
assert_null_paths "$all_shell_output" "all-mode-tool" "tool"

# 同梱Gitの配布物はshellの対象からだけ外し、自作scriptと似た名前のpathは残す。
bundled_repo="$FIXTURE/bundled-git-repo"
bundled_vendor_paths=(
    "Vendor/BundledGit/2.54.0/Git/bin/git-tool"
    "Vendor/BundledGit/2.54.0/Git/libexec/git-core/helper.sh"
)
bundled_checked_paths=(
    "Other/Vendor/BundledGit/2.54.0/Git/tool.sh"
    "Vendor/BundledGit/2.54.0/Git-extra/tool.sh"
    "Vendor/BundledGit/2.54.0/build.sh"
    "Vendor/BundledGit/2.54.0/nested/Git/tool.sh"
    "Vendor/BundledGit/Git/tool.sh"
    "Vendor/BundledGitExtra/2.54.0/Git/tool.sh"
    "Vendor/Other/2.54.0/Git/tool.sh"
    "scripts/bundled-git.sh"
)
mkdir -p "$bundled_repo"
git -C "$bundled_repo" init -q
bundled_base_commit="$(printf 'base\n' | git -C "$bundled_repo" -c user.email=fixture@example.invalid -c user.name=Fixture commit-tree "$(git -C "$bundled_repo" write-tree)")"
for bundled_path in "${bundled_vendor_paths[@]}" "${bundled_checked_paths[@]}"; do
    mkdir -p "$bundled_repo/$(dirname "$bundled_path")"
    printf '#!/bin/sh\nexit 0\n' >"$bundled_repo/$bundled_path"
done
git -C "$bundled_repo" add -- .
bundled_head_commit="$(printf 'head\n' | git -C "$bundled_repo" -c user.email=fixture@example.invalid -c user.name=Fixture commit-tree "$(git -C "$bundled_repo" write-tree)" -p "$bundled_base_commit")"
bundled_output="$FIXTURE/bundled-git.bin"
assert_bundled_targets() {
    "$TARGETS" --repo "$bundled_repo" "$@" --kind shell >"$bundled_output"
    assert_null_paths "$bundled_output" "${bundled_checked_paths[@]}"
    local bundled_kind
    for bundled_kind in any gitleaks typos; do
        "$TARGETS" --repo "$bundled_repo" "$@" --kind "$bundled_kind" >"$bundled_output"
        assert_null_paths "$bundled_output" "${bundled_vendor_paths[@]}" "${bundled_checked_paths[@]}"
    done
}
assert_bundled_targets --staged
assert_bundled_targets --changed --base "$bundled_base_commit" --head "$bundled_head_commit"
assert_bundled_targets --all

git -C "$repo" add -- Sources/Changed.swift Sources/Unchanged.swift
swift_base_tree="$(git -C "$repo" write-tree)"
swift_base_commit="$(printf 'swift base\n' | git -C "$repo" commit-tree "$swift_base_tree")"
printf 'rules:\n' >"$repo/.swiftlint.yml"
git -C "$repo" add -- .swiftlint.yml
swift_config_tree="$(git -C "$repo" write-tree)"
swift_config_commit="$(printf 'swift config\n' | git -C "$repo" commit-tree "$swift_config_tree" -p "$swift_base_commit")"
swift_output="$FIXTURE/swift.bin"
"$TARGETS" --repo "$repo" --changed --base "$swift_base_commit" --head "$swift_config_commit" --kind swift >"$swift_output"
assert_null_paths "$swift_output" "Sources/Changed.swift" "Sources/Unchanged.swift"

git -C "$repo" read-tree "$swift_config_tree"
git -C "$repo" update-index --force-remove .swiftlint.yml
swift_config_deleted_tree="$(git -C "$repo" write-tree)"
swift_config_deleted_commit="$(
    printf 'swift config deleted\n' |
        git -C "$repo" commit-tree "$swift_config_deleted_tree" -p "$swift_config_commit"
)"
swift_config_deleted_output="$FIXTURE/swift-config-deleted.bin"
"$TARGETS" \
    --repo "$repo" \
    --changed \
    --base "$swift_config_commit" \
    --head "$swift_config_deleted_commit" \
    --kind swift >"$swift_config_deleted_output"
assert_null_paths "$swift_config_deleted_output" "Sources/Changed.swift" "Sources/Unchanged.swift"

git -C "$repo" read-tree --reset "$swift_config_commit"
git -C "$repo" update-index --force-remove .swiftlint.yml
swift_config_staged_deleted_output="$FIXTURE/swift-config-staged-deleted.bin"
"$TARGETS" --repo "$repo" --staged --kind swift >"$swift_config_staged_deleted_output"
assert_null_paths "$swift_config_staged_deleted_output" "Sources/Changed.swift" "Sources/Unchanged.swift"

diverged_repo="$FIXTURE/diverged-repo"
mkdir -p "$diverged_repo"
git -C "$diverged_repo" init -q
git -C "$diverged_repo" config user.email fixture@example.invalid
git -C "$diverged_repo" config user.name Fixture
printf 'ancestor\n' >"$diverged_repo/shared.txt"
printf 'ancestor\n' >"$diverged_repo/head.txt"
git -C "$diverged_repo" add -- shared.txt head.txt
ancestor_tree="$(git -C "$diverged_repo" write-tree)"
ancestor_commit="$(printf 'ancestor\n' | git -C "$diverged_repo" commit-tree "$ancestor_tree")"

printf 'base branch only\n' >"$diverged_repo/shared.txt"
git -C "$diverged_repo" add -- shared.txt
base_branch_tree="$(git -C "$diverged_repo" write-tree)"
base_branch_commit="$(printf 'base branch\n' | git -C "$diverged_repo" commit-tree "$base_branch_tree" -p "$ancestor_commit")"

git -C "$diverged_repo" read-tree "$ancestor_tree"
printf 'head branch only\n' >"$diverged_repo/head.txt"
git -C "$diverged_repo" add -- head.txt
head_branch_tree="$(git -C "$diverged_repo" write-tree)"
head_branch_commit="$(printf 'head branch\n' | git -C "$diverged_repo" commit-tree "$head_branch_tree" -p "$ancestor_commit")"
diverged_output="$FIXTURE/diverged.bin"
"$TARGETS" --repo "$diverged_repo" --changed --base "$base_branch_commit" --head "$head_branch_commit" --kind any >"$diverged_output"
assert_null_paths "$diverged_output" "head.txt"

direct_output="$FIXTURE/direct.bin"
"$TARGETS" \
    --repo "$diverged_repo" \
    --changed \
    --range-mode direct \
    --base "$base_branch_commit" \
    --head "$head_branch_commit" \
    --kind any >"$direct_output"
assert_null_paths "$direct_output" "head.txt" "shared.txt"

newline_path=$'docs/line\nbreak.md'
printf '# newline\n' >"$repo/$newline_path"
git -C "$repo" add -- "$newline_path"
if "$TARGETS" --repo "$repo" --staged --kind markdownlint >"$FIXTURE/newline.bin" 2>"$FIXTURE/newline.err"; then
    fail "newline paths must fail closed"
fi
grep -F 'path contains a newline' "$FIXTURE/newline.err" >/dev/null ||
    fail "newline path failure must explain the unsupported path"

if "$TARGETS" --repo "$repo" --staged --all --kind any >"$FIXTURE/conflicting-staged-all.bin" 2>/dev/null; then
    fail "staged and all modes must be mutually exclusive"
fi
if "$TARGETS" \
    --repo "$repo" \
    --changed \
    --all \
    --base "$base_commit" \
    --head "$head_commit" \
    --kind any >"$FIXTURE/conflicting-changed-all.bin" 2>/dev/null; then
    fail "changed and all modes must be mutually exclusive"
fi
if "$TARGETS" \
    --repo "$repo" \
    --staged \
    --changed \
    --base "$base_commit" \
    --head "$head_commit" \
    --kind any >"$FIXTURE/conflicting-staged-changed.bin" 2>/dev/null; then
    fail "staged and changed modes must be mutually exclusive"
fi

actionlint_repo="$FIXTURE/actionlint-repo"
mkdir -p "$actionlint_repo/.github/workflows"
git -C "$actionlint_repo" init -q
git -C "$actionlint_repo" config user.email fixture@example.invalid
git -C "$actionlint_repo" config user.name Fixture
printf 'name: Unchanged\non: push\njobs: {}\n' >"$actionlint_repo/.github/workflows/unchanged.yml"
printf 'name: Delete\non: push\njobs: {}\n' >"$actionlint_repo/.github/workflows/delete.yaml"
printf 'name: Rename\non: push\njobs: {}\n' >"$actionlint_repo/.github/workflows/rename.yml"
printf 'name: Nested\non: push\njobs: {}\n' >"$actionlint_repo/.github/workflows/nested.yml"
mkdir -p "$actionlint_repo/.github/workflows/nested"
printf 'name: Out of scope\non: push\njobs: {}\n' >"$actionlint_repo/.github/workflows/nested/outside.yml"
git -C "$actionlint_repo" add -- .
actionlint_base_tree="$(git -C "$actionlint_repo" write-tree)"
actionlint_base_commit="$(printf 'actionlint base\n' | git -C "$actionlint_repo" commit-tree "$actionlint_base_tree")"
printf 'name: Changed\non: pull_request\njobs: {}\n' >"$actionlint_repo/.github/workflows/changed.yaml"
git -C "$actionlint_repo" mv -- \
    .github/workflows/rename.yml \
    '.github/workflows/renamed workflow.yml'
git -C "$actionlint_repo" update-index --force-remove .github/workflows/delete.yaml
git -C "$actionlint_repo" add -- .github/workflows/changed.yaml '.github/workflows/renamed workflow.yml'
actionlint_head_tree="$(git -C "$actionlint_repo" write-tree)"
actionlint_head_commit="$(
    printf 'actionlint head\n' |
        git -C "$actionlint_repo" commit-tree "$actionlint_head_tree" -p "$actionlint_base_commit"
)"
actionlint_changed_output="$FIXTURE/actionlint-changed.bin"
"$TARGETS" \
    --repo "$actionlint_repo" \
    --changed \
    --base "$actionlint_base_commit" \
    --head "$actionlint_head_commit" \
    --kind actionlint >"$actionlint_changed_output"
assert_null_paths "$actionlint_changed_output" \
    ".github/workflows/changed.yaml" \
    ".github/workflows/renamed workflow.yml"

printf 'config-variables: null\n' >"$actionlint_repo/.github/actionlint.yaml"
git -C "$actionlint_repo" add -- .github/actionlint.yaml
actionlint_config_tree="$(git -C "$actionlint_repo" write-tree)"
actionlint_config_commit="$(
    printf 'actionlint config\n' |
        git -C "$actionlint_repo" commit-tree "$actionlint_config_tree" -p "$actionlint_head_commit"
)"
actionlint_config_output="$FIXTURE/actionlint-config.bin"
"$TARGETS" \
    --repo "$actionlint_repo" \
    --changed \
    --base "$actionlint_head_commit" \
    --head "$actionlint_config_commit" \
    --kind actionlint >"$actionlint_config_output"
assert_null_paths "$actionlint_config_output" \
    ".github/workflows/changed.yaml" \
    ".github/workflows/nested.yml" \
    ".github/workflows/renamed workflow.yml" \
    ".github/workflows/unchanged.yml"

printf 'config-variables: null\n' >"$actionlint_repo/.github/actionlint.yml"
git -C "$actionlint_repo" add -- .github/actionlint.yml
actionlint_yml_tree="$(git -C "$actionlint_repo" write-tree)"
actionlint_yml_commit="$(
    printf 'nonstandard actionlint config\n' |
        git -C "$actionlint_repo" commit-tree "$actionlint_yml_tree" -p "$actionlint_config_commit"
)"
actionlint_yml_output="$FIXTURE/actionlint-yml.bin"
"$TARGETS" \
    --repo "$actionlint_repo" \
    --changed \
    --base "$actionlint_config_commit" \
    --head "$actionlint_yml_commit" \
    --kind actionlint >"$actionlint_yml_output"
[[ ! -s "$actionlint_yml_output" ]] ||
    fail ".github/actionlint.yml must not expand scope without an explicit config-file contract"

yamllint_repo="$FIXTURE/yamllint-repo"
mkdir -p "$yamllint_repo/.github/workflows" "$yamllint_repo/config"
git -C "$yamllint_repo" init -q
git -C "$yamllint_repo" config user.email fixture@example.invalid
git -C "$yamllint_repo" config user.name Fixture
printf 'name: Unrelated\non: push\njobs: {}\n' >"$yamllint_repo/.github/workflows/unrelated.yml"
printf 'name: unchanged\n' >"$yamllint_repo/config/unchanged.yaml"
git -C "$yamllint_repo" add -- .
yamllint_base_tree="$(git -C "$yamllint_repo" write-tree)"
yamllint_base_commit="$(printf 'yamllint base\n' | git -C "$yamllint_repo" commit-tree "$yamllint_base_tree")"
printf 'name: Changed\non: pull_request\njobs: {}\n' >"$yamllint_repo/.github/workflows/unrelated.yml"
printf 'name: changed\n' >"$yamllint_repo/config/changed.yml"
git -C "$yamllint_repo" add -- .github/workflows/unrelated.yml config/changed.yml
yamllint_head_tree="$(git -C "$yamllint_repo" write-tree)"
yamllint_head_commit="$(
    printf 'yamllint head\n' |
        git -C "$yamllint_repo" commit-tree "$yamllint_head_tree" -p "$yamllint_base_commit"
)"
yamllint_output="$FIXTURE/yamllint.bin"
"$TARGETS" \
    --repo "$yamllint_repo" \
    --changed \
    --base "$yamllint_base_commit" \
    --head "$yamllint_head_commit" \
    --kind yamllint >"$yamllint_output"
assert_null_paths "$yamllint_output" "config/changed.yml"

printf 'rules:\n  document-start: disable\n' >"$yamllint_repo/.yamllint.yml"
git -C "$yamllint_repo" add -- .yamllint.yml
yamllint_config_tree="$(git -C "$yamllint_repo" write-tree)"
yamllint_config_commit="$(
    printf 'yamllint config\n' |
        git -C "$yamllint_repo" commit-tree "$yamllint_config_tree" -p "$yamllint_head_commit"
)"
yamllint_config_output="$FIXTURE/yamllint-config.bin"
"$TARGETS" \
    --repo "$yamllint_repo" \
    --changed \
    --base "$yamllint_head_commit" \
    --head "$yamllint_config_commit" \
    --kind yamllint >"$yamllint_config_output"
assert_null_paths "$yamllint_config_output" ".yamllint.yml" "config/changed.yml" "config/unchanged.yaml"

lockfile_repo="$FIXTURE/lockfile-repo"
mkdir -p "$lockfile_repo/Sources" "$lockfile_repo/.github/workflows"
git -C "$lockfile_repo" init -q
git -C "$lockfile_repo" config user.email fixture@example.invalid
git -C "$lockfile_repo" config user.name Fixture
printf 'export const ok = 1;\n' >"$lockfile_repo/app.ts"
printf 'name: CI\non: push\njobs: {}\n' >"$lockfile_repo/.github/workflows/ci.yml"
printf '{ "pins": [], "version": 2 }\n' >"$lockfile_repo/Package.resolved"
printf 'struct App {}\n' >"$lockfile_repo/Sources/App.swift"
git -C "$lockfile_repo" add -- .
lockfile_tree="$(git -C "$lockfile_repo" write-tree)"
lockfile_commit="$(printf 'lockfiles\n' | git -C "$lockfile_repo" commit-tree "$lockfile_tree")"

oxlint_output="$FIXTURE/oxlint.bin"
"$TARGETS" --repo "$lockfile_repo" --all --kind oxlint >"$oxlint_output"
assert_null_paths "$oxlint_output" "app.ts"

osv_output="$FIXTURE/osv.bin"
"$TARGETS" --repo "$lockfile_repo" --all --kind osv >"$osv_output"
assert_null_paths "$osv_output" "Package.resolved"

zizmor_output="$FIXTURE/zizmor.bin"
"$TARGETS" --repo "$lockfile_repo" --all --kind zizmor >"$zizmor_output"
assert_null_paths "$zizmor_output" ".github/workflows/ci.yml"

gitleaks_output="$FIXTURE/gitleaks.bin"
"$TARGETS" --repo "$lockfile_repo" --all --kind gitleaks >"$gitleaks_output"
assert_null_paths "$gitleaks_output" \
    ".github/workflows/ci.yml" \
    "Package.resolved" \
    "Sources/App.swift" \
    "app.ts"

printf 'rules: {}\n' >"$lockfile_repo/.oxlintrc.json"
git -C "$lockfile_repo" add -- .oxlintrc.json
oxlint_config_tree="$(git -C "$lockfile_repo" write-tree)"
oxlint_config_commit="$(
    printf 'oxlint config\n' |
        git -C "$lockfile_repo" commit-tree "$oxlint_config_tree" -p "$lockfile_commit"
)"
oxlint_config_output="$FIXTURE/oxlint-config.bin"
"$TARGETS" \
    --repo "$lockfile_repo" \
    --changed \
    --base "$lockfile_commit" \
    --head "$oxlint_config_commit" \
    --kind oxlint >"$oxlint_config_output"
assert_null_paths "$oxlint_config_output" "app.ts"

if "$TARGETS" --repo "$lockfile_repo" --all --kind eslint >/dev/null 2>"$FIXTURE/eslint-kind.err"; then
    fail "eslint kind must be removed"
fi
if "$TARGETS" --repo "$lockfile_repo" --all --kind secretlint >/dev/null 2>"$FIXTURE/secretlint-kind.err"; then
    fail "secretlint kind must be removed"
fi

# OSVのGo入力はindex/headのmanifest。sumだけの変更でもsnapshotへ含める。
osv_go_repo="$FIXTURE/osv-go-repo"
mkdir -p "$osv_go_repo/space module" "$osv_go_repo/second"
git -C "$osv_go_repo" init -q
git -C "$osv_go_repo" config user.email fixture@example.invalid
git -C "$osv_go_repo" config user.name Fixture
for module_dir in '' 'space module/' 'second/'; do
    printf 'module example.invalid/fixture\n\ngo 1.25\n' >"$osv_go_repo/${module_dir}go.mod"
    printf 'baseline\n' >"$osv_go_repo/${module_dir}go.sum"
done
git -C "$osv_go_repo" add -- .
osv_go_base_tree="$(git -C "$osv_go_repo" write-tree)"
osv_go_base="$(printf 'base\n' | git -C "$osv_go_repo" commit-tree "$osv_go_base_tree")"
git -C "$osv_go_repo" update-ref HEAD "$osv_go_base"
printf 'changed sum\n' >"$osv_go_repo/space module/go.sum"
printf 'unstaged manifest must not enter snapshot\n' >"$osv_go_repo/space module/go.mod"
git -C "$osv_go_repo" add -- 'space module/go.sum'
osv_go_output="$FIXTURE/osv-go.bin"
"$TARGETS" --repo "$osv_go_repo" --staged --kind osv >"$osv_go_output"
assert_null_paths "$osv_go_output" 'space module/go.mod'
# 本番と同じcheckout-indexで、WTでなく未変更index版の実bytesを展開する。
osv_snapshot="$FIXTURE/osv-snapshot"
mkdir -p "$osv_snapshot"
git -C "$osv_go_repo" checkout-index -z --stdin --prefix="$osv_snapshot/" <"$osv_go_output"
git -C "$osv_go_repo" show ':space module/go.mod' >"$FIXTURE/index-go.mod"
cmp -s "$FIXTURE/index-go.mod" "$osv_snapshot/space module/go.mod" || fail 'snapshot must use index manifest'
if cmp -s "$osv_go_repo/space module/go.mod" "$osv_snapshot/space module/go.mod"; then
    fail 'snapshot must not use unstaged manifest'
fi
osv_go_sum_tree="$(git -C "$osv_go_repo" write-tree)"
osv_go_sum_head="$(printf 'sum\n' | git -C "$osv_go_repo" commit-tree "$osv_go_sum_tree" -p "$osv_go_base")"
# headだけに存在するmanifestを使い、WT/indexからの補完を許さない。
git -C "$osv_go_repo" update-index --force-remove 'space module/go.mod'
"$TARGETS" --repo "$osv_go_repo" --changed --base "$osv_go_base" --head "$osv_go_sum_head" --kind osv >"$osv_go_output"
assert_null_paths "$osv_go_output" 'space module/go.mod'
osv_go_missing_tree="$(git -C "$osv_go_repo" write-tree)"
osv_go_missing_head="$(printf 'missing\n' | git -C "$osv_go_repo" commit-tree "$osv_go_missing_tree" -p "$osv_go_base")"
assert_osv_go_rejected() {
    local status=0
    "$TARGETS" --repo "$osv_go_repo" "$@" --kind osv >"$osv_go_output" 2>"$FIXTURE/osv-go.err" || status=$?
    [[ "$status" == 2 ]] || fail 'missing canonical Go manifest must exit 2'
}
assert_osv_go_rejected --staged
assert_osv_go_rejected --all
assert_osv_go_rejected --changed --base "$osv_go_base" --head "$osv_go_missing_head"
# WT自体にも存在しないcompanion。
mkdir -p "$osv_go_repo/orphan"
printf 'orphan sum\n' >"$osv_go_repo/orphan/go.sum"
git -C "$osv_go_repo" read-tree "$osv_go_base_tree"
git -C "$osv_go_repo" add -- orphan/go.sum
assert_osv_go_rejected --staged
git -C "$osv_go_repo" read-tree "$osv_go_base_tree"
# mod単独の変更。
printf 'module example.invalid/changed\n\ngo 1.25\n' >"$osv_go_repo/go.mod"
git -C "$osv_go_repo" add -- go.mod
"$TARGETS" --repo "$osv_go_repo" --staged --kind osv >"$osv_go_output"
assert_null_paths "$osv_go_output" 'go.mod'
# root/空白を含む複数module、mod+sumはGo入力だけ重複を抑止する。
for module_dir in '' 'space module/' 'second/'; do
    printf 'module example.invalid/changed\n\ngo 1.25\n' >"$osv_go_repo/${module_dir}go.mod"
    printf 'changed sum\n' >"$osv_go_repo/${module_dir}go.sum"
done
git -C "$osv_go_repo" add -- go.mod go.sum 'space module/go.mod' 'space module/go.sum' second/go.mod second/go.sum
"$TARGETS" --repo "$osv_go_repo" --staged --kind osv >"$osv_go_output"
assert_null_paths "$osv_go_output" 'go.mod' 'space module/go.mod' 'second/go.mod'
"$TARGETS" --repo "$osv_go_repo" --all --kind osv >"$osv_go_output"
assert_null_paths "$osv_go_output" 'go.mod' 'space module/go.mod' 'second/go.mod'

printf 'PASS: quality gate targets\n'
