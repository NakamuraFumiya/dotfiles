# ship-cloud-generic: レビューボット対応（review-reply）

ship-cloud-generic パイプラインのステップ 10 で読む。**単体でも使える**：「ボットのコメントに対応して」と頼まれたら、現ブランチ（または指定 PR）を対象にこのファイルだけ実行する。

draft PR 作成後、PR を Open してレビューボット（Copilot / CodeRabbit）のコメント対応と Pre-merge checks の解消を完走する。返信の日本語は `principles.md` のライティング原則に従う（LLM っぽい定型・冗長を避ける）。

## PR を Open してレビューを完走する（フルパイプライン時）

ステップ 10 として実行するときは、コメント対応の前に PR を Open し、レビューが収束するまで面倒を見る。単体実行で「コメント対応だけ」を頼まれたときは、この節を飛ばして PR の状態を変えずコメント対応だけ行う。

PR の操作は `$SHIP/scripts/pr_*.sh`（REST だけを使う。SKILL.md の「クラウドのセッションで動かすとき」）で行う。`$SHIP` は ship-cloud-generic の SKILL.md が置かれたディレクトリ。

前提: CodeRabbit の自動レビューは、設定によって「draft の間は走らない」「特定のラベルが付いたら走る」などの条件が付く。リポジトリにレビュー対応のルール（`.claude/` 配下のガイド・rules など）があれば**そちらを正**とし、この節と食い違う点はルール側に従う。

1. **必須 CI を待つ**: `bash "$SHIP/scripts/pr_checks.sh" <n> --watch`（exit 0 = 通過 / 1 = 失敗か取り消し / 4 = 必須のチェックが 1 つも報告されていない）。fail したら修正して push（修正の試行は最大 2 回）。それでも通らなければ **draft のまま** TODO を完了報告に残して終了する（CI 未通過の PR を Open しない）。ステップ 6 で「⚠️ CI 未通過」を注記した PR も同様に Open せず人間に委ねる
   - draft の PR では必須チェックを動かさないリポジトリがある（`pr_checks.sh` が全件 `skipping` を返してすぐ終わる）。そのときは、SKILL.md のステップ 6 で手元の CI 一式が通っていることを根拠に 2 の draft の解除へ進み、Open のあとに `pr_checks.sh <n> --watch` で必須 CI の通過を待つ。fail したら上と同じく修正して push する（修正の試行は最大 2 回）。手元の CI が通っていない PR は、この分岐でも Open しない
