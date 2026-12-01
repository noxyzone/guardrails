---
id: GUARDRAILS-ADR-0004
type: ADR
status: accepted
date: "2026-12-01"
updated: null
scope: GUARDRAILS
authority: delegated
decisionMakers:
  - Luxy
confidence: high
consulted: []
informed:
  - Noxy
related: []
supersedes:
  - GUARDRAILS-ADR-0003
supersededBy: []
---

# LinuxのSwiftLintでSourceKit対応公式イメージを使う

## Context and Problem Statement

静的Linux版SwiftLint 0.63.2はSourceKit依存ルールを省略する。GHA run 46543936713ではmacOSで検出したno_print_call、no_try_optionalとstatement_positionがLinuxで欠落した。公式SourceKit同梱イメージを用いたrun 46546357512ではLinuxとmacOSの代表fixtureが一致した。

## Decision Drivers

- CIの既存検出を弱めない
- macOSランナー課金を削減する
- 公式配布物の版とdigestを固定する

## Considered Options

- SourceKit同梱の公式コンテナをdigest固定してLinuxで実行する
- SwiftLintだけmacOSに残す
- 静的Linux版を使う

## Decision Outcome

SwiftLintはSourceKit同梱の公式イメージをdigest固定してUbuntu上で実行し、依存ルールが評価されない場合はpreflightで失敗させる。SwiftFormatは公式Linuxバイナリを使用し、macOSバイナリも維持する。

## Consequences

- コンテナの取得とDockerがCIで必要になる
- 代表fixtureの一致は全Swift構文での完全な同等性を保証しない
- SourceKitの無効化を検出した場合はCIが失敗する

## Confirmation

macOSとLinuxの両jobでSwiftLintの代表fixtureを同一期待値に照合し、SourceKitのpreflightと関連テストを実行する。

## Pros and Cons of the Options

公式コンテナはSourceKitを提供し検出を維持できるが、コンテナ取得に依存する。macOS維持は既存動作を保持するが課金削減が限定される。静的版は実測で検出が欠落するため採用しない。

## Review Conditions

SwiftLintの更新、コンテナ配布方式またはdigest変更、SourceKit依存ルールの変更、runnerの実行環境変更時に再検証する。

## More Information

- GHA run 46543936713
- GHA run 46546357512
- [SwiftLint 0.63.2](https://github.com/realm/SwiftLint/releases/tag/0.63.2)
