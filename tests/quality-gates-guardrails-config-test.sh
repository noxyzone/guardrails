#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORKFLOW="$ROOT_DIR/.github/workflows/quality-gates.yml"
TESTS_WORKFLOW="$ROOT_DIR/.github/workflows/tests.yml"
TREEFMT_WORKFLOW="$ROOT_DIR/.github/workflows/treefmt.yml"
SWIFTLINT_WORKFLOW="$ROOT_DIR/.github/workflows/swiftlint.yml"
PRETTIER_CONFIG="$ROOT_DIR/prettier.cjs"
VENDORED_TOOLS_MANIFEST="$ROOT_DIR/config/vendored-tools.tsv"

# shellcheck disable=SC2016
for required in \
    'scope:' \
    'default: changed' \
    '^  quality_gates:' \
    'id: changed' \
    'if: \$\{\{ steps\.changed\.outputs\.ubuntu == '\''true'\'' \}\}' \
    'if: \$\{\{ steps\.changed\.outputs\.swift == '\''true'\'' \|\| steps\.changed\.outputs\.ast_grep == '\''true'\'' \}\}' \
    'if: \$\{\{ steps\.changed\.outputs\.ubuntu == '\''true'\'' \|\| steps\.changed\.outputs\.swift == '\''true'\'' \|\| steps\.changed\.outputs\.ast_grep == '\''true'\'' \}\}' \
    'quality-gate-scope-args\.sh' \
    'SCOPE_INPUT: \$\{\{ inputs\.scope \}\}' \
    '--scope "\$SCOPE_INPUT"' \
    '--event-name "\$\{\{ github\.event_name \}\}"' \
    'done <"\$scope_args_file"' \
    'quality-gate-change-detection\.sh' \
    'quality-gate-targets\.sh' \
    'if: \$\{\{ steps\.changed\.outputs\.ubuntu == '\''true'\'' && steps\.changed\.outputs\.actionlint == '\''true'\'' \}\}' \
    '--base "\$base_sha"' \
    '--head "\$head_sha"' \
    '--output "\$GITHUB_OUTPUT"' \
    'if: \$\{\{ steps\.changed\.outputs\.ast_grep == '\''true'\'' \}\}' \
    'if: \$\{\{ steps\.changed\.outputs\.ubuntu == '\''true'\'' && steps\.changed\.outputs\.gofmt == '\''true'\'' \}\}' \
    'for kind in actionlint zizmor gitleaks gofmt treefmt_non_swift text_spacing typos yamllint localization markdownlint oxlint osv ruff shell ast_grep swift; do' \
    'uses: actions/checkout@d23441a48e516b6c34aea4fa41551a30e30af803' \
    'uses: actions/setup-go@44694675825211faa026b3c33043df3e48a5fa00' \
    'go-version: "1\.25\.0"' \
    'cache: false' \
    'chmod \+x \.guardrails/bin/linux-x86_64/\*' \
    'printf '\''%s\\n'\'' "\$GITHUB_WORKSPACE/\.guardrails/bin/linux-x86_64" >> "\$GITHUB_PATH"' \
    'printf '\''%s\\n'\'' "\$GITHUB_WORKSPACE/\.guardrails/\.github/quality-gates/node_modules/\.bin" >> "\$GITHUB_PATH"' \
    '\[\[ "\$\(\.guardrails/bin/linux-x86_64/treefmt --version\)" == "treefmt v2\.5\.0" \]\]' \
    '\[\[ "\$\(\.guardrails/bin/linux-x86_64/shfmt --version\)" == "v3\.13\.1" \]\]' \
    '\[\[ "\$\(\.guardrails/bin/linux-x86_64/taplo --version\)" == "taplo 0\.10\.0" \]\]' \
    '\[\[ "\$\(\.guardrails/bin/linux-x86_64/ruff --version\)" == "ruff 0\.15\.22" \]\]' \
    'app-x86_64-unknown-linux-gnu\.zip' \
    '611f9e5e76f2611ecea1a35dd3468ceedf600641a11224b80341d79c6ee7b9dd' \
    'printf '\''%s\\n'\'' "\$SWIFT_TOOLS_BIN" >> "\$GITHUB_PATH"' \
    'ast-grep version mismatch: expected 0\.44\.1' \
    'chmod \+x \.guardrails/bin/linux-x86_64/swiftformat' \
    'printf '\''%s\\n'\'' "\$GITHUB_WORKSPACE/\.guardrails/bin/linux-x86_64" >> "\$GITHUB_PATH"' \
    '\[\[ "\$\(\.guardrails/bin/linux-x86_64/swiftformat --version\)" == "0\.61\.1" \]\]' \
    'GH_TOKEN: \$\{\{ github\.token \}\}' \
    'gh release download v1\.7\.12 --repo rhysd/actionlint --pattern actionlint_1\.7\.12_linux_amd64\.tar\.gz' \
    '8aca8db96f1b94770f1b0d72b6dddcb1ebb8123cb3712530b08cc387b349a3d8' \
    'actionlint_version="\$\(actionlint -version\)"' \
    'actionlint_version="\$\{actionlint_version%%\$'"'"'\\n'"'"'\*\}"' \
    '\[\[ "\$actionlint_version" == "1\.7\.12" \]\]' \
    'actionlint -shellcheck= -pyflakes=' \
    '72a930c9a94fc3914aa56835c5b859c892a797d40c1c42638b98d93f16ff519c' \
    '\.guardrails/scripts/localization-check\.sh --files-from "\$localization_files" --repo "\$GITHUB_WORKSPACE"' \
    'ast-grep scan --config \.guardrails/sgconfig\.yml --report-style short' \
    'lfs: true'; do
    if ! rg -q -- "$required" "$WORKFLOW"; then
        echo "FAIL: QualityGates must wire ast-grep rule: $required" >&2
        exit 1
    fi
