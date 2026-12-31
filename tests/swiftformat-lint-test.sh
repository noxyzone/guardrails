#!/usr/bin/env bash
set -euo pipefail

# scripts/swiftformat-lint.shが、対象を1つも落とさず、1ファイルずつ、決めた数までの同時実行で
# 検査し、1件の失敗でも全体を失敗にすることを、偽のswiftformatで確かめる。
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$ROOT_DIR/scripts/swiftformat-lint.sh"

fail() {
    printf 'FAIL: %s\n' "$*" >&2
    exit 1
}

WORK="$(mktemp -d)"
trap 'rm -rf -- "$WORK"' EXIT
mkdir -p "$WORK/bin" "$WORK/calls" "$WORK/running"

cat >"$WORK/bin/swiftformat" <<'FAKE'
#!/usr/bin/env bash
set -euo pipefail
call="$(mktemp "$FAKE_WORK/calls/call.XXXXXX")"
printf '%s\0' "$@" >"$call"
: >"$FAKE_WORK/running/$$"
running=("$FAKE_WORK"/running/*)
printf '%s\n' "${#running[@]}" >>"$FAKE_WORK/peaks"
sleep 0.1
rm -f -- "$FAKE_WORK/running/$$"
case "${!#}" in
*bad*)
    echo "bad.swift:1:1: error: (indent) fake violation" >&2
    exit 1
    ;;
*killed*) exit 255 ;;
esac
echo 'Running SwiftFormat...'
FAKE
chmod +x "$WORK/bin/swiftformat"
export FAKE_WORK="$WORK"
export PATH="$WORK/bin:$PATH"

reset_calls() {
    rm -rf -- "$WORK/calls" "$WORK/running" "$WORK/peaks"
    mkdir -p "$WORK/calls" "$WORK/running"
}

call_count() {
    find "$WORK/calls" -type f | wc -l | tr -d ' '
}

# 空白・改行・先頭のハイフンを含むpathも、1回に1つだけ、同じ引数で渡す。
targets="$WORK/targets.bin"
printf '%s\0' 'A.swift' 'dir/with space.swift' $'dir/with\nnewline.swift' '-dash.swift' 'E.swift' 'F.swift' >"$targets"
"$SCRIPT" --files-from "$targets" --config cfg --jobs 2 >"$WORK/ok.log" 2>&1 || {
    cat "$WORK/ok.log" >&2
    fail 'clean targets must pass'
}
[[ "$(call_count)" == 6 ]] || fail "each target must be linted exactly once (calls: $(call_count))"

expected="$WORK/expected.txt"
actual="$WORK/actual.txt"
while IFS= read -r -d '' path; do
    printf '%q\n' "--lint|--config|cfg|./$path"
done <"$targets" | LC_ALL=C sort >"$expected"
for call in "$WORK"/calls/*; do
    joined=""
    while IFS= read -r -d '' argument; do
        joined+="${joined:+|}$argument"
    done <"$call"
    printf '%q\n' "$joined"
done | LC_ALL=C sort >"$actual"
diff -u "$expected" "$actual" || fail 'arguments must match the previous invocation, one path per call'

peak="$(LC_ALL=C sort -n "$WORK/peaks" | tail -n 1)"
((peak <= 2)) || fail "no more than --jobs processes may run at once (peak: $peak)"
grep -Fq '6 files' "$WORK/ok.log" || fail 'the summary must state how many files were checked'

# 1件の失敗で全体を失敗にし、残りも検査し、理由を表示する。
for broken in bad killed; do
    reset_calls
    printf '%s\0' 'A.swift' "$broken.swift" 'C.swift' 'D.swift' >"$targets"
    status=0
    "$SCRIPT" --files-from "$targets" --config cfg --jobs 1 >"$WORK/$broken.log" 2>&1 || status=$?
    ((status != 0)) || fail "a failing file must fail the gate: $broken"
    [[ "$(call_count)" == 4 ]] || fail "files after a failure must still be checked: $broken"
    grep -Fq "$broken.swift" "$WORK/$broken.log" || fail "the failing path must be reported: $broken"
done
grep -Fq 'fake violation' "$WORK/bad.log" || fail 'the violation must be printed'

# 対象が空なら何も実行せず成功する。
reset_calls
: >"$targets"
"$SCRIPT" --files-from "$targets" --config cfg >/dev/null || fail 'an empty target list must pass'
[[ "$(call_count)" == 0 ]] || fail 'an empty target list must not start swiftformat'

# 一覧が読めない、末尾が欠けている、同時実行の数が不正、道具が無い場合は、合格にしない。
status=0
"$SCRIPT" --files-from "$WORK/missing.bin" --config cfg >/dev/null 2>&1 || status=$?
((status == 2)) || fail 'a missing target list must be an error'
printf 'A.swift' >"$targets"
status=0
"$SCRIPT" --files-from "$targets" --config cfg >/dev/null 2>&1 || status=$?
((status == 2)) || fail 'a target list without a trailing NUL must be an error'
printf 'A.swift\0' >"$targets"
for jobs in 0 x ''; do
    status=0
    "$SCRIPT" --files-from "$targets" --config cfg --jobs "$jobs" >/dev/null 2>&1 || status=$?
    ((status == 2)) || fail "invalid --jobs must be an error: '$jobs'"
done
status=0
PATH=/usr/bin:/bin "$SCRIPT" --files-from "$targets" --config cfg --jobs 1 >/dev/null 2>&1 || status=$?
((status != 0)) || fail 'a missing swiftformat must fail the gate'

echo 'PASS'
