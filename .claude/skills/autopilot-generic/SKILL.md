---
name: autopilot-generic
description: Use when 自分にアサインされたチケットと自分の open PR を、人が 1 件ずつ指示せずに auto approve まで進めたいとき。`autopilot` ラベルの付いた未着手チケットを ship-generic の無人モードで実装し、自分の PR の CI 失敗・ボット指摘・base とのコンフリクト・動作確認の残りを片付け、人の判断が要るものは Slack の通知先（指定したチャンネルか自分宛て DM）で質問して保留する。引数なしで動き、定期実行でも使える。マージとリリースはしない。特定のプロジェクトに依存しない汎用版なので、プロジェクト固有の版の autopilot スキルが入っている環境では、そちらを使う。
---

# 自分のチケットと PR の自動巡回（autopilot-generic）

1 回の実行で、自分のチケットと自分の PR を巡回し、それぞれを ship-generic で 1 段ずつ先へ進める。フローは：

```
0. ロックを取る（scripts/lock.sh）。別の実行が進行中なら何もせず終わる
   続けて認証・環境を確かめる（scripts/preflight.sh）
1. 対象を集める（Linear のチケット / scripts/collect_prs.sh / scripts/parked.sh）
2. 1 件ずつ状態を判定して次の一手を決める
3. 1 件ごとにサブエージェントへ渡して実行する
4. 人の判断が要るチケットは Slack の通知先で質問し、保留にする
5. 報告を 1 通まとめ、動きがあった実行なら同じ内容を通知先にも送る
6. ロックを外す（scripts/lock.sh）
```

`AUTOPILOT_DRY_RUN=1` のときは 0〜2 だけを行い、判定の表と事前確認の結果を報告して終わる（下の「dry-run」）。

引数は取らない。人が見ていない定期実行を前提に、どこで止まっても次の実行で続きから拾えるようにする。

**このファイルの読み方:**

- この SKILL.md はフロー制御だけを持つ。実装・動作確認・レビュー対応の中身は ship-generic のファイルに任せ、ここでは書かない。
- 以下、`$AUTOPILOT` はこの SKILL.md が置かれているディレクトリ、`$SHIP` は ship-generic スキルのディレクトリを指す。`$SHIP` は `$AUTOPILOT` と同じ階層の `ship-generic`（例: `~/.claude/skills/ship-generic`）。見つからなければ「ship-generic スキルが入っていない」と報告して終わる。
- Slack の送り先を「通知先」と呼ぶ。`AUTOPILOT_SLACK_CHANNEL` があればそのチャンネル、無ければ自分宛て DM。
- 状態ファイルの置き場は `${XDG_STATE_HOME:-$HOME/.local/state}/autopilot-generic/`（以下 `$STATE`）。プロジェクト固有の版の autopilot と同じ PC に入れても、ロック・保留・実行結果が混ざらないよう、置き場を分けている。

**設計原則:**

- **本体のコンテキストには判定と結果だけを残す**。チケット・PR ごとの作業はサブエージェントに渡し、作業の途中経過を本体に持ち込まない。件数が増えても本体が判断を誤らないようにするため。
- **決定論的に決められる手順は scripts/ のスクリプトに任せ、LLM は結果（exit code・stdout）だけを使う**。PR の状態の収集、ロック、保留の読み書きがこれに当たる。PR の状態は `collect_prs.sh` の JSON だけで判定し、別途 PR を開いて読み直さない。
- **人が判断する箇所を、実装の前の 1 点に寄せる**。ship-generic の無人モードが「人の判断が要る」と返したら、そのチケットは実装に入らず質問にして保留する。推測で方針を決めて進めない。
- **graceful degradation を徹底する**。1 件の失敗で実行全体を止めない。失敗した件は報告の「手を付けられなかったもの」に載せて次へ進む。
- **トークンを表示しない**。ship-generic の注意事項と同じく、実値を echo / ログ / PR 本文 / Slack に出さない。

## 前提セットアップ

