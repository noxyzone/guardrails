---
id: GUARDRAILS-ADR-0005
type: ADR
status: accepted
date: "2026-12-27"
updated: null
scope: GUARDRAILS
authority: user
decisionMakers:
  - Noxy
confidence: high
consulted:
  - Luxy
informed: []
related: []
supersedes: []
supersededBy: []
---

# Git LFSのlockの確認を外し、LFSのファイルを変えないpushを日常の経路で通す

## Context and Problem Statement

guardrailsは`bin/**`がGit LFSなので、共有のpre-push hookが`git lfs pre-push`を動かす。git-lfsは、送るLFSのファイルが無くても、最初にlockの確認でLFSのAPIへ問い合わせる。相手がGitHubだと、`lfs.locksverify`が未設定でもこの確認は必須になる。日常のpushが通るcredential-brokerはLFSを通さない（ワークスペースのNZ-ADR-0223）ので、ここで必ず止まる。そのため、LFSのファイルを変えていないcommitでも、公開のたびに本人のブラウザでの認可（NZ-ADR-0241）が要る。2026-12-22から12-26に4回あった。

## Decision Drivers

- LFSのファイルを変えない公開で、本人の操作を毎回求めない
- LFSの本体が無いcommitを公開しない
- brokerの許可、日常のtokenの権限、hook、gatewayを変えない

## Considered Options

- guardrailsの`.lfsconfig`に`lfs.locksverify=false`を置く
- 今のまま、毎回本人が認可する
- 同じ設定を、このMacの`.git/config`に置く
- hookの判定を変え、LFSのファイルを変えないpushでは`git lfs pre-push`を動かさない
- credential-brokerでLFSを許可する

## Decision Outcome

guardrailsの`.lfsconfig`に`lfs.locksverify=false`だけを置く。外すのはlockの確認だけで、hookと`git lfs pre-push`は今までどおり動く。LFSのファイルを変えたpushは、日常の経路では本体を送れずに止まり、commitも公開されない。そのときはNZ-ADR-0241の方法で本人が送る。`lfs.allowincompletepush`など、ほかの設定は`.lfsconfig`に置かず、`tests/lfsconfig-locksverify-only-test.sh`で検査する。対象はguardrailsだけで、同じくLFSを使うgitzone-updatesは対象外とする。

2026-12-27に、本人が「設定を入れてよい」と答えた。本人へは、guardrailsだけにこの1行を入れること、省くのは「ほかの人がファイルをロックしていないか」の問い合わせだけであること、本当に送れるかは未確認であることを説明した。

## Consequences

- LFSのファイルを変えないpushは、本人の認可なしに日常の経路で送れる見込みになる
- だれかがLFSのファイルをlockしていても、guardrailsへのpushでは気づかない。guardrailsに`lockable`の指定は無く、手元に残る`main`のlockの控えも空だが、いまのGitHub側のlockは確かめていない
- `.lfsconfig`はcloneした全員に効くが、変わるのはpush時のlockの確認だけで、LFSの取得は変わらない

## Confirmation

2026-12-27に、git-lfs 3.8.1で確かめた。guardrailsの実際の2 commitでの`git lfs pre-push --dry-run`は、設定なしで終了code 2、`lfs.locksverify=false`を付けると0だった。作り物のrepoと、必ず401を返す手元のserverで、共有のhookを動かして7通り試した。LFSの変更が無いpushは、確認ありで止まり、確認なしで通った。確認なしでも、LFSの変更があるpush、その送り直し、途中のcommitにだけ変更があるpush、本体が手元にも無いpush、serverにつながらないpushは、どれも止まり、commitも公開されなかった。日常の経路でのguardrailsへの実際のpushは未確認で、この設定を含む最初の公開で確かめる。

## Pros and Cons of the Options

`.lfsconfig`は、差分をreviewでき、cloneし直しても残る。毎回の認可は安全だが、LFSに関係の無い公開でも本人の操作が要る。`.git/config`は、repoに残らず、cloneし直すと消える。hookの判定を変える案は、LFSのファイルが変わったかを自前で判定することになり、間違えると本体の無いcommitを公開する。brokerでLFSを許可する案は、日常の経路で送れる物が広がり、今回の問題には要らない。

## Review Conditions

LFSのファイルをlockして使い始めるとき、credential-brokerでLFSを許可するとき、git-lfsの更新で`pre-push`の動きが変わったときに見直す。戻すときは、この設定を入れたcommitをrevertする。一時的に確認を戻すだけなら、手元で`git config lfs.locksverify true`を使う（手元の設定が`.lfsconfig`より優先される）。

## More Information

- ワークスペースの決定記録：NZ-ADR-0223（credential-brokerはLFSを通さない）、NZ-ADR-0241（本人の認可で送る方法）
- git-lfs 3.8.1のsource：`commands/lockverifier.go`、`commands/uploader.go`、`config/git_fetcher.go`