2. **`bash "$SHIP/scripts/pr_ready.sh" <n>` で draft を外す**（これで CodeRabbit のレビューと Pre-merge checks が走り出す）。exit 5（REST に draft を外す操作が無く、`gh pr ready` も通らない。クラウドのセッション）のときは、SKILL.md の「クラウドのセッションで動かすとき」に従い、外せなければ draft のまま注記してこの節を終える
3. **Copilot の分を先に片付ける**: Copilot のレビューが設定されているリポジトリでは、draft を外した数分後には Copilot のレビューが着く。Copilot の利用枠が足りないと、「利用枠不足でレビューできない」旨の本文だけのレビューが付く。これは指摘なしとして扱い、完了報告に「Copilot は利用枠不足で未実行」と書く。CodeRabbit の完了を待たずにレビュー（`gh api repos/{owner}/{repo}/pulls/{n}/reviews --paginate`）と行コメントを取得し、Copilot の指摘があれば「コメントの取得」「各指摘への対応」の手順で対応・返信する。**Copilot は CodeRabbit と無関係に走るので、CodeRabbit の完了を関門にして待たない**
4. **CodeRabbit のレビュー完了を待つ**: 間隔を置いてポーリングする（60 秒間隔・15 分目安。待機手段が無い環境では数回に分けて確認する）。始まらない・進まないときは、まず CodeRabbit のレビュー回数の上限に当たっていないかを確かめる（下の「上限に当たったとき」）。上限が原因なら終了せず、戻るのを待ってやり直す。上限以外の理由で始まらないとき（必須 CI が通っていない、draft のまま、CodeRabbit の設定でレビューの対象外になっている等）は、コマンド投稿で急かさず、状況を報告して終了する。進行は次の順で判断する：
   - **リポジトリがレビューの開始をラベルで制御している場合**（`.coderabbit.yaml` の `auto_review.labels` などでラベルを起点にし、`.github/workflows/` の workflow が必須 CI の結果を見てそのラベルを付け外ししている）は、**ラベルの遷移**で判断する。この構成では、ラベルが付くまで（draft の間も、Open 直後で必須 CI がまだ走っている間も）CodeRabbit のチェックは「ラベル設定によりスキップ」の結論のままになる。この結論はスキップの証拠にならない。必須 CI が全て pass しても開始のラベルが付かないときだけ、スキップとみなして 15 分待たずに打ち切り、Copilot 分の対応を完了させて報告する
   - **ラベルで判断できるのは、リポジトリ自身がラベルを付けている場合だけ**。判定の前に、ラベルを付け外しする workflow と `.coderabbit.yaml` の設定があるかを確かめる。無いリポジトリではラベルは一生付かないので、ラベル不在をスキップとみなさない。その場合は CodeRabbit のチェックの結論（`Review in progress` → `Review completed` など）で進行を判断する
   - **上限に当たったときは、戻るのを待ってやり直す**。CodeRabbit の PR レビューには、人単位の回数の上限がある。枠の数え方と戻るまでの時間は決めつけず、`@coderabbitai rate limit` の返事で確かめる。同じ時間帯に複数の PR を出すと当たりやすい。当たったかどうかは次で見分ける：
     - CodeRabbit の commit status（context `CodeRabbit`）の description が `Review rate limited` または `Usage spending policy blocked review`。state は `success` のままなので、state では見分けられない。確かめ方: `gh api repos/<owner>/<repo>/commits/<head SHA>/status --jq '.statuses[] | select(.context=="CodeRabbit") | .description'`
     - PR 先頭の CodeRabbit の自動コメントに「Review limit reached … Next included review available in N minutes」が出ている
     - 文言は変わりうる。レビューが始まらないまま、description が `Review in progress` でも `Review completed` でもない文言になっているときは、下の手順 1 の `@coderabbitai rate limit` で確かめる

     レビューの開始をラベルで制御しているリポジトリでも、ラベルを付け替える workflow が上限の文言を知らなければ、上限中のラベルは開始のラベルのまま進まない。ラベルに上限が表れないことを、上限でない根拠にしない。

     手順：
     1. PR に `@coderabbitai rate limit` とコメントし、返信から残り時間を読む。上限中は「Your next review will be available in N minutes.」、戻っていれば「Reviews are available now.」が返る
     2. 上限中なら、N 分に数分の余裕を足して待つ。返ってくる残り時間は途中で変わる（聞き直すと、前の答えより大きく縮んでいることがある）。待ち終えたら 1 の `@coderabbitai rate limit` をもう一度投げ、まだ上限中なら新しい残り時間で待ち直す。上限中に `@coderabbitai review` を投げない（「Action not completed: Review rate limited」で弾かれるだけで、レビューは始まらない）
     3. 戻ったら `@coderabbitai review` を **1 回だけ**コメントする。上限が戻っても、レビューは自動では始まらない
     4. description が `Review in progress` になったこと（ラベルで制御しているリポジトリでは、ラベルがレビュー中のものに進んだこと）を確かめて、レビュー完了を待つポーリングに戻る。数分たっても進まなければ 1 からやり直す

     待っている間に、Copilot の分と PR 本文の対応など、CodeRabbit に依存しない作業を済ませる。
   - **上限でないのに、ラベルも結論も動かないときは、CodeRabbit の投稿そのものを事実として使う**。ラベルを付け替える workflow が CodeRabbit のチェックの結論の文言を読んでいる場合、CodeRabbit 側の文言が変わるとラベルの遷移が止まる。ラベルが途中で止まったまま進まない、または見たことのない結論の文言（上限の文言を除く）が出ているときは、`@coderabbitai rate limit` で上限でないことを確かめたうえで、15 分待たずに `gh api repos/<owner>/<repo>/pulls/<n>/reviews` と issue コメントで `coderabbitai[bot]` が **現在の head SHA** に対して walkthrough / レビューを投稿しているか確かめる。投稿があればレビュー完了とみなして 5 以降を続ける。無ければ中断せず、Copilot 分と本文の対応を完了させて終了する。どちらの場合も、完了報告に「**仕組みの変化の疑い**」として観測したラベル・結論の文言・head SHA を書き、直す候補（ラベルを付け外しする workflow、リポジトリのレビュー対応ルール、このファイル）を挙げる。ここで観測した文言を根拠にこのファイルの判定を書き換えない（人が仕組みを確かめてから直す）
5. **CodeRabbit のコメント対応**（下の「コメントの取得」以降の手順）。修正があれば CI → push 1 回。push で再レビューが走るので、次のレビュー完了を待って 4〜5 を繰り返す
6. **Pre-merge checks** を walkthrough コメントで確認する。FAIL があれば、そのチェックが本文に要求しているリポジトリルールを**読み直してから**解消する：
   - 本文だけで直る失敗 → push せず body を修正し（SKILL.md ステップ 8 の「PR body のメンテナンス」の手順で）、`pr_checks.sh <n>` で必須チェック成功を確認してから PR コメントで `@coderabbitai run pre-merge checks` を投稿する（`pr_comment.sh`）
   - コード起因の失敗 → コードを直して push（4〜5 の再レビューサイクルに戻る）
   - Ignore チェックボックスや `ignore` / `pause` / `configuration override` で回避しない
