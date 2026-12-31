#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FIXTURE_DIR="$ROOT_DIR/tests/fixtures/swift-tools-parity"

fail() {
    printf 'FAIL: %s\n' "$*" >&2
    exit 1
}

case "$(uname -s)" in
Darwin) platform=macos-arm64 ;;
Linux) platform=linux-x86_64 ;;
*) fail "unsupported platform: $(uname -s)" ;;
esac

SWIFTFORMAT="$ROOT_DIR/bin/$platform/swiftformat"
# Linuxの静的SwiftLintバイナリはSourceKitを積まず、SourceKit依存ルールを黙って飛ばす。
# LinuxはSourceKit同梱の公式コンテナを実行するscripts/swiftlint.shを使い、macOSはvendored
# バイナリを使う。どちらもlint前に同じfixtureでSourceKit依存ルールの評価を検査する。
case "$platform" in
macos-arm64) SWIFTLINT=("$ROOT_DIR/bin/macos-arm64/swiftlint") ;;
linux-x86_64) SWIFTLINT=("$ROOT_DIR/scripts/swiftlint.sh") ;;
esac

WORK="$(mktemp -d)"
trap 'rm -rf -- "$WORK"' EXIT
WORK_PHYSICAL="$(cd "$WORK" && pwd -P)"

for fixture in clean violations format-ok format-bad; do
    cp "$FIXTURE_DIR/$fixture.txt" "$WORK/$fixture.swift"
done

# SwiftLint: 同じfixtureから同じ指摘列が出ることを両platformで固定する。
lint_status=0
lint_output="$(cd "$WORK" && "${SWIFTLINT[@]}" lint --reporter xcode --no-cache --force-exclude --config "$ROOT_DIR/.swiftlint.yml" -- clean.swift violations.swift 2>&1)" || lint_status=$?
if ((lint_status == 0)); then
    fail "SwiftLint must reject the violation fixture (exit $lint_status)"
fi

# メッセージ本文はlocaleやrule名の表記に依存するため比較せず、位置とrule IDで固定する。
# 出力順はSwiftLint内部のrule順に依存するため、並び替えてから比較する。
printf '%s\n' "$lint_output" |
    sed -e "s|$WORK_PHYSICAL/||g" -e "s|$WORK/||g" |
    grep -E '^[^ ].*:[0-9]+:[0-9]+: (warning|error): ' |
    sed -E 's/^([^:]+:[0-9]+:[0-9]+: (warning|error)): .* \(([a-z_]+)\)$/\1: (\3)/' |
    LC_ALL=C sort >"$WORK/actual-violations.txt" || true
printf '%s\n' "$lint_output" |
    grep -E '^Done linting! ' >"$WORK/actual-summary.txt" || true
cat "$WORK/actual-violations.txt" "$WORK/actual-summary.txt" >"$WORK/actual-lint.txt"

if ! diff -u "$FIXTURE_DIR/expected-lint.txt" "$WORK/actual-lint.txt"; then
    fail "SwiftLint output differs from the committed expectation on $platform"
fi

# SourceKit依存ruleの有効な集合を固定する。評価自体は上のfixtureで確認する。
# 共有設定で有効なSourceKit依存ruleを期待値として固定し、意図しない追加を検出する。
"${SWIFTLINT[@]}" rules --config "$ROOT_DIR/.swiftlint.yml" 2>/dev/null |
    awk -F '|' '
        NR > 3 {
            for (i = 2; i < NF; i++) gsub(/^[ \t]+|[ \t]+$/, "", $i)
            if ($5 == "yes" && $8 == "yes") print $2
        }
    ' | LC_ALL=C sort >"$WORK/actual-sourcekit-rules.txt" || true
if ! diff -u "$FIXTURE_DIR/expected-sourcekit-rules.txt" "$WORK/actual-sourcekit-rules.txt"; then
    fail "enabled SourceKit-dependent rules differ from the committed expectation on $platform"
fi

# SwiftFormat: 整形済みfixtureは通り、未整形fixtureは同じruleで落ちる。
if ! "$SWIFTFORMAT" --lint --config "$ROOT_DIR/.swiftformat" "$WORK/format-ok.swift" >"$WORK/format-ok.log" 2>&1; then
    cat "$WORK/format-ok.log" >&2
    fail "SwiftFormat must accept the formatted fixture on $platform"
fi

format_status=0
"$SWIFTFORMAT" --lint --config "$ROOT_DIR/.swiftformat" "$WORK/format-bad.swift" >"$WORK/format-bad.log" 2>&1 || format_status=$?
if ((format_status == 0)); then
    fail "SwiftFormat must reject the unformatted fixture on $platform"
fi
for rule in indent redundantReturn; do
    if ! grep -Fq "($rule)" "$WORK/format-bad.log"; then
        cat "$WORK/format-bad.log" >&2
        fail "SwiftFormat must report the $rule rule for the unformatted fixture on $platform"
    fi
done

# QualityGatesが呼ぶ台本も、実物のSwiftFormatで同じ合否と同じ指摘を返す。
mkdir "$WORK/tool"
ln -s "$SWIFTFORMAT" "$WORK/tool/swiftformat"
lint_targets() {
    printf '%s\0' "$@" >"$WORK/targets.bin"
    (cd "$WORK" && PATH="$WORK/tool:$PATH" "$ROOT_DIR/scripts/swiftformat-lint.sh" --files-from targets.bin --config "$ROOT_DIR/.swiftformat")
}
if ! lint_targets format-ok.swift >"$WORK/gate-ok.log" 2>&1; then
    cat "$WORK/gate-ok.log" >&2
    fail "swiftformat-lint.sh must accept the formatted fixture on $platform"
fi
if lint_targets format-bad.swift format-ok.swift >"$WORK/gate-bad.log" 2>&1; then
    fail "swiftformat-lint.sh must reject the unformatted fixture on $platform"
fi
for rule in indent redundantReturn; do
    if ! grep -Fq "($rule)" "$WORK/gate-bad.log"; then
        cat "$WORK/gate-bad.log" >&2
        fail "swiftformat-lint.sh must report the $rule rule on $platform"
    fi
done

echo 'PASS'
