#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CHECK_SCRIPT="$ROOT_DIR/scripts/gitleaks-check.sh"
FIXTURE="$(mktemp -d)"
trap 'rm -rf -- "$FIXTURE"' EXIT

fail() {
    printf 'FAIL: %s\n' "$*" >&2
    exit 1
}

if [[ ! -x "$CHECK_SCRIPT" ]]; then
    echo "FAIL: gitleaks-check.sh must exist and be executable" >&2
    exit 1
fi

git -C "$FIXTURE" init -q
printf 'safe\n' >"$FIXTURE/safe.txt"
git -C "$FIXTURE" add -- safe.txt
printf '%s\n' safe.txt >"$FIXTURE/files.txt"

# 呼ばれた引数を1行ずつ、走査対象のfolderを別fileへ記録し、reportを書く。
fake_bin="$FIXTURE/bin"
mkdir -p "$fake_bin"
# shellcheck disable=SC2016
printf '%s\n' \
    '#!/usr/bin/env bash' \
    'set -euo pipefail' \
    'printf "%s\n" "$*" >>"$FAKE_GITLEAKS_ARGS"' \
    'printf "%s\n" "$2" >>"$FAKE_GITLEAKS_TARGETS"' \
    'report=""' \
    'prev=""' \
    'for arg in "$@"; do' \
    '    if [[ "$prev" == "--report-path" ]]; then report="$arg"; fi' \
    '    prev="$arg"' \
    'done' \
    'if [[ -n "$report" ]]; then printf "[]" >"$report"; fi' \
    'exit 0' >"$fake_bin/gitleaks"
chmod +x "$fake_bin/gitleaks"

FAKE_GITLEAKS_ARGS="$FIXTURE/args.txt" \
    FAKE_GITLEAKS_TARGETS="$FIXTURE/targets.txt" \
    PATH="$fake_bin:$PATH" \
    "$CHECK_SCRIPT" --files-from "$FIXTURE/files.txt" --repo "$FIXTURE"

# 守りたい意味は「2つの設定の両方で必ず調べる」「redactする」「元のfile名を
# 引数に出さない」の3つ。まとめて1回ずつ調べる形でも、この3つは同じように要る。
if [[ "$(grep -c '^dir ' "$FIXTURE/args.txt")" -ne 2 ]]; then
    fail "gitleaks-check.sh must scan once per rule set"
fi
if ! grep -Fq -- '--redact' "$FIXTURE/args.txt"; then
    fail "gitleaks-check.sh must redact findings"
fi
if ! grep -Fq -- 'gitleaks-default.toml' "$FIXTURE/args.txt"; then
    fail "gitleaks-check.sh must use the default gitleaks config"
fi
if ! grep -Fq -- '.gitleaks.toml' "$FIXTURE/args.txt"; then
    fail "gitleaks-check.sh must use the shared gitleaks config"
fi
if ! grep -Fq -- '--report-format json' "$FIXTURE/args.txt" || ! grep -Fq -- '--report-path' "$FIXTURE/args.txt"; then
    fail "gitleaks-check.sh must read the reported files back through a JSON report"
fi
if grep -Fq -- 'safe.txt' "$FIXTURE/args.txt"; then
    fail "gitleaks-check.sh must not expose original file names as tool arguments"
fi
if grep -Fq -- 'safe.txt' "$FIXTURE/targets.txt"; then
    fail "gitleaks-check.sh must scan copies, not the original paths"
fi

if "$CHECK_SCRIPT" --repo "$FIXTURE" >/dev/null 2>"$FIXTURE/usage.err"; then
    fail "gitleaks-check.sh must require --files-from"
fi

# 複数fileのうち途中の2件だけが所見になる場合に、全体が失敗し、所見のpathが
# 入力順で出る。走査folderのpathにtmpやvendorを含めても除外されない。
finding_bin="$FIXTURE/finding-bin"
mkdir -p "$finding_bin"
# shellcheck disable=SC2016
printf '%s\n' \
    '#!/usr/bin/env bash' \
    'set -euo pipefail' \
    'targets="$2"' \
    'printf "%s\n" "$targets" >>"$FAKE_GITLEAKS_TARGETS"' \
    'report=""' \
    'prev=""' \
    'for arg in "$@"; do' \
    '    if [[ "$prev" == "--report-path" ]]; then report="$arg"; fi' \
    '    prev="$arg"' \
    'done' \
    'shopt -s nullglob' \
    'entries=()' \
    'for file in "$targets"/*; do' \
    '    if grep -Fq "leak-marker" "$file"; then' \
    '        entries+=("{\"File\":\"$file\"}")' \
    '    fi' \
    'done' \
    'if [[ "${#entries[@]}" -eq 0 ]]; then' \
    '    printf "[]" >"$report"' \
    '    exit 0' \
    'fi' \
    'joined=""' \
    'for entry in "${entries[@]}"; do' \
    '    if [[ -n "$joined" ]]; then joined="$joined,$entry"; else joined="$entry"; fi' \
    'done' \
    'printf "[%s]" "$joined" >"$report"' \
    'exit 1' >"$finding_bin/gitleaks"
chmod +x "$finding_bin/gitleaks"

