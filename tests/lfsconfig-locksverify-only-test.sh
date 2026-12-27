#!/usr/bin/env bash
set -euo pipefail

# .lfsconfigに置けるのはlockの確認を外す設定だけにする（GUARDRAILS-ADR-0005）。
# lfs.allowincompletepushなどが入ると、LFSの本体が無いcommitを公開できてしまう。

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
EXPECTED='lfs.locksverify=false'

check_lfsconfig() {
    local actual
    actual="$(git config --file "$1" --no-includes --list 2>/dev/null)" || return 1
    [[ "$actual" == "$EXPECTED" ]]
}

tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/lfsconfig-test.XXXXXX")"
trap 'rm -rf "$tmp_dir"' EXIT

expect_rejected() {
    printf '%b' "$2" >"$tmp_dir/lfsconfig"
    if check_lfsconfig "$tmp_dir/lfsconfig"; then
        printf 'FAIL: 拒否するはずの.lfsconfigを通した: %s\n' "$1" >&2
        exit 1
    fi
}

printf '[lfs]\n\tlocksverify = false\n' >"$tmp_dir/lfsconfig"
if ! check_lfsconfig "$tmp_dir/lfsconfig"; then
    echo 'FAIL: 正しい.lfsconfigを拒否した' >&2
    exit 1
fi
expect_rejected '本体の無いpushを許す設定' '[lfs]\n\tlocksverify = false\n\tallowincompletepush = true\n'
expect_rejected '送り先の変更' '[lfs]\n\tlocksverify = false\n\turl = https://example.com/lfs\n'
expect_rejected '別fileの読み込み' '[include]\n\tpath = other\n[lfs]\n\tlocksverify = false\n'
expect_rejected '確認を有効にした値' '[lfs]\n\tlocksverify = true\n'
expect_rejected '空のfile' ''
expect_rejected '壊れたfile' '[lfs\n'

if ! check_lfsconfig "$ROOT_DIR/.lfsconfig"; then
    printf 'FAIL: .lfsconfigは%sの1行だけにする（GUARDRAILS-ADR-0005）\n' "$EXPECTED" >&2
    exit 1
fi

echo 'PASS'