done

# 1つのjobへまとめたため、変更がないときのskipはstepごとの条件だけで守られる。
# 変更検出より後のstepは、Ubuntu側ならubuntu、Swift側ならswiftかast_grepの検出結果を条件に持つ。
step_gates="$(
    awk '
        function flush() {
            if (name != "") {
                printf "%s\t%s\n", name, cond
            }
        }
        /^      - name: / {
            flush()
            name = substr($0, 15)
            cond = ""
            next
        }
        /^        if: / {
            cond = substr($0, 13)
        }
        END {
            flush()
        }
    ' "$WORKFLOW"
)"
side=""
while IFS=$'\t' read -r step_name step_if; do
    case "$step_name" in
    "Checkout repository" | "Checkout guardrails" | "Detect changed files")
        continue
        ;;
    "Prepare changed-file targets")
        if [[ "$step_if" != "\${{ steps.changed.outputs.ubuntu == 'true' || steps.changed.outputs.swift == 'true' || steps.changed.outputs.ast_grep == 'true' }}" ]]; then
            echo "FAIL: changed-file targets must be prepared when any guardrail side changed" >&2
            exit 1
        fi
        side="ubuntu"
        continue
        ;;
    "Install ast-grep")
        side="swift"
        ;;
    esac
    case "$side" in
    ubuntu)
        if [[ "$step_if" != *"steps.changed.outputs.ubuntu == 'true'"* ]]; then
            echo "FAIL: Ubuntu guardrail step must be gated by the ubuntu change output: $step_name" >&2
            exit 1
        fi
        ;;
    swift)
        if [[ "$step_if" != *"steps.changed.outputs.swift == 'true'"* && "$step_if" != *"steps.changed.outputs.ast_grep == 'true'"* ]]; then
            echo "FAIL: Swift guardrail step must be gated by the swift or ast_grep change output: $step_name" >&2
            exit 1
        fi
        ;;
    *)
        echo "FAIL: unexpected step before changed-file targets: $step_name" >&2
        exit 1
        ;;
    esac
done <<<"$step_gates"
if [[ "$side" != "swift" ]]; then
    echo "FAIL: QualityGates must keep both Ubuntu and Swift guardrail steps in the quality_gates job" >&2
    exit 1
fi

for forbidden in 'guardrails-ref:' 'inputs\.guardrails-ref' 'development-integrity' 'DEVELOPMENT_INTEGRITY' 'Development Integrity' '^  detect_changes:' '^  ubuntu_guardrails:' '^  swift_guardrails:' 'needs\.'; do
    if rg -q -- "$forbidden" "$WORKFLOW"; then
        echo "FAIL: QualityGates must not allow callers to override guardrails/main: $forbidden" >&2
        exit 1
    fi