finding_paths=(finding-1.txt finding-2.txt finding-3.txt finding-4.txt finding-5.txt)
finding_marked=(finding-2.txt finding-4.txt)
for finding_path in "${finding_paths[@]}"; do
    printf 'safe\n' >"$FIXTURE/$finding_path"
done
for finding_path in "${finding_marked[@]}"; do
    printf 'leak-marker\n' >"$FIXTURE/$finding_path"
done
git -C "$FIXTURE" add -- "${finding_paths[@]}"
printf '%s\n' "${finding_paths[@]}" >"$FIXTURE/finding-files.txt"
mkdir -p "$FIXTURE/tmp/vendor"
finding_status=0
TMPDIR="$FIXTURE/tmp/vendor" \
    FAKE_GITLEAKS_TARGETS="$FIXTURE/finding-targets.txt" \
    PATH="$finding_bin:$PATH" \
    "$CHECK_SCRIPT" --files-from "$FIXTURE/finding-files.txt" --repo "$FIXTURE" \
    >"$FIXTURE/finding.out" 2>"$FIXTURE/finding.err" || finding_status=$?
[[ "$finding_status" -ne 0 ]] || fail "a finding in the middle of the list must fail the whole run"
expected_findings="$(printf '%s\n' \
    'gitleaks default rule finding: finding-2.txt' \
    'gitleaks shared rule finding: finding-2.txt' \
    'gitleaks default rule finding: finding-4.txt' \
    'gitleaks shared rule finding: finding-4.txt')"
actual_findings="$(grep -F 'rule finding:' "$FIXTURE/finding.err" || true)"
[[ "$actual_findings" == "$expected_findings" ]] ||
    fail "findings must be reported once per path in input order (got: $actual_findings)"
grep -Fq -- 'tmp/vendor' "$FIXTURE/finding-targets.txt" ||
    fail "the scan folder must be the temporary folder named by TMPDIR"

# reportが無い・空・終了codeと件数の食い違い・0と1以外の終了は、すべて失敗にする。
broken_reports=(
    "missing:0:"
    "empty:0:empty"
    "mismatch:1:"
    "abnormal:2:"
)
for broken_case in "${broken_reports[@]}"; do
    broken_mode="${broken_case%%:*}"
    broken_rest="${broken_case#*:}"
    broken_status_code="${broken_rest%%:*}"
    broken_report_kind="${broken_rest#*:}"
    broken_bin="$FIXTURE/broken-$broken_mode"
    mkdir -p "$broken_bin"
    report_write=""
    # shellcheck disable=SC2016
    case "$broken_report_kind" in
    empty) report_write='if [[ -n "$report" ]]; then : >"$report"; fi' ;;
    *) report_write='if [[ -n "$report" ]]; then printf "[]" >"$report"; fi' ;;
    esac
    {
        # shellcheck disable=SC2016
        printf '%s\n' \
            '#!/usr/bin/env bash' \
            'set -euo pipefail' \
            'report=""' \
            'prev=""' \
            'for arg in "$@"; do' \
            '    if [[ "$prev" == "--report-path" ]]; then report="$arg"; fi' \
            '    prev="$arg"' \
            'done'
        if [[ "$broken_mode" == "missing" ]]; then
            printf '%s\n' 'exit 0'
        else
            printf '%s\n' "$report_write"
            printf 'exit %s\n' "$broken_status_code"
        fi
    } >"$broken_bin/gitleaks"
    chmod +x "$broken_bin/gitleaks"
    if PATH="$broken_bin:$PATH" \
        "$CHECK_SCRIPT" --files-from "$FIXTURE/files.txt" --repo "$FIXTURE" \
        >/dev/null 2>"$FIXTURE/broken-$broken_mode.err"; then
        fail "a $broken_mode gitleaks run must fail the check"
    fi
done

# 対象を写せない時は、走査せずに失敗する。
# rootで動いても同じ結果になるよう、権限ではなくcpの失敗で再現する。
printf 'unreadable\n' >"$FIXTURE/unreadable.txt"
git -C "$FIXTURE" add -- unreadable.txt
printf '%s\n' safe.txt unreadable.txt >"$FIXTURE/unreadable-files.txt"
failing_cp_bin="$FIXTURE/failing-cp-bin"
mkdir -p "$failing_cp_bin"
{
    printf '%s\n' '#!/usr/bin/env bash' 'set -euo pipefail'
    # shellcheck disable=SC2016
    printf '%s\n' '[[ "$1" != */unreadable.txt ]] || exit 1'
    printf 'exec %q "$@"\n' "$(command -v cp)"
} >"$failing_cp_bin/cp"
chmod +x "$failing_cp_bin/cp"
if PATH="$failing_cp_bin:$fake_bin:$PATH" \
    "$CHECK_SCRIPT" --files-from "$FIXTURE/unreadable-files.txt" --repo "$FIXTURE" \
    >/dev/null 2>"$FIXTURE/unreadable.err"; then
    fail "an unstaged gitleaks target must fail the check"
fi
grep -Fq 'failed to stage gitleaks target' "$FIXTURE/unreadable.err" ||
    fail "a staging failure must be reported"

echo "PASS"
