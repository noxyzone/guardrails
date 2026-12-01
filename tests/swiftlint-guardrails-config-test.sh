#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORKFLOW="$ROOT_DIR/.github/workflows/swiftlint.yml"
QUALITY_GATES_WORKFLOW="$ROOT_DIR/.github/workflows/quality-gates.yml"
CONFIG="$ROOT_DIR/.swiftlint.yml"
SWIFTLINT_SCRIPT="$ROOT_DIR/scripts/swiftlint.sh"
PREFLIGHT_SCRIPT="$ROOT_DIR/scripts/swiftlint-sourcekit-preflight.sh"
EXPECTED_IMAGE='ghcr.io/realm/swiftlint:0.63.2@sha256:8db376ff8a26e56fa506b56b8c70ea9c5583dc52d5746ce23b6c2c4d4ee00e31'

fail() {
    printf 'FAIL: %s\n' "$*" >&2
    exit 1
}

if ! rg -q 'repository: noxyzone/guardrails' "$WORKFLOW"; then
    echo "FAIL: SwiftLint workflow must checkout noxyzone/guardrails" >&2
    exit 1
fi

if ! rg -q -- '--config .guardrails/.swiftlint.yml' "$WORKFLOW"; then
    echo "FAIL: SwiftLint workflow must use .guardrails/.swiftlint.yml" >&2
    exit 1
fi

if ! rg -q -- '--force-exclude' "$WORKFLOW"; then
    echo "FAIL: SwiftLint workflow must honor .swiftlint.yml excluded paths for explicit file arguments" >&2
    exit 1
fi

for excluded in "':!:DerivedData/**'" "':!:.build/**'" "':!:build/**'"; do
    if ! rg -Fq "$excluded" "$WORKFLOW"; then
        echo "FAIL: SwiftLint workflow must filter excluded path before invoking SwiftLint: $excluded" >&2
        exit 1
    fi
done

if rg -q -- '--strict' "$WORKFLOW"; then
    echo "FAIL: SwiftLint workflow must not block every warning; promote banned warnings to errors in .swiftlint.yml" >&2
    exit 1
fi

for rule in no_print_call no_try_optional; do
    if ! awk -v rule="$rule" '
		$0 ~ "^  " rule ":" { in_rule = 1; next }
		in_rule && /^  [^[:space:]][^:]*:/ { in_rule = 0 }
		in_rule && /^[[:space:]]+severity:[[:space:]]+error$/ { found = 1 }
		END { exit found ? 0 : 1 }
	' "$CONFIG"; then
        echo "FAIL: SwiftLint custom rule must remain error severity: $rule" >&2
        exit 1
    fi
done

# SourceKitを積まない静的Linuxバイナリはstatement_positionとcustom ruleを黙って飛ばすため、
# SourceKit同梱の公式コンテナ経由の正規入口だけを使う。
if rg -q -- 'bin/linux-x86_64/swiftlint' "$WORKFLOW" "$QUALITY_GATES_WORKFLOW"; then
    fail 'SwiftゲートはSourceKitを積まない静的Linuxバイナリを使わず、scripts/swiftlint.sh を使う'
fi

if ! grep -Fq -- 'xargs bash .guardrails/scripts/swiftlint.sh lint --force-exclude --no-cache --config .guardrails/.swiftlint.yml' "$WORKFLOW"; then
    fail 'SwiftLint workflowはscripts/swiftlint.shを正規入口として実行する'
fi

if ! grep -Fq -- 'xargs -0 bash .guardrails/scripts/swiftlint.sh lint --force-exclude --no-cache --config .guardrails/.swiftlint.yml --' "$QUALITY_GATES_WORKFLOW"; then
    fail 'QualityGatesはscripts/swiftlint.shを正規入口として実行する'
fi

# (tag + digest)で公式imageの版と来歴を固定する。
if ! grep -Fq -- "SWIFTLINT_IMAGE='$EXPECTED_IMAGE'" "$SWIFTLINT_SCRIPT"; then
    fail "scripts/swiftlint.shは公式SwiftLint imageをtagとdigestで固定する: $EXPECTED_IMAGE"
fi
image_pins="$(rg -c 'ghcr\.io/realm/swiftlint:[0-9.]+@sha256:[0-9a-f]{64}' "$SWIFTLINT_SCRIPT" || true)"
if [[ "$image_pins" != '1' ]]; then
    fail 'scripts/swiftlint.shのimage参照は1か所に固定する'
fi

# ローカルとmacOSはvendoredバイナリ経路を維持する。
if ! grep -Fq -- 'bin/macos-arm64/swiftlint' "$SWIFTLINT_SCRIPT"; then
    fail 'scripts/swiftlint.shはmacOSでvendoredバイナリを維持する'
fi

# fail-open防止のcanary検査をlintより先に必須で通す。
if [[ ! -f "$PREFLIGHT_SCRIPT" ]]; then
    fail 'scripts/swiftlint-sourcekit-preflight.shが必要'
fi
if ! grep -Fq -- 'requires_sourcekit_preflight' "$SWIFTLINT_SCRIPT"; then
    fail 'scripts/swiftlint.shはlintの前にSourceKit依存ルールの検査を実行する'
fi
preflight_line="$(rg -n -F '    run_preflight' "$SWIFTLINT_SCRIPT" | head -n 1 | cut -d: -f1)"
swiftlint_line="$(rg -n -F 'run_swiftlint "$@"' "$SWIFTLINT_SCRIPT" | tail -n 1 | cut -d: -f1)"
if [[ -z "$preflight_line" || -z "$swiftlint_line" || "$preflight_line" -ge "$swiftlint_line" ]]; then
    fail 'scripts/swiftlint.shはSourceKit検査をlintより先に実行する'
fi

# 期待値はmacOSと同じfixtureの期待出力を正本にし、platform間で判定がずれないようにする。
if ! grep -Fq -- 'expected-lint.txt' "$PREFLIGHT_SCRIPT"; then
    fail 'SourceKit検査はmacOSと同じfixture期待出力を正本にする'
fi

if ! grep -Fq -- 'SourceKit-based rules will be skipped' "$PREFLIGHT_SCRIPT"; then
    fail 'SourceKit検査はfail-openの警告を検出して落ちる'
fi

echo "PASS"
