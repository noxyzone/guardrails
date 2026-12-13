#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# 再利用workflowは呼び出し側repoのworkspaceで動く。`.guardrails/`を参照するなら、
# そのworkflow自身がguardrailsを`.guardrails`へcheckoutしていなければ必ず失敗する（NZ-861）。
shopt -s nullglob
workflows=("$ROOT_DIR"/.github/workflows/*.yml)
if ((${#workflows[@]} == 0)); then
    echo "FAIL: .github/workflows にworkflowが見つからない" >&2
    exit 1
fi

failed=0
referencing=0
for workflow in "${workflows[@]}"; do
    name="${workflow#"$ROOT_DIR"/}"
    reference_line="$(grep -n -F -m 1 '.guardrails/' "$workflow" | cut -d: -f1 || true)"
    if [[ -z "$reference_line" ]]; then
        continue
    fi
    referencing=$((referencing + 1))

    checkout_path_line="$(grep -n -F -m 1 'path: .guardrails' "$workflow" | cut -d: -f1 || true)"
    if [[ -z "$checkout_path_line" ]]; then
        echo "FAIL: $name が.guardrailsを参照しているのにcheckoutしていない" >&2
        failed=1
        continue
    fi
    if ! grep -Fq 'repository: noxyzone/guardrails' "$workflow"; then
        echo "FAIL: $name がguardrails以外を.guardrailsへcheckoutしている" >&2
        failed=1
        continue
    fi
    if ((checkout_path_line > reference_line)); then
        echo "FAIL: $name が.guardrailsを参照した後にcheckoutしている" >&2
        failed=1
    fi
done

if ((referencing == 0)); then
    echo "FAIL: .guardrailsを参照するworkflowが1件も無く、検査が成立していない" >&2
    failed=1
fi

# localizationはSwift専用の検出を行わないrepoでも常に走るため、実際に参照fileを出す。
if ! grep -Fq '.guardrails/scripts/localization-check.sh' "$ROOT_DIR/.github/workflows/localization.yml"; then
    echo "FAIL: localization.ymlがlocalization-check.shを呼んでいない" >&2
    failed=1
fi

if ((failed != 0)); then
    exit 1
fi

echo "PASS: reusable-workflow-guardrails-checkout"
