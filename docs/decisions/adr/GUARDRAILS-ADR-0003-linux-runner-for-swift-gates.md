---
id: GUARDRAILS-ADR-0003
type: ADR
status: superseded
date: "2026-11-29"
updated: "2026-12-01"
scope: GUARDRAILS
authority: user
decisionMakers:
  - Noxy
confidence: high
consulted: []
informed:
  - Luxy
related: []
supersedes: []
supersededBy:
  - GUARDRAILS-ADR-0004
---

# SwiftゲートをLinuxランナーで実行する

## Context and Problem Statement

共有guardrailsのSwift系reusable workflow（swiftlint.yml、quality-gates.ymlのSwift job）はmacos-15で実行していた。GitHub-hosted runnerはLinux 2-core x64が$0.006/分、macOSが$0.062/分で約10倍の単価差があり、private repoのFree枠（$12/月相当）はmacOSでは約194分しか賄えない。2026-11にActions枠の上限へ到達した。SwiftLintは0.63.2、SwiftFormatは0.61.1で公式の静的Linuxバイナリ（swiftlint_linux_amd64.zip、swiftformat_linux.zip）を配布しており、共有.swiftlint.ymlはSourceKit依存のanalyzer_rulesを使わない。

## Decision Drivers

- macOS runnerの課金消費を削減する
- SwiftLint/SwiftFormatの判定結果を移行前と同一に保つ
- バイナリの来歴と完全性をvendored manifestで固定する
- ローカルXcodeビルドフェーズのmacOSバイナリ経路を維持する

## Considered Options

- macos-15を維持し、変更ファイル検出で実行回数だけ削減する
- Swift系jobをubuntuへ移し、静的Linuxバイナリをvendoredする
- セルフホストMacランナーで実行する
- SwiftLint/SwiftFormatをCIから外しローカルとビルドフェーズだけにする

## Decision Outcome

swiftlint.ymlとquality-gates.ymlのSwift系jobをubuntu-latestで実行し、bin/linux-x86_64/swiftlint（swiftlint-static）とbin/linux-x86_64/swiftformat（swiftformat_linux）をLFSでvendoredしてconfig/vendored-tools.tsvに配布元とSHA-256を記録する。SwiftLint/SwiftFormatの実出力をfixtureで比較するパリティテストをmacOS jobとLinux jobの両方で実行し、ルール差を常設検出する。macos-arm64バイナリはローカルXcodeビルドフェーズとmacos_vendored_tools jobのために維持する。

## Consequences

- private repoのSwiftゲート消費がLinux単価になり、同じ実行回数で約1/10の枠消費になる
- SourceKit依存ruleはLinuxの静的ビルドでは評価されない可能性がある。現行設定でSourceKit依存かつ有効なのは`statement_position`（warning）だけで、errorのみブロックする現行方針では判定は変わらない。新しく有効化する場合はmacOS jobの限定復活が必要になる
- LFSにLinux用静的バイナリ（約150MB）が加わり、guardrailsをcheckoutするjobのLFS取得量が増える
- パリティテストのfixture期待出力がSwiftLint/SwiftFormat更新時の回帰検出点になる

## Confirmation

guardrailsのtests.ymlでlinux_vendored_tools jobがvendoredバイナリのSHA-256・版・パリティ一致を確認し、macos_vendored_tools jobが同じfixture期待出力をmacOSで確認する。`swift-tools-parity-test.sh`は有効なSourceKit依存ruleの集合も`expected-sourcekit-rules.txt`と照合する。callerのSwift PRでSwiftLint/SwiftFormatが移行前と同じ指摘を返す。

## Pros and Cons of the Options

Linux移行は追加コストがvendoredバイナリとworkflow差分だけで、他gateと同じ実行基盤に揃う。ただし静的ビルドはSourceKitを積まないため、将来analyzer_rulesを使う選択肢を制約する。macOS維持は移行リスクがない代わりに単価が約10倍で上限再発の余地が残る。セルフホストは現在無課金だが常駐・更新・fork PR実行の運用負担を負う。CIから外す案はrequired checkを弱めるため採らない。

## Review Conditions

SwiftLintまたはSwiftFormatがLinux向け公式バイナリの配布をやめた場合、SourceKit依存ルールを共有設定へ導入する場合、GitHub Actionsの課金体系が変わった場合、runnerのアーキテクチャ前提が変わった場合に再確認する。

## More Information

- [SwiftLint 0.63.2](https://github.com/realm/SwiftLint/releases/download/0.63.2/swiftlint_linux_amd64.zip)
- [SwiftFormat 0.61.1](https://github.com/nicklockwood/SwiftFormat/releases/download/0.61.1/swiftformat_linux.zip)
- config/vendored-tools.tsvがバイナリ来歴の正本
