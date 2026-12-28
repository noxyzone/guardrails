#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# 欠けたまま緑にすると、xcframeworkの除外が壊れても検出できない。
for tool in treefmt prettier; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "FAIL: $tool が見つからないため、xcframeworkの整形除外を検証できない" >&2
        exit 1
    fi
done

FIXTURE="$(mktemp -d)"
trap 'rm -rf "$FIXTURE"' EXIT
REPO="$FIXTURE/repo"

mkdir -p "$REPO"
git -C "$REPO" init -q
cp "$ROOT_DIR/.prettierignore" "$REPO/.prettierignore"

# xcodebuild -create-xcframeworkの出力と同じく、tabで字下げしたplistを置く。
write_plist() {
    mkdir -p "$(dirname "$REPO/$1")"
    printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0">\n<dict>\n\t<key>CFBundlePackageType</key>\n\t<string>XFWK</string>\n</dict>\n</plist>\n' >"$REPO/$1"
}

excluded=(
    "Vendor/LibGit2/libgit2.xcframework/Info.plist"
    "Vendor/LibGit2/libgit2.xcframework/macos-arm64/Sample.framework/Info.plist"
    "Root.xcframework/Info.plist"
)
# 似た名前のfolderと、xcframeworkの隣にある自作のfileは対象に残す。
included=(
    "Vendor/LibGit2/Info.plist"
    "Vendor/LibGit2/libgit2.xcframework-notes/Info.plist"
    "Vendor/LibGit2/xcframework/Info.plist"
    "Vendor/LibGit2/libgit2.framework/Info.plist"
)
for path in "${excluded[@]}" "${included[@]}"; do
    write_plist "$path"
done

# GitZone（改名の後はNocturnalArc）が同梱するhighlight.jsの配布物は、記録したSHA-256と照合する（NZ-1304）。
excluded_scripts=()
included_scripts=()
add_highlight_scripts() {
    local folder="$1/Resources/Vendor/HighlightJS" prefix="$2"
    excluded_scripts+=(
        "$folder/$prefix-highlight-dart.min.js"
        "$folder/$prefix-highlight-dockerfile.min.js"
        "$folder/$prefix-highlight-groovy.min.js"
        "$folder/$prefix-highlight-scala.min.js"
        "$folder/$prefix-highlight.min.js"
    )
    # 一覧に無い名前と、ほかの場所の同じ名前は対象に残す。
    included_scripts+=(
        "$folder/$prefix-highlight-other.min.js"
        "$folder/own.js"
        "Sources/$prefix-highlight.min.js"
        "nested/$folder/$prefix-highlight.min.js"
    )
}
add_highlight_scripts GitZone gitzone
add_highlight_scripts NocturnalArc nocturnalarc
for path in "${excluded_scripts[@]}" "${included_scripts[@]}"; do
    mkdir -p "$(dirname "$REPO/$path")"
    printf 'var a=1;function b(){return a}' >"$REPO/$path"
done
excluded+=("${excluded_scripts[@]}")
included+=("${included_scripts[@]}")

run_check() {
    (
        cd "$REPO"
        "$ROOT_DIR/scripts/treefmt-check.sh" --check --repo "$REPO" -- "$1"
    )
}

prettier_ignored() {
    (
        cd "$REPO"
        prettier --config "$ROOT_DIR/prettier.cjs" --file-info "$1"
    ) | grep -Eq '"ignored": *true'
}

for path in "${excluded[@]}"; do
    if ! output="$(run_check "$path" 2>&1)"; then
        echo "FAIL: 整形しないfileをtreefmtの対象にした: $path" >&2
        printf '%s\n' "$output" >&2
        exit 1
    fi
    if ! prettier_ignored "$path"; then
        echo "FAIL: 整形しないfileを.prettierignoreで除外していない: $path" >&2
        exit 1
    fi
done

for path in "${included[@]}"; do
    if output="$(run_check "$path" 2>&1)"; then
        echo "FAIL: 自作のfileをtreefmtの対象から外した: $path" >&2
        exit 1
    fi
    if ! grep -Fq "$path" <<<"$output"; then
        echo "FAIL: 未整形の自作fileを報告しなかった: $path" >&2
        printf '%s\n' "$output" >&2
        exit 1
    fi
    if prettier_ignored "$path"; then
        echo "FAIL: 自作のfileを.prettierignoreで除外した: $path" >&2
        exit 1
    fi
done

# 除外は整形だけにとどめ、秘密の検査の対象には残す。
git -C "$REPO" add -A
"$ROOT_DIR/scripts/quality-gate-targets.sh" --repo "$REPO" --staged --kind gitleaks |
    tr '\0' '\n' >"$FIXTURE/gitleaks.txt"
for path in "${excluded[@]}"; do
    if ! grep -Fxq "$path" "$FIXTURE/gitleaks.txt"; then
        echo "FAIL: 整形しないfileを秘密の検査から外した: $path" >&2
        exit 1
    fi
done

echo "PASS: prettier-xcframework-exclude"