- `gh` CLI 認証済み・`jq`
- ship-generic スキル（この SKILL.md と同じ階層に置く）と、ship-generic の前提セットアップ
- Linear MCP（チケットの取得に使う。無ければ新規着手を skip し、PR の面倒見だけ行う）
- Slack MCP（通知先への質問と報告に使う。無ければ送らず、最後の報告にだけ載せる）
- 作業対象のリポジトリが `~/<リポジトリ名>` に clone されていること（ship-generic の `scripts/worktree.sh` は clone の中で実行する）。無いリポジトリの件は「手を付けられなかったもの」に回す

環境変数（いずれも任意）：

| 変数 | 既定 | 意味 |
| --- | --- | --- |
| `AUTOPILOT_LABEL` | `autopilot` | 新規着手の対象にするチケットのラベル名 |
| `AUTOPILOT_MAX_NEW` | `2` | 1 回の実行で新しく着手するチケットの上限 |
| `AUTOPILOT_SLACK_CHANNEL` | 未設定 | 通知先にする Slack のチャンネル ID。未設定なら自分宛て DM。ID はスキルのファイルに書かず、`~/.zprofile` などで export する（`run.sh` はログインシェルの環境で動くので届く） |
| `AUTOPILOT_OWNER` | 未設定 | PR を集める範囲を、この owner（GitHub の組織かユーザー）のリポジトリに絞る。未設定なら owner で絞らず、自分が author の open PR をすべて集める |
| `AUTOPILOT_PIN_REPO_PATTERN` | 未設定 | 正式版でない版（Go の pseudo-version、npm の git の commit 指定）で取り込んでいるかを見る依存先のリポジトリ（`owner/repo`）の正規表現（`grep -E`）。API 定義のリポジトリなどを指定する。未設定なら dev-pin を見ない |
| `AUTOPILOT_TOKEN_VARS` | 未設定 | 動作確認に使うトークンの環境変数名を空白区切りで並べる。事前確認で設定されているかだけを見る。未設定なら確かめない |
| `AUTOPILOT_DRY_RUN` | 未設定 | `1` のとき、判定までを行って報告するだけにする（下の「dry-run」） |
| `AUTOPILOT_STALE_DAYS` | `3` | PR の最終更新からこの日数を超えたら、更新が止まっている PR として面倒見をしない（`collect_prs.sh` が `stale` に反映する） |
| `AUTOPILOT_SCHEDULE` | `9:00,13:00` | `schedule.sh install` で登録する実行時刻（平日） |
| `AUTOPILOT_TIMEOUT_SEC` | `18000` | `run.sh` がこの秒数を超えた実行を止める |

---

## ステップ 0: ロックを取る

```bash
bash "$AUTOPILOT/scripts/lock.sh" acquire
```

- exit 0 → 続ける。
- exit 3（別の実行が進行中）→ **何もせず終わる**。通知先にも送らない。同じチケット・同じ PR を 2 本の実行が同時に触ると、二重の PR や二重の返信になるため。

ロックを取ったら、以降どのステップで終わる場合も（途中で失敗した場合も）最後にステップ 6 でロックを外す。

### 認証・環境の事前確認

```bash
bash "$AUTOPILOT/scripts/preflight.sh"
```

`gh` / `tokens` / `coderabbit` / `docker` の項目ごとに `ok`（true / false / 確かめる対象が無ければ null）と、false のときに人が打つコマンド `fix` を JSON で返す。`tokens` は `AUTOPILOT_TOKEN_VARS` に並べた環境変数が設定されているかだけを見る。期限は見ない。トークンの実値は出力しない。`previous_run` は `run.sh` が書いた直近の実行結果。

- `gh` が false → GitHub を何も読めないので、報告（「認証・環境の不足」だけ）を出してステップ 6 でロックを外して終わる。
- それ以外が false でも巡回は続ける。足りない工程は ship-generic が TODO 残しに落とす。
- 報告の「認証・環境の不足」に載せるもの：
  - ok が false の項目と、その `fix`
  - `previous_run.ok` が false のとき「前回の実行は失敗した」と、その `finished_at`・`exit_code`（`timed_out` なら時間超過）・`log`
  - Linear MCP・Slack MCP はシェルから確かめられない。それぞれ最初の呼び出しが失敗したら、ここに載せる

## ステップ 1: 対象を集める

この先の Linear・Slack の呼び出しは読み取りだけ。書き込み（Slack への送信・保留の記録）はステップ 4 以降で行う。

