#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORKFLOW="$ROOT_DIR/.github/workflows/tests.yml"
status=0

job_body() {
    awk -v job="$1" '
        /^  [a-z_]+:/ { active = ($0 == "  " job ":") }
        active { print }
    ' "$WORKFLOW"
}

require_text() {
    if ! grep -Fq -- "$2" <<<"$1"; then
        echo "FAIL: $3: $2" >&2
        status=1
    fi
}

unit_job="$(job_body unit_tests)"
real_job="$(job_body real_tool_tests)"
linux_job="$(job_body linux_vendored_tools)"
mac_job="$(job_body macos_vendored_tools)"
aggregate_job="$(job_body tests)"

require_text "$unit_job" "tests/vendored-macos-tools-runtime-test.sh | \\" 'unit tests must exclude macOS runtime tests'
require_text "$unit_job" "tests/vendored-linux-tools-runtime-test.sh | \\" 'unit tests must exclude Linux runtime tests'
require_text "$unit_job" "tests/swift-tools-parity-test.sh | \\" 'unit tests must exclude Swift tool parity tests'
require_text "$unit_job" "tests/typos-check-repo-config-test.sh | \\" 'unit tests must exclude real Typos tests'
require_text "$real_job" "tests/typos-check-repo-config-test.sh \\" 'real-tool tests must run the repository Typos test'
require_text "$linux_job" 'runs-on: ubuntu-latest' 'vendored Linux tools must run on Linux'
require_text "$linux_job" 'uses: actions/checkout@d23441a48e516b6c34aea4fa41551a30e30af803' 'Linux checkout must stay pinned'
require_text "$linux_job" 'persist-credentials: false' 'Linux checkout must not persist credentials'
require_text "$linux_job" 'lfs: true' 'Linux checkout must fetch vendored binaries'
require_text "$linux_job" './tests/vendored-linux-tools-runtime-test.sh' 'Linux job must execute its runtime test'
require_text "$linux_job" './tests/swift-tools-parity-test.sh' 'Linux job must execute the Swift tool parity test'
require_text "$mac_job" 'runs-on: macos-15' 'vendored tools must run on macOS'
require_text "$mac_job" 'uses: actions/checkout@d23441a48e516b6c34aea4fa41551a30e30af803' 'macOS checkout must stay pinned'
require_text "$mac_job" 'persist-credentials: false' 'macOS checkout must not persist credentials'
require_text "$mac_job" 'lfs: true' 'macOS checkout must fetch vendored binaries'
require_text "$mac_job" './tests/vendored-macos-tools-runtime-test.sh' 'macOS job must execute its runtime test'
require_text "$mac_job" './tests/swift-tools-parity-test.sh' 'macOS job must execute the Swift tool parity test'
require_text "$aggregate_job" '- linux_vendored_tools' 'aggregate must depend on Linux runtime tests'
require_text "$aggregate_job" '- macos_vendored_tools' 'aggregate must depend on macOS runtime tests'
# shellcheck disable=SC2016
require_text "$aggregate_job" '${{ needs.linux_vendored_tools.result }}' 'aggregate must require Linux success'
# shellcheck disable=SC2016
require_text "$aggregate_job" '${{ needs.macos_vendored_tools.result }}' 'aggregate must require macOS success'

# 各shell testは、既定のunitまたは明示されたreal/macのどれか1回だけ選ぶ。
reference_count() {
    printf '%s\n' "$1" | grep -oE 'tests/[[:alnum:]-]+\.sh' | awk -v path="$2" '
        $0 == path { count++ }
        END { print count + 0 }
    '
}

for test_path in "$ROOT_DIR"/tests/*.sh; do
    test_path="tests/${test_path##*/}"
    excluded="$(reference_count "$unit_job" "$test_path")"
    real="$(reference_count "$real_job" "$test_path")"
    linux="$(reference_count "$linux_job" "$test_path")"
    mac="$(reference_count "$mac_job" "$test_path")"
    unit=0
    if ((excluded == 0)); then
        unit=1
    fi
    # 同一testが両platformのvendored tools jobで走るのは、platform間の
    # 結果一致を固定するparity testだけに限る。unit/realとの重複は許さない。
    parity=0
    if ((mac == 1 && linux == 1 && real == 0 && excluded == 1)); then
        parity=1
    fi
    if ((excluded > 1 || (unit + real + mac + linux != 1 && parity != 1))); then
        echo "FAIL: test must be selected exactly once, or once per vendored-tools platform: $test_path (excluded=$excluded unit=$unit real=$real linux=$linux mac=$mac)" >&2
        status=1
    fi
    # unit_testsにはapt toolsしか入らない。実体のtreefmt・prettierを前提にするtestは、
    # それらを導入するreal_tool_testsだけに置く（NZ-940）。前提の書き方は、
    # toolを列挙する`for tool in`のguardと、個別の`command -v`の両方を見る。
    if grep -Eq '^[[:space:]]*for tool in (.*[[:space:]])?(treefmt|prettier)([[:space:]].*)?; do$' "$ROOT_DIR/$test_path" ||
        grep -Eq 'command -v[[:space:]]+(treefmt|prettier)([[:space:]]|$)' "$ROOT_DIR/$test_path"; then
        if ((excluded != 1 || real != 1)); then
            echo "FAIL: test that requires real treefmt/prettier must be excluded from unit_tests and listed in real_tool_tests: $test_path (excluded=$excluded real=$real)" >&2
            status=1
        fi
    fi
done

# shellcheck disable=SC2016
if grep -Eq '"\$ROOT_DIR/bin/macos-arm64/(swiftlint|swiftformat)" (version|--version)' "$ROOT_DIR/tests/quality-gates-guardrails-config-test.sh"; then
    echo 'FAIL: fixture-only tests must not execute macOS binaries' >&2
    status=1
fi

# shellcheck disable=SC2016
while IFS= read -r invocation; do
    require_text "$invocation" '--without-swiftformat' 'Linux real formatter tests must not require SwiftFormat'
done < <(grep -F '"$SCRIPT" --' "$ROOT_DIR/tests/treefmt-real-tools-test.sh")
# shellcheck disable=SC2016
require_text "$(<"$ROOT_DIR/tests/treefmt-real-tools-test.sh")" '"$SCRIPT" --write --without-swiftformat --repo "$CHECK_ONLY_REPO"' 'check-mode fixture must be formatted before the positive control'
# shellcheck disable=SC2016
if ! grep -Fxq '"$SCRIPT" --check --without-swiftformat --repo "$CHECK_ONLY_REPO" >/dev/null' "$ROOT_DIR/tests/treefmt-real-tools-test.sh"; then
    echo 'FAIL: formatted fixture must pass check mode without masking its exit status' >&2
    status=1
fi

if ((status != 0)); then
    exit "$status"
fi
echo 'PASS'
