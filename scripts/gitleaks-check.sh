#!/usr/bin/env bash
set -euo pipefail

repo="."
files_from=""

usage() {
    cat <<'USAGE'
Usage:
  gitleaks-check.sh --files-from /path/to/files --repo /path/to/repo

Checks listed files with gitleaks dir. Secrets in output are redacted.
Every file is scanned with the default rule set and the shared rule set.
Targets are copied into a private temporary directory under neutral numbered
names so that no path-based exclusion can depend on the original name, and
findings are reported with the original path.
USAGE
}

while [[ $# -gt 0 ]]; do
    case "$1" in
    --files-from)
        if [[ $# -lt 2 || "$2" == --* ]]; then
            echo "error: --files-from requires a path" >&2
            exit 2
        fi
        files_from="$2"
        shift 2
        ;;
    --repo)
        if [[ $# -lt 2 || "$2" == --* ]]; then
            echo "error: --repo requires a path" >&2
            exit 2
        fi
        repo="$2"
        shift 2
        ;;
    -h | --help)
        usage
        exit 0
        ;;
    *)
        echo "error: unsupported option: $1" >&2
        usage >&2
        exit 2
        ;;
    esac
done

if [[ -z "$files_from" ]]; then
    echo "error: --files-from is required" >&2
    usage >&2
    exit 2
fi
if [[ ! -f "$files_from" ]]; then
    echo "error: file list not found: $files_from" >&2
    exit 2
fi
if [[ ! -d "$repo/.git" ]]; then
    echo "error: repository not found: $repo" >&2
    exit 2
fi

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
paths_file="$(mktemp "${TMPDIR:-/tmp}/gitleaks-check-paths.XXXXXX")"
filtered_paths_file="$(mktemp "${TMPDIR:-/tmp}/gitleaks-check-filtered-paths.XXXXXX")"
work_dir=""
trap '[[ -z "$work_dir" ]] || rm -rf "$work_dir"; rm -f "$paths_file" "$filtered_paths_file"' EXIT

while IFS= read -r path || [[ -n "$path" ]]; do
    [[ -n "$path" ]] || continue
    [[ -f "$repo/$path" ]] || continue
    [[ ! -L "$repo/$path" ]] || continue
    case "$path" in
    # Xブックマークの逐語アーカイブ。引用した公開投稿の本文に含まれるtoken風文字列は
    # 投稿者が公開した内容であり、このworkspaceの資格情報ではない。
    personal/x-bookmarks/*) continue ;;
    esac
    printf '%s\0' "$path" >>"$paths_file"
done <"$files_from"

if [[ ! -s "$paths_file" ]]; then
    exit 0
fi

"$script_dir/quality-gate-path-filter.sh" --repo "$repo" --null <"$paths_file" >"$filtered_paths_file"
if [[ ! -s "$filtered_paths_file" ]]; then
    exit 0
fi

target_count=0
while IFS= read -r -d '' path; do
    target_count=$((target_count + 1))
done <"$filtered_paths_file"

# 1fileあたり2回のgitleaks起動が所要時間の大半を占めていたため、対象の中身を
# 専用folderへ写して2つの設定それぞれで1回だけ走査する。写すときは元の名前と
# 拡張子を渡さず、順番の番号だけの名前へ入れる。番号から元のpathへ戻して表示する。
work_dir="$(mktemp -d "${TMPDIR:-/tmp}/gitleaks-check-work.XXXXXX")"
chmod 700 "$work_dir"
copy_dir="$work_dir/targets"
mkdir -m 700 "$copy_dir"
index_map="$work_dir/index-map.txt"
: >"$index_map"

copied=0
index=0
while IFS= read -r -d '' path; do
    name="$(printf '%06d' "$index")"
    if ! cp "$repo/$path" "$copy_dir/$name"; then
        printf 'error: failed to stage gitleaks target: %s\n' "$path" >&2
        exit 1
    fi
    printf '%s\t%s\n' "$name" "$path" >>"$index_map"
    copied=$((copied + 1))
    index=$((index + 1))
done <"$filtered_paths_file"

shopt -s nullglob
staged_files=("$copy_dir"/*)
shopt -u nullglob
if [[ "$copied" -ne "$target_count" || "${#staged_files[@]}" -ne "$target_count" ]]; then
    printf 'error: staged %s files (%s present) for %s targets\n' \
        "$copied" "${#staged_files[@]}" "$target_count" >&2
    exit 1
fi

scan_status=0
declare -A index_paths=()
declare -A default_findings=()
declare -A shared_findings=()

# 既定の設定は環境変数の設定を無視し、共有の設定は今までどおり環境変数を残す。
scan_targets() {
    local label="$1"
    local config="$2"
    local report="$3"
    local ignore_env="$4"
    local status=0
    if [[ "$ignore_env" == 1 ]]; then
        (cd / && env -u GITLEAKS_CONFIG -u GITLEAKS_CONFIG_TOML \
            gitleaks dir "$copy_dir" --no-banner --redact --exit-code 1 \
            --config "$config" --report-format json --report-path "$report") || status=$?
    else
        (cd / && gitleaks dir "$copy_dir" --no-banner --redact --exit-code 1 \
            --config "$config" --report-format json --report-path "$report") || status=$?
    fi
    case "$status" in
    0 | 1) scan_status="$status" ;;
    *)
        printf 'error: gitleaks %s rule scan failed (status %s)\n' "$label" "$status" >&2
        return 1
        ;;
    esac
}

# 所見のfile名（番号）だけを取り出し、番号から元のpathへ戻す。値は取り出さない。
collect_findings() {
    local label="$1"
    local report="$2"
    local out_file="$3"
    if [[ ! -f "$report" || ! -r "$report" ]]; then
        printf 'error: gitleaks %s rule report is missing\n' "$label" >&2
        return 1
    fi
    if [[ ! -s "$report" ]]; then
        printf 'error: gitleaks %s rule report is empty\n' "$label" >&2
        return 1
    fi
    # grepの終了code 1は所見なし。それ以外の失敗は、reportを読めていないので止める。
    local grep_status=0
    grep -o -E '"File"[[:space:]]*:[[:space:]]*"[^"]*"' "$report" >"$out_file.raw" || grep_status=$?
    if [[ "$grep_status" -gt 1 ]]; then
        printf 'error: gitleaks %s rule report could not be read\n' "$label" >&2
        return 1
    fi
    sed -E 's/^"File"[[:space:]]*:[[:space:]]*"//; s/"$//' "$out_file.raw" >"$out_file"
}

check_rule_set() {
    local label="$1"
    local config="$2"
    local ignore_env="$3"
    local report="$work_dir/$label.json"
    local found_file="$work_dir/$label-found.txt"
    local line name
    local findings=0
    scan_targets "$label" "$config" "$report" "$ignore_env"
    collect_findings "$label" "$report" "$found_file"
    while IFS= read -r line; do
        [[ -n "$line" ]] || continue
        name="${line##*/}"
        if [[ ! "$name" =~ ^[0-9]{6}$ ]]; then
            printf 'error: gitleaks %s rule report has an unexpected file entry\n' "$label" >&2
            exit 1
        fi
        if [[ -z "${index_paths[$name]-}" ]]; then
            printf 'error: gitleaks %s rule report has an unknown target\n' "$label" >&2
            exit 1
        fi
        if [[ "$label" == "default" ]]; then
            default_findings["$name"]=1
        else
            shared_findings["$name"]=1
        fi
        findings=$((findings + 1))
    done <"$found_file"
    if [[ "$scan_status" == 0 && "$findings" -ne 0 ]]; then
        printf 'error: gitleaks %s rule reported findings with status 0\n' "$label" >&2
        exit 1
    fi
    if [[ "$scan_status" == 1 && "$findings" -eq 0 ]]; then
        printf 'error: gitleaks %s rule exited 1 without findings\n' "$label" >&2
        exit 1
    fi
}

# tabで始まる・終わるpathを削らないよう、最初のtabだけで分ける。
while IFS= read -r line; do
    index_paths["${line%%$'\t'*}"]="${line#*$'\t'}"
done <"$index_map"

check_rule_set default "$script_dir/../gitleaks-default.toml" 1
check_rule_set shared "$script_dir/../.gitleaks.toml" 0

status=0
while IFS= read -r line; do
    name="${line%%$'\t'*}"
    path="${line#*$'\t'}"
    if [[ -n "${default_findings[$name]+x}" ]]; then
        printf 'gitleaks default rule finding: %s\n' "$path" >&2
        status=1
    fi
    if [[ -n "${shared_findings[$name]+x}" ]]; then
        printf 'gitleaks shared rule finding: %s\n' "$path" >&2
        status=1
    fi
done <"$index_map"
exit "$status"