done

for go_workflow in "$WORKFLOW" "$TESTS_WORKFLOW"; do
    for required in \
        'uses: actions/setup-go@44694675825211faa026b3c33043df3e48a5fa00' \
        'go-version: "1.25.0"' \
        'cache: false'; do
        if ! grep -Fq "$required" "$go_workflow"; then
            echo "FAIL: Go formatter workflows must pin Go 1.25.0: $go_workflow: $required" >&2
            exit 1
        fi
    done
done

while IFS= read -r guardrails_workflow; do
    repository_count="$(rg -c '^[[:space:]]*repository:[[:space:]]*noxyzone/guardrails$' "$guardrails_workflow")"
    main_ref_count="$(rg -c '^[[:space:]]*ref:[[:space:]]*main$' "$guardrails_workflow" || true)"
    main_ref_count="${main_ref_count:-0}"
    if ((repository_count != main_ref_count)); then
        echo "FAIL: every noxyzone/guardrails checkout must track main: $guardrails_workflow" >&2
        exit 1
    fi
done < <(rg -l 'repository:[[:space:]]*noxyzone/guardrails' "$ROOT_DIR/.github/workflows" --glob '*.yml' --glob '*.yaml')

# treefmt.ymlはQualityGatesと同じ固定formatter契約（vendored binaries）を再利用する。
# shellcheck disable=SC2016
for required in \
    'uses: actions/checkout@d23441a48e516b6c34aea4fa41551a30e30af803' \
    'lfs: true' \
    'chmod \+x \.guardrails/bin/linux-x86_64/\*' \
    '\[\[ "\$\(\.guardrails/bin/linux-x86_64/treefmt --version\)" == "treefmt v2\.5\.0" \]\]' \
    '\[\[ "\$\(\.guardrails/bin/linux-x86_64/shfmt --version\)" == "v3\.13\.1" \]\]' \
    '\[\[ "\$\(\.guardrails/bin/linux-x86_64/taplo --version\)" == "taplo 0\.10\.0" \]\]' \
    '\[\[ "\$\(\.guardrails/bin/linux-x86_64/ruff --version\)" == "ruff 0\.15\.22" \]\]' \
    'chmod \+x \.guardrails/bin/linux-x86_64/swiftformat' \
    '\[\[ "\$\(\.guardrails/bin/linux-x86_64/swiftformat --version\)" == "0\.61\.1" \]\]'; do
    if ! rg -q -- "$required" "$TREEFMT_WORKFLOW"; then
        echo "FAIL: Treefmt workflow must match the pinned QualityGates formatter contract: $required" >&2
        exit 1
    fi
done

for treefmt_workflow in "$WORKFLOW" "$TREEFMT_WORKFLOW"; do
    if rg -q 'v2\.3\.0|treefmt_2\.3\.0|5d3ad279590f1c29c0e6b409dc2a6ce24ad4439e267be8eb0e4e671aed6c02a8' "$treefmt_workflow"; then
        echo "FAIL: Treefmt workflow retains the old 2.3.0 contract: $treefmt_workflow" >&2
        exit 1
    fi
    # shellcheck disable=SC2016
    if [[ "$(rg -c -- '\[\[ "\$\(\.guardrails/bin/linux-x86_64/treefmt --version\)" == "treefmt v2\.5\.0" \]\]' "$treefmt_workflow")" != "1" ]]; then
        echo "FAIL: Treefmt workflow must assert the vendored 2.5.0 treefmt binary exactly once: $treefmt_workflow" >&2
        exit 1
    fi
done

for forbidden in \
    'uses: actions/checkout@v[0-9]' \
    'sudo apt-get install.*shfmt' \
    'brew install swiftformat' \
    'pipx install ruff' \
    'npm install' \
    'npm ci --prefix' \
    'gh release download v2\.5\.0 --repo numtide/treefmt' \
    'gh release download v3\.13\.1 --repo mvdan/sh' \
    'gh release download 0\.10\.0 --repo tamasfe/taplo' \
    'gh release download 0\.61\.1 --repo nicklockwood/SwiftFormat' \
    'runs-on: macos' \
    'bin/macos-arm64'; do
    if rg -q -- "$forbidden" "$TREEFMT_WORKFLOW"; then
        echo "FAIL: Treefmt workflow contains a mutable formatter dependency: $forbidden" >&2
        exit 1
    fi
