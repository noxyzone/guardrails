#!/usr/bin/env bash
set -euo pipefail

# SwiftLintはSourceKitの初期化に失敗すると、SourceKit依存ルールを警告1行だけ出して黙って
# 飛ばす（fail-open）。statement_positionとprint()/try?禁止custom ruleはSourceKit依存なので、
# 検出されないままゲートが通ることを防ぐ。共有設定と同じfixtureで実際に評価されることを
# 確認し、期待値（macOSと同じexpected-lint.txt）と一致しなければ失敗する。
# Linuxの静的バイナリはSourceKitを積まないため、この検査は必ず失敗する。

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="${SWIFTLINT_PREFLIGHT_CONFIG:-$ROOT_DIR/.swiftlint.yml}"
FIXTURE_DIR="${SWIFTLINT_PREFLIGHT_FIXTURE_DIR:-$ROOT_DIR/tests/fixtures/swift-tools-parity}"
SWIFTLINT="${SWIFTLINT_PREFLIGHT_BIN:-swiftlint}"

WORK_DIR=''
PREFLIGHT_OUTPUT=''
PREFLIGHT_STATUS=0

fail() {
    printf 'FAIL: %s\n' "$*" >&2
    exit 1
}

cleanup() {
    if [[ -n "$WORK_DIR" ]]; then
        rm -rf -- "$WORK_DIR"
    fi
}

lint_fixture() {
    PREFLIGHT_STATUS=0
    PREFLIGHT_OUTPUT="$(cd "$WORK_DIR" && "$SWIFTLINT" lint --reporter xcode --no-cache --force-exclude --config "$CONFIG" -- "$1" 2>&1)" || PREFLIGHT_STATUS=$?
}

main() {
    local expected_rules actual_rules

    if ! command -v "$SWIFTLINT" >/dev/null 2>&1; then
        fail "SwiftLintが見つからない: $SWIFTLINT"
    fi
    if [[ ! -f "$CONFIG" ]]; then
        fail "共有SwiftLint設定が見つからない: $CONFIG"
    fi
    if [[ ! -f "$FIXTURE_DIR/expected-lint.txt" ]]; then
        fail "SwiftLint期待値fixtureが見つからない: $FIXTURE_DIR/expected-lint.txt"
    fi

    WORK_DIR="$(mktemp -d)"
    trap cleanup EXIT
    cp "$FIXTURE_DIR/clean.txt" "$WORK_DIR/clean.swift"
    cp "$FIXTURE_DIR/violations.txt" "$WORK_DIR/violations.swift"

    # 期待するrule集合はmacOSとLinuxで同じfixture期待出力を正本にする。
    expected_rules="$(grep -E '^violations\.swift:[0-9]+:[0-9]+: (warning|error): ' "$FIXTURE_DIR/expected-lint.txt" |
        sed -E 's/^violations\.swift:[0-9]+:[0-9]+: (warning|error): \(([a-z_]+)\)$/\1 \2/' |
        LC_ALL=C sort)" || fail "SwiftLint期待値fixtureに違反行がない: $FIXTURE_DIR/expected-lint.txt"
    if [[ -z "$expected_rules" ]]; then
        fail "SwiftLint期待値fixtureに違反行がない: $FIXTURE_DIR/expected-lint.txt"
    fi

    lint_fixture clean.swift
    if ((PREFLIGHT_STATUS != 0)); then
        printf '%s\n' "$PREFLIGHT_OUTPUT" >&2
        fail '違反のないfixtureをSwiftLintが拒否した（SourceKit依存ルールの過剰検出）'
    fi

    lint_fixture violations.swift
    if ((PREFLIGHT_STATUS == 0)); then
        printf '%s\n' "$PREFLIGHT_OUTPUT" >&2
        fail '違反fixtureをSwiftLintが拒否しなかった'
    fi
    if printf '%s\n' "$PREFLIGHT_OUTPUT" | grep -Fq 'SourceKit-based rules will be skipped'; then
        printf '%s\n' "$PREFLIGHT_OUTPUT" >&2
        fail 'SourceKitが利用できずSourceKit依存ルールが無効化された（fail-open）。LinuxではSourceKit同梱の公式コンテナで実行すること'
    fi

    # 位置ではなくrule IDとseverityを比較する。位置の一致はパリティテストで固定する。
    actual_rules="$(printf '%s\n' "$PREFLIGHT_OUTPUT" |
        sed -nE 's/^.*violations\.swift:[0-9]+:[0-9]+: (warning|error): .* \(([a-z_]+)\)$/\1 \2/p' |
        LC_ALL=C sort)"
    if [[ "$actual_rules" != "$expected_rules" ]]; then
        printf '%s\n' "$PREFLIGHT_OUTPUT" >&2
        printf 'expected:\n%s\nactual:\n%s\n' "$expected_rules" "$actual_rules" >&2
        fail 'SourceKit依存ルールの評価結果が期待値と一致しない（fail-openの可能性）'
    fi

    printf 'PASS\n'
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