7. **終了条件**: 次をすべて満たしたら完走。①**Copilot と CodeRabbit の両方**について、開いているスレッドが無い（対応済み・返信済み） ②Pre-merge checks が Passed（設定されていなければ対象外） ③auto approve が設定されているリポジトリでは `coderabbitai[bot]` の approve が付いている。auto approve の有無はリポジトリの CodeRabbit 設定（`.coderabbit.yaml` / 組織設定）から判断し、設定が無い・確認できない場合は ①② で終了して「auto approve は対象外か不明」と報告する。approve を自分から要求しない（`@coderabbitai approve` は使わない）
8. **ループの続け方**: 再レビューの回数で打ち切らず、7 の終了条件を満たすまで 4〜6 を繰り返す。上限に当たったら 4 の「上限に当たったとき」の手順で待ってやり直す。push は全指摘に対応してから 1 回にまとめる（「各指摘への対応」）。push のたびに再レビューが走って上限の回数を使い、上限に当たりやすくなるため。ただし次のときは止めて、閉じたスレッド / 開いているスレッドと理由 / レビュー判定 / Pre-merge checks の結果を分けて報告して終了する：
   - 指摘に対応しない理由を返信したが、CodeRabbit が受け入れずスレッドが開いたまま（同じ論点で押し問答になる）。approve を得るために、妥当でないと判断した指摘に従わない
   - 人の判断が要るもの（仕様の決定、人のコメントへの対応、権限が無い操作）が残り、それが無いと終了条件を満たせない
   - 同じ指摘が、直しても繰り返し出る

スレッドは自分で resolve しない（CodeRabbit が返答や次のレビューで自分で閉じる）。人間のコメントを見つけたら、この時点でループを打ち切らず既存ボット分の対応は続けてよいが、人間分は手を付けず完了報告で引き継ぐ。

## コメントの取得

ボットは**非同期**でコメントを付ける（PR 作成直後は間に合わないことが多い）：

- まず `gh api repos/{owner}/{repo}/pulls/{n}/reviews --paginate`（レビュー）、`gh api repos/{owner}/{repo}/issues/{n}/comments --paginate`（PR コメント）、`gh api repos/{owner}/{repo}/pulls/{n}/comments --paginate`（行コメント）を確認する。owner/repo は `bash "$SHIP/scripts/repo.sh"` で取る。
- まだ付いていなければ 30〜60 秒ほど待って再取得を数回試みる。それでも無ければ「まだコメント無し」と完了報告に記して終了する（無理に待ち続けない）。
- **login の完全一致に注意**: CodeRabbit の行コメントの author login は `coderabbitai[bot]`（`[bot]` 付き）。`== "coderabbitai"` で絞ると漏れて「行コメント無し」と誤判定するので、`--paginate` で全件出して path/line で対応付ける。Copilot は、行コメントが `Copilot`、レビュー本体（reviews）が `copilot-pull-request-reviewer`（取得の仕方で `[bot]` が付くことがある）と、場所によって login が違う。両方で拾う。
- CodeRabbit は指摘をレビュー本文（reviews）と行コメント（comments）の両方に出す。**指摘の把握は両方から、返信は行コメントのスレッドへ**。行コメントに対応物が無い本文だけの指摘には、PR コメントで 1 回だけ返す。

## 各指摘への対応

**無人で実装・返信してよいのはボット（`Copilot` / `coderabbitai[bot]`）のコメントだけ。** 人間のレビューコメントを見つけた場合は、勝手に実装・返信せず完了報告で人間に引き継ぐ。ボットのコメントには返信して対応の証跡を残す（何も返さないと「未対応」に見える）：

- **既に自分の返信が付いている行コメントはスキップする**（`in_reply_to_id` で返信を対応付けて確認）。再実行時に同じ指摘へ重複返信・重複修正しないための冪等化。
- **妥当な指摘は実装に反映**する。commit は指摘ごとに分けてよい（返信のコミットリンク用）が、**push は全指摘への対応が終わってから 1 回にまとめる**。push のたびに CodeRabbit の再レビューが走って PR レビュー枠（人単位の回数の枠）を消費するため、指摘ごとに push しない。流れは **全指摘に対応 → CI（SKILL.md ステップ 6 と同じ一式）→ push 1 回 → まとめて返信**。返信に貼るコミットリンクは **push 済み**のハッシュで（push 前に返信するとリンク切れの返信になる）：
  - 返信フォーマット: `ご指摘ありがとうございます。[<shorthash>](https://github.com/{owner}/{repo}/commit/<shorthash>) で対応しました。`
  - push したら、返信の前に PR body を最新の差分に合わせて更新する（SKILL.md ステップ 8 の「PR body のメンテナンス」に従う。再取得 → 全置換に注意 → ずれた記述だけ直す）。
  - 返信は**単発 PR コメントではなく、該当行コメントへのスレッド返信**で返す：
    `bash "$SHIP/scripts/pr_comment.sh" <n> <reply.md> --reply-to <comment_id>`
- **対応不要と判断したものは理由を添えて返信**する（ユーザーから明示的に「返信不要」と言われた場合だけスキップ）。
- 複数リポジトリにまたがる stacked PR（例: API 定義のリポジトリ + 実装のリポジトリ）では**各 PR**でコメントを確認する。

ボット未対応でも hard-stop しない。対応状況を完了報告に記す。