### チケット

Linear MCP で、次をすべて満たすチケットを集める：

- 担当者が自分（assignee `me`）
- ラベル `${AUTOPILOT_LABEL:-autopilot}` が付いている（一覧のツールでラベルを絞れなければ、取得後に絞る）
- ステータスが Todo（未着手）

各チケットの ID・タイトル・`updatedAt` を控える。

### PR

```bash
bash "$AUTOPILOT/scripts/collect_prs.sh" > "$STATE/prs.json"   # $STATE はステップ 0 の lock.sh が作る
```

自分が author の open PR（`AUTOPILOT_OWNER` があればその owner のリポジトリだけ）を集め、1 件ごとに次の項目を JSON 配列で返す。各項目の意味はスクリプト冒頭のコメントを見る。

- `is_draft` / `review_decision` / `required_checks.state`（`pass` / `fail` / `pending` / `none`）/ `unresolved_threads`（`bot` / `human`）/ `pre_merge_checks`（結果ごとの件数）/ `base.merge_state` / `updated_at` / `stale` / `verify_todo` / `depends_on` / `dev_pin` / `head_ref` / `labels`
- 1 件ぶんの取得に失敗した PR は `error` だけを持つ。その PR は判定せず「手を付けられなかったもの」に回す
- exit 1（一覧そのものを取れない）→ PR の面倒見を skip し、報告に書く

### 保留

```bash
bash "$AUTOPILOT/scripts/parked.sh" list
```

前回までに保留にしたチケットの一覧（チケット ID → 保留時刻・保留時の `updatedAt`・質問を送った通知先のチャンネル（`notify_channel`）と ts（`notify_ts`））。

## ステップ 2: 1 件ずつ状態を判定する

上の行から順に見て、最初に当てはまった行の一手を採る。

| 対象 | 状態 | 次の一手 |
| --- | --- | --- |
| チケット | 保留中で、保留後に動きが無い（下の「保留を解く条件」をどちらも満たさない） | 飛ばす |
| チケット | 保留中で、保留後に動きがある | 保留を解き、返信の内容を追加の指示として ship-generic を無人モードで最初から実行する |
| チケット | 未着手（Todo） | ship-generic を無人モードで最初から実行する |
| PR | `stale` が true（最終更新から `${AUTOPILOT_STALE_DAYS:-3}` 日を超えている） | 面倒見をしない。下の dev-pin と「マージ可」の行だけ続けて見て、どちらにも当たらなければ報告の「人の対応待ち」に「更新が止まっている PR」として載せる。面倒見の行（`review-reply.md` / `verify.md`）は適用しない |
| PR | `dev_pin` があり、どれかの `released_in` が null でない | 差し替えず、「差し替え可能」として報告に載せる。下の行も続けて見る |
| PR | `review_decision` が `APPROVED`、`required_checks.state` が `pass` か `none`、`base.merge_state` が `DIRTY` でも `UNKNOWN` でもない、`unresolved_threads.bot` が 0、`pre_merge_checks` が null かすべて `Passed`、のすべて | 何もせず「マージ可」として報告に載せる。**マージもリリースもしない**。approve 済みでも条件を満たさない PR は、`stale` でなければ下の面倒見の行に、`stale` なら「人の対応待ち」に回る |
| PR | `required_checks.state` が `fail`、`unresolved_threads.bot` が 1 以上、`pre_merge_checks` に `Passed` 以外の結果がある、`base.merge_state` が `DIRTY`（base とコンフリクト）、のいずれか | ship-generic の `review-reply.md` を単体で実行する |
| PR | `is_draft` が true で `verify_todo` が true | ship-generic の `verify.md` を単体で実行し、続けて `review-reply.md` を実行する |
| PR | どれにも当たらない（CI の実行中・レビュー待ちなど） | 何もしない。報告にも載せない |

