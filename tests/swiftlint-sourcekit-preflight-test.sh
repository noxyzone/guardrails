#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PREFLIGHT="$ROOT_DIR/scripts/swiftlint-sourcekit-preflight.sh"

WORK="$(mktemp -d)"
trap 'rm -rf -- "$WORK"' EXIT
status=0

# 実物のSwiftLintに依存せず、SourceKit依存ルールが評価されない場合にfail-closedで
# 落ちることを固定する。stubはPATHの先頭に置き、SwiftLintの代わりに応答させる。
stub_path() {
    printf '%s/bin/swiftlint\n' "$WORK/$1"
}

expect_success() {
    local name="$1" message="$2" output rc=0

    output="$(PATH="$(dirname "$(stub_path "$name")"):$PATH" bash "$PREFLIGHT" 2>&1)" || rc=$?
    if ((rc != 0)); then
        printf '%s\n' "$output" >&2
        printf 'FAIL: %s\n' "$message" >&2
        status=1
    fi
}

expect_failure() {
    local name="$1" message="$2" expected="$3" output rc=0

    output="$(PATH="$(dirname "$(stub_path "$name")"):$PATH" bash "$PREFLIGHT" 2>&1)" || rc=$?
    if ((rc == 0)); then
        printf '%s\n' "$output" >&2
        printf 'FAIL: %s\n' "$message" >&2
        status=1
        return
    fi
    if ! printf '%s\n' "$output" | grep -Fq -- "$expected"; then
        printf '%s\n' "$output" >&2
        printf 'FAIL: %s (期待する記述がない: %s)\n' "$message" "$expected" >&2
        status=1
    fi
}

mkdir -p "$WORK/evaluated/bin"
cat >"$(stub_path evaluated)" <<'STUB'
#!/usr/bin/env bash
set -uo pipefail
for arg in "$@"; do
    if [[ "$arg" == violations.swift ]]; then
        printf '%s\n' \
            'tmp/violations.swift:3:35: error: Force Cast Violation: message (force_cast)' \
            'tmp/violations.swift:4:9: error: print()禁止 Violation: message (no_print_call)' \
            'tmp/violations.swift:5:22: error: try?禁止 Violation: message (no_try_optional)' \
            'tmp/violations.swift:12:9: warning: Statement Position Violation: message (statement_position)'
        exit 2
    fi
done
exit 0
STUB
chmod +x "$(stub_path evaluated)"
expect_success evaluated 'SourceKit依存ルールを評価できたfixtureは通す'

mkdir -p "$WORK/sourcekit-skipped/bin"
cat >"$(stub_path sourcekit-skipped)" <<'STUB'
#!/usr/bin/env bash
set -uo pipefail
printf '%s\n' 'warning: SourceKit-based rules will be skipped because sourcekitd has failed.' >&2
for arg in "$@"; do
    if [[ "$arg" == violations.swift ]]; then
        printf '%s\n' 'tmp/violations.swift:3:35: error: Force Cast Violation: message (force_cast)'
        exit 2
    fi
done
exit 0
STUB
chmod +x "$(stub_path sourcekit-skipped)"
expect_failure sourcekit-skipped 'SourceKit依存ルールが無効化されたら失敗する' 'fail-open'

mkdir -p "$WORK/over-detected/bin"
cat >"$(stub_path over-detected)" <<'STUB'
#!/usr/bin/env bash
set -uo pipefail
for arg in "$@"; do
    if [[ "$arg" == clean.swift ]]; then
        printf '%s\n' 'tmp/clean.swift:1:1: error: Statement Position Violation: message (statement_position)'
        exit 2
    fi
    if [[ "$arg" == violations.swift ]]; then
        printf '%s\n' 'tmp/violations.swift:3:35: error: Force Cast Violation: message (force_cast)'
        exit 2
    fi
done
exit 0
STUB
chmod +x "$(stub_path over-detected)"
expect_failure over-detected '違反のないfixtureを拒否したら失敗する' '過剰検出'

mkdir -p "$WORK/accepted/bin"
cat >"$(stub_path accepted)" <<'STUB'
#!/usr/bin/env bash
set -uo pipefail
for arg in "$@"; do
    if [[ "$arg" == violations.swift ]]; then
        printf '%s\n' \
            'tmp/violations.swift:3:35: error: Force Cast Violation: message (force_cast)' \
            'tmp/violations.swift:4:9: error: print()禁止 Violation: message (no_print_call)' \
            'tmp/violations.swift:5:22: error: try?禁止 Violation: message (no_try_optional)' \
            'tmp/violations.swift:12:9: warning: Statement Position Violation: message (statement_position)'
    fi
done
exit 0
STUB
chmod +x "$(stub_path accepted)"
expect_failure accepted '違反fixtureを拒否しないSwiftLintは失敗する' '拒否しなかった'

if ((status != 0)); then
    exit "$status"
fi
echo 'PASS'
