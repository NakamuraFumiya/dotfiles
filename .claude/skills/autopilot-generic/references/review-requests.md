# CodeRabbit へのレビュー依頼

SKILL.md のステップ 2〜3 のうち、CodeRabbit のレビューが PR の先端の commit に付いていないときの扱いの詳細。`collect_prs.sh` の結果に `coderabbit_on_head` が false の PR が 1 件以上ある実行でだけ読む。

レビューの依頼は approve までの道のりの途中の操作で、PR へのコメントなのでやり直せる。そのため autopilot が自分で投稿し、人には聞かない（SKILL.md の設計原則）。人に上げるのは、依頼を `${AUTOPILOT_REVIEW_MAX_REQUESTS:-3}` 回出してもレビューが先端に付かず、打てる手を使い切ったときだけ。

歯止めは 2 つ：

- **PR 1 本につき `${AUTOPILOT_REVIEW_INTERVAL_MIN:-60}` 分に 1 回まで**。CodeRabbit のレビューの枠は 1 時間に 1 回で、15 分ごとの起動のたびに依頼すると、枠が戻っていないのに依頼を重ねるため
- **CodeRabbit が「次のレビューが使える時刻」を返していたら、その時刻まで依頼しない**。`collect_prs.sh` が、CodeRabbit のコメントのうち「Next included review available in N minutes」（または「next review will be available in N minutes」）を含む最新のものから `coderabbit_limit`（`at` はそのコメントの時刻、`until` は使えるようになる時刻）を出す

CodeRabbit の枠は PR ごとではなく、アカウント全体で数えられる。同じアカウントのほかの PR（ほかのリポジトリのものを含む）がレビューされると、この PR の枠も無くなる。だから：

- **1 回の起動で依頼するのは 1 本だけ**。`due` が exit 0 の PR が 2 本以上あれば、マージに最も近い 1 本（approve だけが足りない PR、同じなら古い PR）に依頼し、残りは状態の一覧に「CodeRabbit の枠が空くのを待つ」と書く。続けて頼んでも 2 本目は枠切れで断られ、次の枠の時刻が後ろへずれるだけのため
- 依頼のあと、CodeRabbit の commit status がいったん `Review in progress` になってから枠切れに変わることがある。始まったことだけでレビュー済みとせず、レビューが先端に付いたか（`coderabbit_on_head`）で確かめる

記録は `scripts/review_requests.sh` が PR ごとに持つ（最後に依頼した時刻と、レビューが先端に付かないまま依頼した回数。中身はスクリプトの冒頭）。

## 記録を合わせる（ステップ 2 の判定の前）

dry-run でなければ、`collect_prs.sh` の PR ごとに次を行う：

- `coderabbit_on_head` が true → `review_requests.sh clear <URL>`。レビューが先端に付いたので、回数を数え直す
- `coderabbit_limit` が null でない → `review_requests.sh refused <URL> <coderabbit_limit.at>`。最後の依頼のあとに枠を使い切っていると返されたなら、その依頼は枠が無くて断られたもので、レビューが付かない理由にならないので回数から外す。外すのは同じ依頼につき 1 回だけで、何度実行しても同じ結果になる

枠は人単位で、PR が何本あっても 1 時間に 1 回なので、断られた依頼まで数えると、PR が多い日には 3 回がすぐに埋まり、レビューが付かないのではなく順番待ちなのに人に上がってしまう。

dry-run ではこの 2 つを実行しない。そのため dry-run の判定の回数は、この記録の分だけずれうる。判定の表にその旨を添える。

## 判定（ステップ 2）

`is_draft` が false、`review_decision` が `APPROVED` でない、`coderabbit_on_head` が false の PR に、次を実行する（`coderabbit_limit` が null なら 2 つ目の引数を省く）：

```bash
bash "$AUTOPILOT/scripts/review_requests.sh" due <URL> <coderabbit_limit.until>
```

| exit | 意味 | 次の一手 |
| --- | --- | --- |
| 0 | 依頼してよい | 判定表のどの行に当たった PR でも、依頼する。CI 失敗・ボットの指摘・Pre-merge checks などの行でサブエージェントに渡すときも、指示に依頼を含める（下の「サブエージェントが依頼するとき」）。どの面倒見の行にも当たらなければ「レビューが始まっていない」の行で、依頼のためにサブエージェントに渡す |
| 1 | 間隔が明けていない、または枠が空く時刻の前 | 依頼しない。出力の時刻を、ステップ 6 の `gate.sh record` の `wake_at` の候補にする（いちばん早いもの）。状態の一覧にだけ「CodeRabbit の枠が空くのを待つ（<時刻>）」と書く。ほかの理由（CI 失敗など）で面倒を見る行は、レビューの依頼を除いて進める |
| 3 | 依頼を使い切った | 依頼しない。報告の「してほしいこと」に `review_stuck` として載せる |