- 保留を解く条件：`parked.sh changed <ticket> <現在の updatedAt>` が exit 0（チケットが保留後に更新された）、または質問のスレッドに、指示として扱う返信が 1 件以上ある。スレッドは Slack MCP のスレッド読み取りツールで `notify_channel` と `notify_ts` を渡して読む。
  - 返されたメッセージのうち、ts が `notify_ts` と同じものは質問の親メッセージなので、返信に数えない（チャンネルでは親メッセージの先頭に自分へのメンションが入っているが、送り手やメンションで判定せず ts で除く）。
  - 自分宛て DM のときは、残った返信をすべて指示として扱う（返信できるのは自分だけ）。
  - チャンネルのときは、自分以外も返信できるので、送り手が自分（Slack MCP のプロフィール取得ツールで引いた自分のユーザー ID）の返信だけを指示として扱う。ほかの人の返信は指示にせず、報告の「保留中の質問」に「ほかの人の返信あり」と添える。
  - 通知先に送れずに保留した件（`notify_channel` が null）は、チケットの更新だけで判定する。
- 更新が止まっている PR に触らないのは、autopilot が進めている PR は巡回のたびに更新されるので、更新が止まっているのは人が寝かせたか不要になったものだから。無人で動かして Open にすると、人の意図に反する。
- `base.merge_state` が `UNKNOWN`（GitHub がまだマージできるかを計算していない）の PR は、「マージ可」にも面倒見の `DIRTY` にも数えず、次の巡回で判定する。
- base が進んだだけ（`base.behind_by` が 1 以上、`base.merge_state` が `BEHIND`）では面倒見の対象にしない。巡回のたびに base を取り込んで push すると、CI と CodeRabbit のレビュー回数を毎回使うため。base の取り込みは、ほかの理由で面倒を見るときに `review-reply.md` の手順の中で行われるぶんだけにする。
- `unresolved_threads.human` だけが残る PR は、人のコメントに無人で返信しないため、面倒見の対象にしない（ship-generic の `review-reply.md` と同じ扱い）。報告の「人の対応待ち」に載せる。
- `depends_on` に OPEN の PR がある stacked PR でも、判定は同じ表で行う。base の遅れの取り込みは ship-generic の `review-reply.md` に任せる。
- 判定結果を「対象 → 状態 → 次の一手」の表 1 つにまとめてから、ステップ 3 に進む。

### dry-run

`AUTOPILOT_DRY_RUN` が `1` のとき（`echo "${AUTOPILOT_DRY_RUN:-}"` で確かめる）は、ここで止める。判定の表と事前確認の結果を報告し、ステップ 6 でロックを外して終わる。サブエージェントを起動しない・Slack に送らない・保留（`parked.json`）を書き換えない。判定を信用できるかを確かめるためと、定期実行の動作確認のために使う。

## ステップ 3: 実行する

1 件ごとに別のサブエージェント（Agent ツール）に渡す。本体はサブエージェントの返した結果だけを受け取る。

並べ方：

- **PR の面倒見を先に、並列 3 件まで**で回す。3 件を超えるぶんは、先に渡した件が終わってから渡す。
- **新規着手はそのあと、直列で `${AUTOPILOT_MAX_NEW:-2}` 件まで**。保留を解いて再実行するチケットも新規着手の数に含める。上限を超えたぶんは次の実行に回し、報告に「次回に回した」と書く。新規着手は動作確認でローカルサーバのポートを使い、CodeRabbit CLI のレビュー回数の枠（人単位）も使うので、並べると食い合う。PR の面倒見と同時に走らせないのも同じ理由。

### チケット（新規着手・保留を解いた再実行）のサブエージェントへの指示

次の内容を必ず含める：

```
チケット <TICKET>（<タイトル>）を ship-generic の無人モードで実行する。

- $SHIP/SKILL.md を読み、`/ship-generic <TICKET> --unattended` として手順に従う
- 作業するリポジトリはチケットの内容から決め、~/<リポジトリ名> の clone の中で scripts/worktree.sh を実行する。
  リポジトリを 1 つに決められなければ実装に入らず、無人モードの停止と同じ形式で「どのリポジトリか」を質問として返す
- （保留を解いた再実行のときだけ）追加の指示: <質問のスレッドの、指示として扱う返信、またはチケットの更新内容>
- 最後に、ship-generic の「完了報告」の項目をそのまま返す。無人モードで止まったときは、ship-generic が返す「外れた条件・質問・選択肢」をそのまま返す
- マージ・リリース・Linear へのコメントの書き込みはしない
```

### PR（面倒見）のサブエージェントへの指示