done

# SwiftLint単独workflowもQualityGatesと同じくSourceKit同梱の公式コンテナ経由で実行する。
# shellcheck disable=SC2016
for required in \
    'uses: actions/checkout@d23441a48e516b6c34aea4fa41551a30e30af803' \
    'runs-on: ubuntu-latest' \
    'xargs bash .guardrails/scripts/swiftlint.sh lint --force-exclude --no-cache --config .guardrails/.swiftlint.yml'; do
    if ! grep -Fq "$required" "$SWIFTLINT_WORKFLOW"; then
        echo "FAIL: SwiftLint workflow must run the SourceKit-enabled official container: $required" >&2
        exit 1
    fi
done

for forbidden in \
    'uses: actions/checkout@v[0-9]' \
    'brew install swiftlint' \
    'gh release download' \
    'runs-on: macos' \
    'bin/macos-arm64' \
    'portable_swiftlint.zip'; do
    if rg -q -- "$forbidden" "$SWIFTLINT_WORKFLOW"; then
        echo "FAIL: SwiftLint workflow contains a mutable tool dependency: $forbidden" >&2
        exit 1
    fi
done

# SwiftゲートはLinuxで実行するため、両platformのvendoredバイナリをmanifestで固定する。
# shellcheck disable=SC2016
for expected_manifest_row in \
    $'swiftlint\tmacos-arm64\t0.63.2\thttps://github.com/realm/SwiftLint/releases/download/0.63.2/portable_swiftlint.zip\tc59a405c85f95b92ced677a500804e081596a4cae4a6a485af76065557d6ed29\t2991cdee904be388d6d15e9cea560c3d6b0d8c009462b8261ed608709b7712c7\tlicenses/swiftlint.txt' \
    $'swiftformat\tmacos-arm64\t0.61.1\thttps://github.com/nicklockwood/SwiftFormat/releases/download/0.61.1/swiftformat.zip\tb990400779aceb7d7020796eb9ba814d4480543f671d38fc0ff48cb72f04c584\td14c7131931da8c37c670c73b9c58f5bb09ef0f99d73e6630b1d98d5e321b1ce\tlicenses/swiftformat.txt' \
    $'swiftformat\tlinux-x86_64\t0.61.1\thttps://github.com/nicklockwood/SwiftFormat/releases/download/0.61.1/swiftformat_linux.zip\t7bc8706e3fd51963f1f29eb99098ebdf482f3497fa527c68e6cf75cbee29c77a\t48733c194fbafb7dc6eea44b9b0225c3710026fa12deb4052d3dcfe0799ba309\tlicenses/swiftformat.txt'; do
    grep -Fxq "$expected_manifest_row" "$VENDORED_TOOLS_MANIFEST" || {
        echo "FAIL: vendored tools manifest must pin Swift tool provenance and integrity: $expected_manifest_row" >&2
        exit 1
    }
done

# shellcheck disable=SC2016
for binary_entry in \
    'bin/macos-arm64/swiftlint:2991cdee904be388d6d15e9cea560c3d6b0d8c009462b8261ed608709b7712c7' \
    'bin/macos-arm64/swiftformat:d14c7131931da8c37c670c73b9c58f5bb09ef0f99d73e6630b1d98d5e321b1ce' \
    'bin/linux-x86_64/swiftformat:48733c194fbafb7dc6eea44b9b0225c3710026fa12deb4052d3dcfe0799ba309'; do
    binary_path="${binary_entry%%:*}"
    binary_sha="${binary_entry##*:}"
    [[ "$(shasum -a 256 "$ROOT_DIR/$binary_path" | awk '{print $1}')" == "$binary_sha" ]] || {
        echo "FAIL: vendored binary checksum mismatch: $binary_path" >&2
        exit 1
    }
done

