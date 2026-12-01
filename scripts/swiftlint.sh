#!/usr/bin/env bash
set -euo pipefail

# 共有SwiftLint設定のSourceKit依存ルール（statement_positionとprint()/try?禁止custom rule）は、
# SourceKitを積まないLinuxの静的バイナリでは評価されず、SwiftLintは警告を1行出すだけで黙って
# 飛ばす。検出を弱めずにLinuxランナーへ移すため、LinuxはSourceKitを同梱する公式imageを
# digest固定で実行し、macOSはvendoredバイナリを実行する。
# どちらのplatformでもlintの前に同じfixtureでSourceKit依存ルールの評価を確認する（fail-closed）。
# imageと期待値の運用はGUARDRAILS-ADR-0004を参照する。

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PREFLIGHT_SCRIPT="$ROOT_DIR/scripts/swiftlint-sourcekit-preflight.sh"
# 公式SwiftLint imageはlibsourcekitdInProc.soとSwiftSyntaxを同梱する。静的Linuxバイナリとは
# 異なりSourceKit依存ルールを評価できる。更新時はdigestとパリティ期待出力を同時に更新する。
SWIFTLINT_IMAGE='ghcr.io/realm/swiftlint:0.63.2@sha256:8db376ff8a26e56fa506b56b8c70ea9c5583dc52d5746ce23b6c2c4d4ee00e31'

PLATFORM="$(uname -s)"
SWIFTLINT_BIN=''

fail() {
    printf 'FAIL: %s\n' "$*" >&2
    exit 1
}

# SourceKit依存ルールを評価するsubcommandだけで検査する。
requires_sourcekit_preflight() {
    [[ "${1:-}" == lint || "${1:-}" == analyze ]]
}

case "$PLATFORM" in
Darwin)
    SWIFTLINT_BIN="$ROOT_DIR/bin/macos-arm64/swiftlint"
    if [[ ! -x "$SWIFTLINT_BIN" ]]; then
        fail "vendored SwiftLintが見つからない: $SWIFTLINT_BIN"
    fi
    ;;
Linux)
    if ! command -v docker >/dev/null 2>&1; then
        fail 'LinuxでSwiftLintを実行するにはdockerが必要（SourceKit同梱の公式imageで実行するため）'
    fi
    ;;
*)
    fail "未対応のplatform: $PLATFORM"
    ;;
esac

run_swiftlint() {
    if [[ "$PLATFORM" == Darwin ]]; then
        "$SWIFTLINT_BIN" "$@"
        return
    fi
    docker run --rm \
        --volume "$PWD:$PWD:ro" \
        --volume "$ROOT_DIR:$ROOT_DIR:ro" \
        --workdir "$PWD" \
        "$SWIFTLINT_IMAGE" \
        "$@"
}

run_preflight() {
    if [[ "$PLATFORM" == Darwin ]]; then
        SWIFTLINT_PREFLIGHT_BIN="$SWIFTLINT_BIN" "$PREFLIGHT_SCRIPT"
        return
    fi
    docker run --rm \
        --entrypoint /bin/bash \
        --volume "$PWD:$PWD:ro" \
        --volume "$ROOT_DIR:$ROOT_DIR:ro" \
        --workdir "$PWD" \
        "$SWIFTLINT_IMAGE" \
        "$PREFLIGHT_SCRIPT"
}

if requires_sourcekit_preflight "${1:-}"; then
    run_preflight
fi

run_swiftlint "$@"