次の内容を必ず含める：

```
PR <URL> の <review-reply.md の単体実行 / verify.md の単体実行のあと review-reply.md> を、人を待たない前提（--unattended）で行う。

- 判定の根拠: <collect_prs.sh の該当項目（例: required_checks.state=fail, failed=[Test]）>
- ~/<リポジトリ名> の clone の中で、PR のブランチ <head_ref> を `bash $SHIP/scripts/worktree.sh <チケット ID> <summary>` で用意する
  （<head_ref> が「<チケット ID>/<summary>」の形でなければ worktree.sh は使えないので、何もせずその旨を返す）
- $SHIP/<該当ファイル> を読み、その手順に従う。base が遅れていれば取り込んで push する（force push はしない）
- PR を Open にしてよいのは、review-reply.md の手順が Open を求めるときだけ
- 終わったら `bash $SHIP/scripts/cleanup.sh <worktree>` で片付ける
- 最後に、ship-generic の「完了報告」の項目のうち該当するもの（CI の結果・動作確認の結果・レビューボット対応の結果・worktree 後片付けの結果）をそのまま返す
- マージ・リリース・人のコメントへの返信・他人の PR への操作はしない
```

サブエージェントが失敗した、または結果を返さなかった件は、理由を添えて「手を付けられなかったもの」に載せる。再試行は次の実行に任せ、この実行の中では繰り返さない。

## ステップ 4: 人に聞くことを保留にする

ship-generic の無人モードが「外れた条件・質問・選択肢」を返したチケットは、実装に入っていない。次を行う：

1. **質問を通知先に送る**。1 チケット 1 メッセージ。自分のユーザー ID は Slack MCP のプロフィール取得ツール（ユーザー ID を省くと自分が返る）で引く。送信ツールの宛先は、`AUTOPILOT_SLACK_CHANNEL` があればそのチャンネル ID、無ければ自分のユーザー ID（自分宛て DM になる）。チャンネルに送るときは、メッセージの先頭に自分へのメンション `<@自分のユーザー ID>` を付ける。チャンネルへの投稿だけでは通知が鳴らないため。自分宛て DM には付けない（DM は元から通知される）。ユーザー ID はスキルのファイルに書かず、毎回プロフィール取得ツールで引く。文面は次の形：

   ```
   <@自分のユーザー ID>   ← チャンネルのときだけ
   【autopilot-generic の確認】<TICKET> <タイトル>
   <チケットの URL>

   止まった理由: <外れた条件を、前提を知らない人が読んでも分かる言葉で>
   質問: <何を決めてほしいか>
   選択肢:
   1. <案>（推奨: <理由>）
   2. <案>

   このスレッドに返信すると、次の実行で返信を指示として続きから進めます。
   ```

   チケットや方針を見ていない状態で読んでも答えられるように書く。識別子だけを並べず、何が起きるかを書く。

2. **保留を記録する**。送信結果のチャンネル ID と ts を渡す：

   ```bash
   bash "$AUTOPILOT/scripts/parked.sh" add <TICKET> <チケットの updatedAt> <送信結果のチャンネル ID> <送信結果の ts>
   ```

   Slack MCP が無い・送信に失敗したときは送らず、チャンネルと ts に `""` を渡して記録し、質問は最後の報告にだけ載せる。

3. 保留を解いて再実行したチケットは、ship-generic に渡す前に `parked.sh remove <TICKET>` で保留を外す。再実行でもう一度止まったら、1〜2 をやり直す（新しいメッセージになる）。

## ステップ 5: 報告をまとめる

最後に、次の見出しで報告を 1 通にまとめる。読む順（人が手を動かす必要が大きい順）に並べ、当てはまる件が無い見出しは書かない。GitHub やレビューボットからの通知を個別に追わなくても、この報告だけで自分の PR の状態が分かるようにする。