for license_path in licenses/swiftlint.txt licenses/swiftformat.txt; do
    [[ -f "$ROOT_DIR/$license_path" ]] || {
        echo "FAIL: vendored tool license is missing: $license_path" >&2
        exit 1
    }
done

# shellcheck disable=SC2016
for required in \
    'const qualityGatesPackageRoot = path.join(__dirname, ".github/quality-gates");' \
    'return require.resolve(name, { paths: [qualityGatesPackageRoot] });'; do
    if ! rg -Fq "$required" "$PRETTIER_CONFIG"; then
        echo "FAIL: Prettier plugins must resolve from the QualityGates package root before using the local fallback: $required" >&2
        exit 1
    fi
done
# ローカルのNODE_PATH（pnpm global）に別版のpluginがあってもCIと同じ固定版を使うため、
# QualityGates package rootでの解決を素のrequire.resolveより先に試す。
quality_gates_resolve_line="$(rg -n -F 'return require.resolve(name, { paths: [qualityGatesPackageRoot] });' "$PRETTIER_CONFIG" | head -n 1 | cut -d: -f1)"
plain_resolve_line="$(rg -n -F 'return require.resolve(name);' "$PRETTIER_CONFIG" | head -n 1 | cut -d: -f1)"
if [[ -n "$plain_resolve_line" && "$plain_resolve_line" -lt "$quality_gates_resolve_line" ]]; then
    echo "FAIL: Prettier plugins must try the QualityGates package root before plain require.resolve" >&2
    exit 1
fi

for required_doc in \
    'commit時はstagedファイルだけをcheck-onlyで検査' \
    'PR時はmerge-baseからheadまでの変更ファイルだけを検査' \
    '全trackedファイル検査はPR必須ゲートから分離'; do
    if ! grep -Fq "$required_doc" "$ROOT_DIR/README.md"; then
        echo "FAIL: README must document the target-scope contract: $required_doc" >&2
        exit 1
    fi
done

