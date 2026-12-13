#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# treefmtとprettierはガードレールCIとローカルpre-commitの前提toolである。
# 欠けたまま緑にすると、lockfile除外が壊れても検出できない。
for tool in treefmt prettier; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "FAIL: $tool が見つからないため、lockfileの整形除外を検証できない" >&2
        exit 1
    fi
done

FIXTURE="$(mktemp -d)"
trap 'rm -rf "$FIXTURE"' EXIT

mkdir -p "$FIXTURE/repo/apps/web"
git -C "$FIXTURE/repo" init -q
git -C "$FIXTURE/repo" config user.email fixture@example.com
git -C "$FIXTURE/repo" config user.name fixture

# lockfileはpackage managerとDependabotが生成する。整形差だけでゲートを落とさない。
# 実際にprettierのincludesに該当するのは package-lock.json・npm-shrinkwrap.json・
# pnpm-lock.yaml の3種である。残りの3種は将来includesが広がったときのための保険で、
# 現状でも報告されないことを例として置く。
printf 'lockfileVersion:   "9.0"\n\nimporters:\n    .:   {}\n' >"$FIXTURE/repo/pnpm-lock.yaml"
printf 'lockfileVersion:   "9.0"\n\nimporters:\n    .:   {}\n' >"$FIXTURE/repo/apps/web/pnpm-lock.yaml"
printf '{"name":   "fixture","lockfileVersion":   3}\n' >"$FIXTURE/repo/package-lock.json"
printf '{"packages":   {}}\n' >"$FIXTURE/repo/npm-shrinkwrap.json"
printf '{"packages":   []}\n' >"$FIXTURE/repo/composer.lock"
printf '{"pins":   []}\n' >"$FIXTURE/repo/Package.resolved"
printf 'packages:\n    http:   "1.0.0"\n' >"$FIXTURE/repo/pubspec.lock"

# 手書きの設定fileは引き続き整形対象である。
printf 'name:   fixture\non:   push\n' >"$FIXTURE/repo/config.yaml"

run_check() {
    (
        cd "$FIXTURE/repo"
        "$ROOT_DIR/scripts/treefmt-check.sh" --check --repo "$FIXTURE/repo"
    )
}

set +e
output="$(run_check 2>&1)"
status=$?
set -e
if [[ "$status" == "0" ]]; then
    echo "FAIL: 未整形の手書きYAMLがあるのにtreefmt-check.shが成功した" >&2
    printf '%s\n' "$output" >&2
    exit 1
fi
if ! grep -Fq 'config.yaml' <<<"$output"; then
    echo "FAIL: 未整形の手書きYAMLを報告しなかった" >&2
    printf '%s\n' "$output" >&2
    exit 1
fi
for lockfile in pnpm-lock.yaml package-lock.json npm-shrinkwrap.json composer.lock Package.resolved pubspec.lock; do
    if grep -Fq "$lockfile" <<<"$output"; then
        echo "FAIL: lockfileを整形対象として報告した: $lockfile" >&2
        printf '%s\n' "$output" >&2
        exit 1
    fi
done

prettier --config "$ROOT_DIR/prettier.cjs" --write "$FIXTURE/repo/config.yaml" >/dev/null
if ! run_check >/dev/null 2>&1; then
    echo "FAIL: 手書きYAMLを整形してもlockfile除外で成功しなかった" >&2
    run_check >&2 || true
    exit 1
fi

echo "PASS: prettier-lockfile-exclude"
