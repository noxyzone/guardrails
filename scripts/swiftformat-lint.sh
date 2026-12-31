#!/usr/bin/env bash
set -euo pipefail

# SwiftFormatは1つの規則に「1秒＋字句1000個につき1秒」の実時間の上限を持ち、超えると違反が
# 無くても失敗する。1回の起動へ全ファイルを渡すと全部を同時に処理するため、CPUの少ないrunner
# では順番待ちだけで上限を超える。1ファイルずつ起動し、同時に動く数をCPUの数に抑える。
usage() {
    cat <<'USAGE'
Usage:
  swiftformat-lint.sh --files-from NUL_DELIMITED_FILE --config CONFIG [--jobs N]

Lints every listed Swift file, one process per file, relative to the current directory.
USAGE
}

config=""
files_from=""
jobs=""
jobs_given=0
one_file=""

while [[ $# -gt 0 ]]; do
    case "$1" in
    --config | --files-from | --jobs | --one)
        if [[ $# -lt 2 ]]; then
            echo "error: $1 requires a value" >&2
            exit 2
        fi
        case "$1" in
        --config) config="$2" ;;
        --files-from) files_from="$2" ;;
        --jobs)
            jobs="$2"
            jobs_given=1
            ;;
        --one) one_file="$2" ;;
        esac
        shift 2
        ;;
    -h | --help)
        usage
        exit 0
        ;;
    *)
        echo "error: unknown argument: $1" >&2
        usage >&2
        exit 2
        ;;
    esac
done

if [[ -z "$config" ]]; then
    echo "error: --config is required" >&2
    exit 2
fi

# xargsから1ファイルごとに呼ばれる側。終了codeを1へそろえるのは、255だとxargsが残りの
# ファイルを検査せずに止まるため。
if [[ -n "$one_file" ]]; then
    if output="$(swiftformat --lint --config "$config" "./$one_file" 2>&1)"; then
        exit 0
    else
        status=$?
    fi
    printf 'SwiftFormat failed (exit %s): %s\n%s\n' "$status" "$one_file" "$output" >&2
    exit 1
fi

if [[ -z "$files_from" || ! -f "$files_from" || ! -r "$files_from" ]]; then
    echo "error: --files-from must name a readable file" >&2
    exit 2
fi

if ((jobs_given == 0)); then
    jobs="$(getconf _NPROCESSORS_ONLN)"
fi
if [[ ! "$jobs" =~ ^[1-9][0-9]*$ ]]; then
    echo "error: --jobs must be a positive integer" >&2
    exit 2
fi

count=0
path=""
while IFS= read -r -d '' path; do
    count=$((count + 1))
done <"$files_from"
if [[ -n "$path" ]]; then
    echo "error: --files-from must end with NUL" >&2
    exit 2
fi
if ((count == 0)); then
    echo "SwiftFormat: 0 files"
    exit 0
fi

xargs -0 -n 1 -P "$jobs" "${BASH_SOURCE[0]}" --config "$config" --one <"$files_from"
echo "SwiftFormat: $count files passed ($jobs at a time)"