# shellcheck disable=SC2016
for required in \
    '.guardrails/scripts/gitleaks-check.sh --files-from "$gitleaks_files" --repo "$GITHUB_WORKSPACE"' \
    '.guardrails/scripts/gofmt-check.sh --files-from "$RUNNER_TEMP/quality-gate-targets/gofmt.bin" --repo "$GITHUB_WORKSPACE"' \
    'xargs -0 -r actionlint -shellcheck= -pyflakes=' \
    '.guardrails/scripts/guardrails-main-ref-check.sh --repo "$GITHUB_WORKSPACE" --files-from "$RUNNER_TEMP/quality-gate-targets/zizmor.bin"' \
    'xargs -0 .guardrails/scripts/treefmt-check.sh --check --without-swiftformat --repo "$GITHUB_WORKSPACE" --' \
    'xargs -0 -r "$GITHUB_WORKSPACE/.guardrails/.github/quality-gates/node_modules/.bin/markdownlint-cli2" --config .guardrails/.markdownlint-cli2.yaml --' \
    'xargs -0 -r oxlint -c .guardrails/.oxlintrc.json --' \
    '.guardrails/scripts/osv-scanner-check.sh --files-from "$osv_files" --repo "$GITHUB_WORKSPACE"' \
    'xargs -0 -r zizmor --offline --no-progress --config .guardrails/.zizmor.yml --' \
    'xargs -0 -r ruff check --' \
    'xargs -0 -r shellcheck --' \
    'xargs -0 ast-grep scan --config .guardrails/sgconfig.yml --report-style short --' \
    'xargs -0 bash .guardrails/scripts/swiftlint.sh lint --force-exclude --no-cache --config .guardrails/.swiftlint.yml --' \
    'while IFS= read -r -d '\'''\'' path; do' \
    'printf '\''./%s\0'\'' "$path"' \
    'done <"$targets" | xargs -0 swiftformat --lint --config .guardrails/.swiftformat'; do
    if ! rg -Fq "$required" "$WORKFLOW"; then
        echo "FAIL: QualityGates must NUL-delimit file arguments using supported tool options: $required" >&2
        exit 1
    fi
done

# shellcheck disable=SC2016
for forbidden in \
    'uses: actions/checkout@v[0-9]' \
    'uses: actions/setup-go@v[0-9]' \
    '\[\[ "\$\(actionlint -version\)" == "1\.7\.12" \]\]' \
    'npm install' \
    'npm ci --prefix' \
    'pipx install ruff' \
    'HOMEBREW_CORE_REVISION' \
    'brew install ast-grep' \
    'gh release download v2\.5\.0 --repo numtide/treefmt' \
    'gh release download v3\.13\.1 --repo mvdan/sh' \
    'gh release download 0\.10\.0 --repo tamasfe/taplo' \
    'gh release download 0\.61\.1 --repo nicklockwood/SwiftFormat' \
    'gh release download 0\.63\.2 --repo realm/SwiftLint' \
    'portable_swiftlint\.zip' \
    'brew install swiftlint' \
    'runs-on: macos' \
    'bin/macos-arm64' \
    'xargs -0 swiftformat --lint --config .guardrails/.swiftformat <"\$targets"' \
    'range_mode=direct' \
    'scope_args=\(--all\)' \
    'scope_args=\(--changed' \
    '\$PWD/node_modules/\.bin' \
    'git ls-files -z' \
    'text-spacing-check\.sh --all' \
    'typos-check\.sh --changed' \
    'localization-check\.sh --changed'; do
    if rg -q "$forbidden" "$WORKFLOW"; then
        echo "FAIL: QualityGates contains mutable dependency: $forbidden" >&2
        exit 1
    fi
done

if rg -Fq '$HOME/.local/bin' "$WORKFLOW"; then
    echo "FAIL: QualityGates must not assume pipx installs applications under HOME/.local/bin" >&2
    exit 1
fi

if rg -Fq 'xargs -0 swiftformat --lint --config .guardrails/.swiftformat --' "$WORKFLOW"; then
    echo "FAIL: QualityGates must not pass the unsupported -- option to SwiftFormat" >&2
    exit 1
fi

if [[ "$(rg -c 'sha256sum --check --strict' "$WORKFLOW")" != "7" ]]; then
    echo "FAIL: every downloaded release asset must have an exact SHA-256 check" >&2
    exit 1
fi

if rg -q 'tar xzf treefmt\.tar\.gz' "$WORKFLOW"; then
    echo "FAIL: QualityGates must not extract treefmt release assets in the repository root" >&2
    exit 1
fi

if rg -q '^      any: \$\{\{ steps\.changed\.outputs\.any \}\}$' "$WORKFLOW"; then
    echo "FAIL: QualityGates must not publish the unused any job output" >&2
    exit 1
fi

if rg -q 'git diff --name-only --diff-filter=ACMRT .* \|\| true' "$WORKFLOW"; then
    echo "FAIL: QualityGates must not swallow git diff failures in change detection" >&2
    exit 1
fi

if [[ "$(rg -c '^          fetch-depth: 0$' "$WORKFLOW")" != "1" ]]; then
    echo "FAIL: the quality gates job checkout must define fetch-depth: 0" >&2
    exit 1
fi

if [[ "$(rg -c 'quality-gate-scope-args\.sh' "$WORKFLOW")" != "2" ]]; then
    echo "FAIL: every change-scoped workflow entrance must use the shared scope resolver" >&2
    exit 1
fi
if [[ "$(rg -c '^          SCOPE_INPUT: \$\{\{ inputs\.scope \}\}$' "$WORKFLOW")" != "2" ]]; then
    echo "FAIL: every change-scoped workflow entrance must isolate scope through the step environment" >&2
    exit 1
fi
if [[ "$(rg -c -- '--scope "\$SCOPE_INPUT"' "$WORKFLOW")" != "2" ]]; then
    echo "FAIL: every change-scoped workflow entrance must pass the isolated scope as one shell argument" >&2
    exit 1
fi
if rg -q -- '--scope "\$\{\{ inputs\.scope \}\}"' "$WORKFLOW"; then
    echo "FAIL: workflow expressions must not be interpolated directly into the scope resolver shell command" >&2
    exit 1
fi

if [[ "$(rg -c -- 'lfs: true' "$WORKFLOW")" != "1" ]]; then
    echo "FAIL: the quality_gates guardrails checkout must fetch LFS content" >&2
    exit 1
fi

echo "PASS"