1. **認証・環境の不足**: ステップ 0 の事前確認と MCP の失敗で見つかったもの。項目ごとに `fix` を添える
2. **保留中の質問**: チケット ID・タイトル・質問の要点。今回新しく保留にしたものと、前回から続いているものを分ける。チャンネルでほかの人の返信が付いているものには「ほかの人の返信あり」と添える
3. **マージ可**: approve 済みで必須チェックも通り、コンフリクトの無い PR の URL
4. **進めたもの**: チケット → PR の URL と到達した段階（draft PR 作成 / 動作確認済み / Open / auto approve 済み など）。PR の面倒見は PR の URL と、やったこと（CI を直した・指摘に返信した・base を取り込んだ など）
5. **人の対応待ち**: 人のコメントが未解決の PR、更新が止まっている PR（`stale` が true で「マージ可」に当たらないもの。最終更新日を添える）など、無人では進めないもの
6. **差し替え可能な dev-pin**: PR の URL、取り込んでいる版（`dev_pin[].ref`）と、取り込み元を含むリリース（`released_in`）
7. **手を付けられなかったもの**: 対象と理由（状態を取得できなかった・clone が無い・サブエージェントが失敗した・上限で次回に回した など）

同じ内容を通知先にも 1 通送る（質問とは別のメッセージ）。チャンネルに送るときは、質問と同じく先頭に自分へのメンションを付ける。定期実行では人が画面を見ていないため。**「認証・環境の不足」「進めたもの」「保留中の質問（今回新しく保留にしたもの）」「手を付けられなかったもの」がどれも無い実行では送らない**。動きの無い実行のたびに同じ報告が届くと、読まれなくなるため。

### 通知は Slack の通知先 1 か所だけ

autopilot-generic からの通知は Slack の通知先（`AUTOPILOT_SLACK_CHANNEL`、無ければ自分宛て DM）1 か所だけにする。ntfy・メール・Linear のコメントには出さない。通知の出口が複数あると、どこを見れば全部が分かるのかが分からなくなるため。

- 報告は 1 回の実行につき 1 通
- 質問は 1 チケット 1 通。答えをスレッドへの返信で受け取るので、報告とは別のメッセージにする
- 唯一の例外は、`run.sh` が claude の起動自体に失敗したとき（ログアウト・時間超過・非ゼロ終了）。Slack に送る手段が無いので、`run.sh` が macOS の通知を 1 つ出し、`$STATE/last_run.json` に結果を書く。次の実行は事前確認でそれを読み、報告の「認証・環境の不足」に「前回の実行は失敗した」と載せる

## ステップ 6: ロックを外す

```bash
bash "$AUTOPILOT/scripts/lock.sh" release
```

途中のステップで失敗して終わる場合も、必ず実行する。外し忘れたロックは 6 時間たつと次の実行が取り直すが、それまでの実行はすべて何もせず終わる。

---

## やらないこと

- PR のマージ、リリース（approve 済みでも「マージ可」と報告するだけ）
- `autopilot` ラベル（`AUTOPILOT_LABEL`）の無いチケットへの着手
- 他人の PR への操作（自分が author の PR だけを扱う）
- Linear のチケットへのコメントの書き込み。ステータスと担当者の更新は ship-generic の既存の挙動のまま
- dev-pin の正式版への差し替え（報告するだけ）

## 引数の形式

```
/autopilot-generic                → 1 回巡回して報告する
```

## 定期実行にする

1. まず `AUTOPILOT_DRY_RUN=1` で 1 回実行し、判定の表が正しいかを確かめる
2. 手動で `/autopilot-generic` を数回通す
3. `bash "$AUTOPILOT/scripts/schedule.sh" install` で launchd に登録する（ラベルは `dev.autopilot-generic.run`）。既定は平日の 9:00 と 13:00（`AUTOPILOT_SCHEDULE="9:00,13:00"` で変えられる。変えたら install し直す）。`schedule.sh plist` で登録内容を、`schedule.sh status` で登録の有無と直近の実行結果を見られる
4. 止めるときは `bash "$AUTOPILOT/scripts/schedule.sh" uninstall`

- launchd は `scripts/run.sh` を呼ぶ。`run.sh` はログインシェルの環境（PATH・`~/.zprofile` のトークン）で `cd "$HOME"` して `claude -p "/autopilot-generic"` を実行し、ログを `$STATE/logs/` に残す（直近 30 本）。`AUTOPILOT_TIMEOUT_SEC`（既定 5 時間）を超えたら止めてロックを外す
- Mac がスリープしている時刻の実行は行われない