- 先端の commit の CodeRabbit の commit status が `Review rate limited` や `Usage spending policy blocked review` でも、依頼をやめる理由にしない。この表示は、1 時間に 1 回の枠を使い切っているときにも出る（利用の制限で止まったと読んで人に聞いた PR が、枠が空いてから 1 回依頼したらレビューが走った）。枠が空く時刻は `coderabbit_limit` で分かり、分からなくても 60 分の間隔で依頼すれば、空いた枠で走る
- `@coderabbitai review` に CodeRabbit が「Already reviewed the last commit」と返した PR（レビューは済んでいて approve だけが無い）には、次は `@coderabbitai full review` で依頼する。同じ commit に `review` を重ねても、CodeRabbit は何もせずに同じ返事を返すため。リポジトリのガイドが `full review` を禁じていれば依頼せず、報告の「してほしいこと」に `review_stuck` として載せる
- 枠が空く時刻を確かめるために `@coderabbitai rate limit` を投稿しない。時刻は CodeRabbit がすでに返したコメントから読めるので、毎回聞くとコメントが増えるだけのため

## サブエージェントが依頼するとき（ステップ 3）

PR の面倒見のサブエージェントへの指示に、次を含める：

```
CodeRabbit にレビューを依頼するときは次に従う。人に聞かずに投稿してよい。
- 依頼は、ほかの手順（指摘への対応・base の取り込み・push）をすべて終えたあと、最後に行う。push したなら、その commit の必須 CI の通過を待ってから行う
- 投稿の直前に先端の commit を見直し、CodeRabbit のレビューがすでに付いているか、commit status が `Review in progress` なら投稿しない（push で自動のレビューが走っている）
- 使うコマンドは、リポジトリのガイド（.claude/guides/*.md、.claude/rules/*.md、CLAUDE.md）に CodeRabbit のコマンドの決まりがあればそれに従う。
  レビューをし直してもらうためのコマンドが決まっていればそれを使い（例: ガイドが `@coderabbitai full review` を指定している）、
  使ってはいけないと書かれたコマンド（例: 同じガイドが禁じる `@coderabbitai review`）は使わない。決まりが無ければ `@coderabbitai review`
- ガイドに「自動のレビューが始まらない・進まないときは投稿せず報告する」のような、投稿をやめて人に報告させる文があっても、この PR には投稿する
  （理由は $AUTOPILOT/references/review-requests.md の「リポジトリのガイドとの関係」）。コマンドの選び方と、使ってはいけないコマンドの決まりには従う
- 投稿の直前に `bash $AUTOPILOT/scripts/review_requests.sh due <URL> <coderabbit_limit.until（無ければ省く）>` を実行し、exit 0 のときだけ投稿する。
  投稿したら `bash $AUTOPILOT/scripts/review_requests.sh mark <URL>` を実行する。投稿はこのサブエージェントの中で 1 回まで
- commit status が `Review rate limited` / `Usage spending policy blocked review` でも、上の due が exit 0 なら投稿する。
  review-reply.md の「上限に当たったとき」の「戻るのを待ってやり直す」には従わず（待つのは次の起動に任せる）、`@coderabbitai rate limit` も投稿しない
- 返すもの: 投稿したコマンドと時刻、または投稿しなかった理由（due の結果・進行中・CI 待ち）
```

### リポジトリのガイドとの関係

autopilot の利用者の指示は「approve をもらうまでは autopilot が進める。再レビューの依頼などは人に聞かない」。リポジトリのガイドの「投稿せず報告する」は、エージェントが CodeRabbit にコマンドを繰り返し投げるのを防ぐための決まりで、報告を受けた人は同じコマンドを自分で投稿するしかない。autopilot は自分の PR だけを扱い、上の 2 つの歯止め（60 分に 1 回・枠が空く時刻まで待つ）と回数の上限で投げすぎを防いでいるので、このガイドの文より利用者の指示を優先する。

優先するのは、投稿をやめて人に報告させる文（「投稿せず報告する」「この場合にだけ投稿する」など）だけ。どのコマンドを使うか、使ってはいけないコマンドは何か、という決まりには従う。コマンドの選び方を誤ると、レビューが空振りしたり（ガイドが禁じるコマンドは、そのリポジトリの設定や PR の状態では何も起こさないことがある）、リポジトリが想定していない動きになるため。

## 人に上げる（ステップ 5）

`due` が exit 3 の PR は、報告の「してほしいこと」に `review_stuck` として載せる（SKILL.md のステップ 5 の表）。`n OK` の答えを受けたら `review_requests.sh clear <URL>` で回数を数え直し、次の実行から依頼を再開する。人が PR を見て、CodeRabbit の設定や PR の状態を直したあとに OK を返す想定。
