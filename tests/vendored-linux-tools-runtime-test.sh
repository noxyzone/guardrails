#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

verify_tool() {
    local label="$1" binary="$2" expected_version="$3" expected_sha="$4"
    local actual_sha output rc
    shift 4

    # 整合性が崩れた配布物は、版を調べるためにも実行しない。
    if ! actual_sha="$(sha256sum "$binary" | awk '{print $1}')"; then
        printf 'FAIL: vendored %s checksum could not be read\n' "$label" >&2
        return 1
    fi
    if [[ "$actual_sha" != "$expected_sha" ]]; then
        printf 'FAIL: vendored %s checksum mismatch\n' "$label" >&2
        return 1
    fi

    if output="$("$binary" "$@" 2>&1)"; then
        :
    else
        rc=$?
        printf 'FAIL: vendored %s not executable (exit %s)\n' "$label" "$rc" >&2
        return 1
    fi
    if [[ "$output" != "$expected_version" ]]; then
        printf 'FAIL: vendored %s version mismatch (expected %s)\n' "$label" "$expected_version" >&2
        return 1
    fi
}

manifest_values() {
    local tool="$1"
    awk -F '\t' -v tool="$tool" '
        $1 == tool && $2 == "linux-x86_64" { count++; version = $3; sha = $6 }
        END {
            if (count != 1 || version == "" || length(sha) != 64 || sha ~ /[^0-9a-f]/) exit 1
            print version, sha
        }
    ' "$ROOT_DIR/config/vendored-tools.tsv"
}

main() {
    local values expected_version expected_sha

    if [[ "$(uname -s)" != Linux ]]; then
        echo 'FAIL: vendored Linux runtime test requires Linux' >&2
        return 1
    fi
    if [[ "$(uname -m)" != x86_64 ]]; then
        printf 'FAIL: vendored Linux runtime test requires x86_64 (got %s)\n' "$(uname -m)" >&2
        return 1
    fi

    # 来歴・license・宣言値自体はLinuxの静的検査で固定する。
    # 実行するこのjobでもmanifestのSHAを照合する。SwiftLintはSourceKit同梱の公式コンテナで
    # 実行するため、Linuxバイナリはmanifestに持たない。
    if ! values="$(manifest_values swiftformat)"; then
        printf 'FAIL: vendored %s Linux manifest entry is invalid\n' swiftformat >&2
        return 1
    fi
    read -r expected_version expected_sha <<<"$values"
    verify_tool SwiftFormat "$ROOT_DIR/bin/linux-x86_64/swiftformat" "$expected_version" "$expected_sha" --version || return 1

    echo 'PASS'
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
