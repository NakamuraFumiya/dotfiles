---
name: autopilot-generic
description: Use when `/ship-generic <チケット> --unattended` で作った PR を approve まで進めたいとき、親 issue の登録（/autopilot-generic add）や Slack の通知先への投稿で作業を頼み、分割・実装・approve を定期実行に任せたいとき。CI 失敗・ボット指摘・コンフリクトを片付けてマージ可と報告し、画面を変える PR は人の OK まで確認待ちにする。マージとリリースはしない。特定のプロジェクトに依存しない汎用版なので、プロジェクト固有の版の autopilot スキルが入っている環境では、そちらを使う。
---

# 無人モードで作った自分の PR の自動巡回（autopilot-generic）

使い方は 3 つある：

- `/ship-generic <チケット ID> --unattended` で PR を作る。そのあとは autopilot の定期実行が、その PR を approve まで進める
- `/autopilot-generic add <親の ID>` で親 issue を登録する。そのあとは定期実行が、sub issue が無ければ分け、sub issue を Linear の順に ship-generic の無人モードで実装し、できた PR を approve まで進める
- 通知先のチャンネル（`AUTOPILOT_SLACK_CHANNEL`）に自分で書く（「PROJ-123 やって」「PROJ-100 を親で登録」「状況は？」など）。次の起動で読み取り、投稿のスレッドに受け付けた旨と結果を返す（`references/requests.md`）

1 回の実行で、ship-generic の無人モードで作った自分の PR と、登録した親の sub issue を巡回し、それぞれを 1 段ずつ先へ進める。フローは：

```
0. ロックを取る（scripts/lock.sh）。別の実行が進行中なら何もせず終わる
   続けて認証・環境を確かめる（scripts/preflight.sh）
1. 対象を集める（scripts/collect_prs.sh。親を登録していれば、Linear の sub issue と scripts/ticket_prs.sh・scripts/parked.sh も。
   通知先がチャンネルなら、そこに書いた依頼も scripts/requests.sh で）
2. 1 件ずつ状態を判定して次の一手を決める
3. 1 件ごとにサブエージェントへ渡して実行する
4. 人の判断が要るチケットは Slack の通知先で質問し、保留にする。画面を変える PR は、見た目の確認を頼む。依頼には、そのスレッドで受け付けた旨を返す
5. 報告を 1 通まとめ、前回の報告から変わったことがあれば通知先にも送る（scripts/report_state.sh）。依頼の結果は、そのスレッドに返す
6. 次の定期実行が claude を起動するかの判断に使う状態を記録し（scripts/gate.sh）、ロックを外す（scripts/lock.sh）
```

`AUTOPILOT_DRY_RUN=1` のときは 0〜2 だけを行い、判定の表と事前確認の結果を報告して終わる（下の「dry-run」）。

巡回は引数を取らない。人が見ていない定期実行を前提に、どこで止まっても次の実行で続きから拾えるようにする。

引数に `add` / `remove` / `list` を渡したときは、親の登録だけを行い、巡回せずに終わる（ロックも取らない）。状態のファイルを書き換えるだけで、Linear・GitHub・Slack には触れないため：

```bash
bash "$AUTOPILOT/scripts/parents.sh" add <親の ID>      # /autopilot-generic add <親の ID>
bash "$AUTOPILOT/scripts/parents.sh" remove <親の ID>   # /autopilot-generic remove <親の ID>
bash "$AUTOPILOT/scripts/parents.sh" list               # /autopilot-generic list
```

スクリプトの出力をそのまま返す。登録した ID が Linear に実在するかは、次の巡回で確かめる（読めなければ状態の一覧の「手を付けられなかったもの」に出る）。

**このファイルの読み方:**

- この SKILL.md はフロー制御だけを持つ。実装・動作確認・レビュー対応の中身は ship-generic のファイルに任せ、ここでは書かない。
- 登録した親と sub issue の扱い（読み方・判定・親を分ける手順）は `references/parents.md` にある。`parents.sh list` が 1 件以上返した実行でだけ読む。
- 通知先のチャンネルに書かれた依頼の読み方・振り分け・スレッドへの返し方は `references/requests.md` にある。`AUTOPILOT_SLACK_CHANNEL` が設定されている実行でだけ読む。
- CodeRabbit へのレビュー依頼（間隔・枠が空くまでの待ち・リポジトリのガイドのコマンド・人に上げる回数）は `references/review-requests.md` にある。`collect_prs.sh` の結果に `coderabbit_on_head` が false の PR がある実行でだけ読む。
- 画面を変える PR の見分け・見た目の確認・人の OK と直しの指示の扱いは `references/visual.md` にある。`collect_prs.sh` の結果に `visual.changes_screen` が true の PR がある実行と、画面の sub issue に着手する実行でだけ読む。
- 以下、`$AUTOPILOT` はこの SKILL.md が置かれているディレクトリ、`$SHIP` は ship-generic スキルのディレクトリを指す。`$SHIP` は `$AUTOPILOT` と同じ階層の `ship-generic`（例: `~/.claude/skills/ship-generic`）。見つからなければ「ship-generic スキルが入っていない」と報告して終わる。
- Slack の送り先を「通知先」と呼ぶ。`AUTOPILOT_SLACK_CHANNEL` があればそのチャンネル、無ければ自分宛て DM。
- 状態ファイルの置き場は `${XDG_STATE_HOME:-$HOME/.local/state}/autopilot-generic/`（以下 `$STATE`）。プロジェクト固有の版の autopilot と同じ PC に入れても、ロック・保留・依頼・実行結果が混ざらないよう、置き場を分けている。

**設計原則:**

- **本体のコンテキストには判定と結果だけを残す**。チケット・PR ごとの作業はサブエージェントに渡し、作業の途中経過を本体に持ち込まない。件数が増えても本体が判断を誤らないようにするため。
- **決定論的に決められる手順は scripts/ のスクリプトに任せ、LLM は結果（exit code・stdout）だけを使う**。PR の状態の収集、ロック、保留の読み書きがこれに当たる。PR の状態は `collect_prs.sh` の JSON だけで判定し、別途 PR を開いて読み直さない。
- **人が判断する箇所は「着手の前」と「最後」に寄せ、その間（approve までの道のり）では人を待たせない**。ship-generic が人の判断を実装方針の承認 1 点に集め、無人モードではそれを条件の機械判定に置き換えるのと同じ考え方。着手の前は、親の分け方と、ship-generic の無人モードの承認の条件（外れたら質問にして保留する。推測で方針を決めて進めない）。最後は、approve 後の見た目の確認と、マージ（autopilot は行わない）。
- **途中で詰まっても止めない**（ship-generic の graceful degradation と同じ）。レビューが付かない・CI が落ちる・CodeRabbit の枠が無い・認証が切れている、は自分で進めるか次の回に持ち越し、端末とログの状態の一覧にだけ書く。Slack の報告の本文には出さない。1 件の失敗で実行全体も止めない。
- **途中で人に上げるのは 2 つだけ**：打てる手を使い切ったとき（同じ PR に CodeRabbit のレビューを `AUTOPILOT_REVIEW_MAX_REQUESTS` 回依頼しても先端に付かない、autopilot が触らない人のコメントや閉じた PR で止まった、`gh` のログイン切れで巡回が進まない など）と、根拠がどこにも無い仕様の判断が要るとき。ship-generic が承認後に止まるのを「実装が根本的に不能（出す物が無い）」ときだけにしているのに当たる。
- **やり直せる操作は聞かずに行う**。PR へのコメント（CodeRabbit への依頼を含む）、main の取り込み、CI の再実行、指摘への対応の push がこれに当たる。迷ったら進めて、状態の一覧の「進めたもの」に「〜と解釈して進めた」と書く（ship-generic の「迷ったら狭めずに完走」と同じ）。やり直せない操作（マージ・リリース）は行わない。
- **トークンを表示しない**。ship-generic の注意事項と同じく、実値を echo / ログ / PR 本文 / Slack に出さない。

## 前提セットアップ

- `gh` CLI 認証済み・`jq`
- ship-generic スキル（この SKILL.md と同じ階層に置く）と、ship-generic の前提セットアップ
- Linear MCP（親を登録しているとき、親と sub issue の取得と、親を分けるときの起票に使う。無ければ親の巡回を skip し、PR の面倒見だけ行う）
- issue-split スキル（この SKILL.md と同じ階層に置く。親を分けるときに分け方の決まりを読む）
- Slack MCP（通知先への質問と報告に使う。無ければ送らず、状態の一覧にだけ載せる）
- 作業対象のリポジトリが `~/<リポジトリ名>` に clone されていること（ship-generic の `scripts/worktree.sh` は clone の中で実行する）。無いリポジトリの件は「手を付けられなかったもの」に回す

環境変数（いずれも任意）：

| 変数 | 既定 | 意味 |
| --- | --- | --- |
| `AUTOPILOT_MAX_NEW` | 未設定（制限しない） | 1 回の実行で ship-generic の無人モードで新しく着手する sub issue の上限（保留を解いた再実行を含む）。`0` のときは着手も親の分割もせず、判定と報告だけを行う |
| `AUTOPILOT_NEW_UNTIL_MIN` | `180` | 実行の開始からこの分数を過ぎたら、新しい着手と親の分割を始めず、残りを次の起動に回す（ステップ 3） |
| `AUTOPILOT_SLACK_CHANNEL` | 未設定 | 通知先にする Slack のチャンネル ID。未設定なら自分宛て DM。ID はスキルのファイルに書かず、`~/.zprofile` などで export する（`run.sh` はログインシェルの環境で動くので届く） |
| `AUTOPILOT_DRY_RUN` | 未設定 | `1` のとき、判定までを行って報告するだけにする（下の「dry-run」） |
| `AUTOPILOT_STALE_DAYS` | `3` | PR の最終更新からこの日数を超えたら `collect_prs.sh` が `stale` を true にする。そのうち draft の PR だけを、人が寝かせた PR として面倒見をしない（ステップ 2） |
| `AUTOPILOT_MAX_ACTIVE` | 未設定（制限しない） | 同時に進行中にしておく件数の上限。`0` も制限しない。進行中は、`collect_prs.sh` が返した PR のうち、寝かせてある draft の PR でなく「マージ可」でもないもの。これに達している間は新しく着手しない（ステップ 3） |
| `AUTOPILOT_REVIEW_INTERVAL_MIN` | `60` | 同じ PR に CodeRabbit のレビューを依頼する間隔（`references/review-requests.md`） |
| `AUTOPILOT_REVIEW_MAX_REQUESTS` | `3` | 同じ PR にこの回数依頼してもレビューが先端に付かなければ、それ以上は依頼せず報告の「してほしいこと」に載せる（`references/review-requests.md`） |
| `AUTOPILOT_SCHEDULE` | `every:15m` | `schedule.sh install` で登録する実行時刻。`every:Nm` は毎日（土日・夜間を含む）N 分ごと、`hourly:MM` は毎日毎時 MM 分、`9:00,13:00` の形は平日のその時刻だけ（下の「定期実行にする」） |
| `AUTOPILOT_LINEAR_CHECK_MIN` | `60` | 親の登録・保留・見た目の確認待ち・報告の番号つきの項目があるとき、PR に変化が無くてもこの分数ごとに claude を起動する（`scripts/gate.sh`）。Linear の変化と Slack の返信はシェルから読めないため |
| `AUTOPILOT_TIMEOUT_SEC` | `18000` | `run.sh` がこの秒数を超えた実行を止める |
| `AUTOPILOT_REQUEST_CHECK_MIN` | `15` | `gate.sh` が飛ばすと決めた回に、通知先のチャンネルに新しい依頼があるかを確かめる間隔（`scripts/probe.sh`）。定期実行の間隔より短くしても、確かめるのは起動のときだけ |
| `AUTOPILOT_PROBE_MODEL` | `haiku` | 依頼の有無を確かめる claude のモデル |
| `AUTOPILOT_SLACK_MCP` | `claude_ai_Slack` | Slack の MCP のサーバー名（ツール名の `mcp__<名前>__` の部分）。依頼の有無を確かめるときに、このサーバーのツールだけを読み込む |
| `AUTOPILOT_REPO_TEAMS` | 未設定 | チケットの無い依頼から親 issue を作るときの、リポジトリと Linear のチームの対応。`<リポジトリ名>=<チームのキー>` をカンマで区切る（例 `my-app=PROJ,my-api=API`）。無いリポジトリの依頼は、作らずに聞き返す |
| `AUTOPILOT_OWNER` | 未設定 | PR を集める範囲を、この owner（GitHub の組織かユーザー）のリポジトリに絞る（`collect_prs.sh`・`ticket_prs.sh`）。未設定なら owner で絞らず、自分が author の PR をすべて見る |
| `AUTOPILOT_PIN_REPO_PATTERN` | 未設定 | 正式版でない版（Go の pseudo-version、npm の git の commit 指定）で取り込んでいるかを見る依存先のリポジトリ（`owner/repo`）の正規表現（`grep -E`）。API 定義のリポジトリなどを指定する。未設定なら dev-pin を見ない |
| `AUTOPILOT_TOKEN_VARS` | 未設定 | 動作確認に使うトークンの環境変数名を空白区切りで並べる。事前確認で設定されているかだけを見る。未設定なら確かめない |
| `AUTOPILOT_UI_BEHAVIOR_SKILL` | 未設定 | 画面の挙動（通信中・エラー・空の状態など）の方針を書いたスキルの名前。親を分けるときに、Figma に無い挙動の決め方の根拠として読む（`references/parents.md`）。未設定なら、リポジトリの文書にある方針だけを読む |

環境変数の値（チャンネル ID・owner・チームのキーなど）はスキルのファイルに書かず、`~/.zprofile` などで export する。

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

- `gh` が false → GitHub を何も読めないので、報告（してほしいことに `env` の 1 件だけ）を出してステップ 6 でロックを外して終わる。
- それ以外が false でも巡回は続ける。足りない工程は ship-generic が TODO 残しに落とす。
- 状態の一覧の「認証・環境の不足」に載せるもの（Slack に出すかはステップ 5 の「認証の不足の出し分け」）：
  - ok が false の項目と、その `fix`
  - `previous_run.ok` が false のとき「前回の実行は失敗した」と、その `finished_at`・`exit_code`（`timed_out` なら時間超過）・`log`
  - Linear MCP・Slack MCP はシェルから確かめられない。それぞれ最初の呼び出しが失敗したら、ここに載せる

## ステップ 1: 対象を集める

この先の Linear・Slack の呼び出しは読み取りだけ。書き込み（Slack への送信・保留の記録）はステップ 4 以降で行う。

### 親と sub issue

```bash
bash "$AUTOPILOT/scripts/parents.sh" list
```

`{}`（登録なし）なら、Linear も保留（下の「保留」）も読まずに PR へ進む。新しく着手する相手がいない実行で Linear を呼ぶと、MCP の不調が報告に載るだけで得るものが無いため。保留の記録（`parked.json`）は消さずに残す。

1 件以上なら、`references/parents.md` の「親と sub issue を読む」に従って、親ごとに sub issue と、その PR（`scripts/ticket_prs.sh`）を集める。着手の対象は、登録した親の sub issue だけにする。sub issue でないチケットと、登録していない親の sub issue には着手しない。

### PR

```bash
bash "$AUTOPILOT/scripts/collect_prs.sh" > "$STATE/prs.json"   # $STATE はステップ 0 の lock.sh が作る
```

自分が author の open PR（`AUTOPILOT_OWNER` があればその owner のリポジトリだけ）のうち、本文に `<summary>実装方針（無人で承認）</summary>`（ship-generic の無人モードが PR 本文に入れる折りたたみ）がある PR だけを集め、1 件ごとに次の項目を JSON 配列で返す。各項目の意味はスクリプト冒頭のコメントを見る。目印の無い PR は、手で進めている PR やほかのセッションが作業中の PR なので、判定にも報告にも出さない。

- `is_draft` / `review_decision` / `coderabbit_on_head`（CodeRabbit の最新のレビューが PR の先端の commit に付いているか）/ `coderabbit_limit`（CodeRabbit が枠を使い切っていると返した最新のコメントの時刻と、次のレビューが使える時刻）/ `required_checks.state`（`pass` / `fail` / `pending` / `none`）/ `unresolved_threads`（`bot` / `human`）/ `pre_merge_checks`（結果ごとの件数）/ `base.merge_state` / `updated_at` / `stale` / `verify_todo` / `depends_on` / `dev_pin` / `head_ref` / `labels`
- `head_sha` / `visual`（画面を変える PR か。`changes_screen` と、その理由・画面のファイル・スクリーンショットのある節へのリンク）/ `visual_commands`（自分の PR のコメントのうち `/autopilot` で始まる、見た目の OK と直しの指示）。見分け方は `references/visual.md`
- 1 件ぶんの取得に失敗した PR は `error` だけを持つ。その PR は判定せず「手を付けられなかったもの」に回す
- exit 1（一覧そのものを取れない）→ PR の面倒見を skip し、状態の一覧の「手を付けられなかったもの」に書く

dry-run でなければ、続けて `bash "$AUTOPILOT/scripts/visual.sh" prune "$STATE/prs.json"` を実行し、閉じた・マージした PR の見た目の確認の記録を消す。消さないと、`gate.sh` が確認待ちを数え続け、60 分ごとに claude を起動し続けるため。

### 通知先のチャンネルに書かれた依頼

`AUTOPILOT_SLACK_CHANNEL` があれば、`references/requests.md` の「依頼を読む」に従って、新しい依頼と、聞き返した依頼のスレッドの返事を読む。親の登録が無くても読む。

### 報告への番号つきの返信

`actions.sh count` が 1 以上なら、ステップ 5 の「番号つきの返信を読む」に従って、最後に送った報告のスレッドを読む。

### 保留

親が 1 件以上登録されているときだけ読む。

```bash
bash "$AUTOPILOT/scripts/parked.sh" list
```

前回までに保留にしたチケットの一覧（チケット ID → 保留時刻・保留時の `updatedAt`・質問を送った通知先のチャンネル（`notify_channel`）と ts（`notify_ts`））。

## ステップ 2: 1 件ずつ状態を判定する

上の行から順に見て、最初に当てはまった行の一手を採る。

| 対象 | 状態 | 次の一手 |
| --- | --- | --- |
| 親・sub issue | 保留中で、保留後に動きが無い（下の「保留を解く条件」をどちらも満たさない） | 飛ばす |
| 親・sub issue | 保留中で、保留後に動きがある | 保留を解き、返信の内容を追加の指示として、sub issue なら ship-generic を無人モードで最初から実行し、親なら分け直す |
| 親・sub issue | 保留中でない | `references/parents.md` の「sub issue を判定する」に従う（分ける / 登録から外す / 着手する / 待たせる / PR あり / 次回に回す） |
| 依頼 | `new` か、返事が来た `asked` | `references/requests.md` の「依頼を読み取る」に従う。受け付けたチケットは、sub issue と同じ表で判定する |
| PR | 依頼で止めている（`requests.sh list` の `paused`） | 何もしない。状態の一覧の「人の対応待ち」に「止めている PR」として載せる |
| PR | `stale` が true（最終更新から `${AUTOPILOT_STALE_DAYS:-3}` 日を超えている）で、`is_draft` も true | 面倒見をしない。下の dev-pin の行だけ続けて見て、状態の一覧の「人の対応待ち」に「寝かせてある draft の PR」として載せる（Slack には出さない） |
| PR | `dev_pin` があり、どれかの `released_in` が null でない | 差し替えず、状態の一覧の「差し替え可能な dev-pin」に載せる。下の行も続けて見る |
| PR | `is_draft` が false、`review_decision` が `APPROVED` でない、`coderabbit_on_head` が false で、`review_requests.sh due` が exit 3（依頼を使い切った。`references/review-requests.md`） | 依頼しない。報告の「してほしいこと」に `review_stuck` として載せる。下の行も続けて見る（CI 失敗などはレビューと別に進める） |
| PR | 「マージ可の条件」：`review_decision` が `APPROVED`、`required_checks.state` が `pass` か `none`、`base.merge_state` が `DIRTY` でも `UNKNOWN` でもない、`unresolved_threads.bot` が 0、`pre_merge_checks` が null かすべて `Passed`、のすべて。かつ `visual.changes_screen` が false | 何もせず「マージ可」として報告に載せる。**マージもリリースもしない**。approve 済みでも条件を満たさない PR は、下の面倒見の行に回る |
| PR | 「マージ可の条件」をすべて満たし、`visual.changes_screen` が true | `references/visual.md` の「判定」に従う（見た目を直す / マージ可 / 確認を頼む / 見た目の確認待ち）。人の OK を受けるまで「マージ可」にしない |
| PR | `required_checks.state` が `fail`、`unresolved_threads.bot` が 1 以上、`pre_merge_checks` に `Passed` 以外の結果がある、`base.merge_state` が `DIRTY`（base とコンフリクト）、のいずれか | ship-generic の `review-reply.md` を単体で実行する |
| PR | `is_draft` が true で `verify_todo` が true | ship-generic の `verify.md` を単体で実行し、続けて `review-reply.md` を実行する |
| PR | 「レビューが始まっていない」：`is_draft` が false、`review_decision` が `APPROVED` でない、`coderabbit_on_head` が false、上の 2 行（CI 失敗などの行と draft の行）の条件のどれにも当たらない、のすべて | `references/review-requests.md` の「判定」に従う（依頼する / 枠が空くまで待つ / 使い切った）。依頼するときは ship-generic の `review-reply.md` を単体で実行する |
| PR | どれにも当たらない（CI の実行中・レビュー待ちなど） | 何もしない。状態の一覧にも載せない |

- 保留を解く条件：`parked.sh changed <ticket> <現在の updatedAt>` が exit 0（チケットが保留後に更新された）、または質問のスレッドに、指示として扱う返信が 1 件以上ある。スレッドは Slack MCP のスレッド読み取りツールで `notify_channel` と `notify_ts` を渡して読む。
  - 返されたメッセージのうち、ts が `notify_ts` と同じものは質問の親メッセージなので、返信に数えない（チャンネルでは親メッセージの先頭に自分へのメンションが入っているが、送り手やメンションで判定せず ts で除く）。
  - 自分宛て DM のときは、残った返信をすべて指示として扱う（返信できるのは自分だけ）。
  - 返信が `OK`（`ok`・`LGTM`・`はい` も同じ）だけなら、質問の親メッセージにある推奨の案（「<推奨の案> でよいですか」）を指示として扱う。質問の文面は推奨の案だけを聞く形なので（ステップ 4）。
  - チャンネルのときは、自分以外も返信できるので、送り手が自分（Slack MCP のプロフィール取得ツールで引いた自分のユーザー ID）の返信だけを指示として扱う。ほかの人の返信は指示にせず、状態の一覧の「保留中の質問」に「ほかの人の返信あり」と添える。
  - 通知先に送れずに保留した件（`notify_channel` が null）は、チケットの更新だけで判定する。
- 更新が止まっているだけの Open の PR は、ほかの PR と同じ表で進める。レビューが付かない・CI が落ちたままなど、途中で詰まって止まったものが多く、そこで人に聞くと approve までの道のりで人を待たせるため（設計原則）。進める操作はどれもやり直せる。人が寝かせたい PR は draft に戻す。draft で更新が止まっている PR だけを、人が寝かせたものとして触らない。Open にする操作は人の意図に反しうるため。
- `base.merge_state` が `UNKNOWN`（GitHub がまだマージできるかを計算していない）の PR は、「マージ可」にも面倒見の `DIRTY` にも数えず、次の巡回で判定する。
- base が進んだだけ（`base.behind_by` が 1 以上、`base.merge_state` が `BEHIND`）では面倒見の対象にしない。巡回のたびに base を取り込んで push すると、CI と CodeRabbit のレビュー回数を毎回使うため。base の取り込みは、ほかの理由で面倒を見るときに `review-reply.md` の手順の中で行われるぶんだけにする。
  - 例外：「マージ可の条件」を満たす PR が `BEHIND` のときは、マージ可と報告する前に、base の取り込みのために面倒を見る。GitHub が `BEHIND` を返すのは、base が最新でないとマージできない設定のリポジトリだけで、取り込まないとマージできないため。同じリポジトリで当てはまる PR が 2 本以上あれば、1 回の起動で取り込むのは古い 1 本だけにする。1 本マージするたびに残りがまた `BEHIND` になるので、まとめて取り込むと CI と CodeRabbit の枠を無駄に使う
- `unresolved_threads.human` だけが残る PR は、人のコメントに無人で返信しないため、面倒見の対象にしない（ship-generic の `review-reply.md` と同じ扱い）。autopilot に打てる手が無いので、状態の一覧の「人の対応待ち」と報告の「してほしいこと」（`human`）に載せる。
- `depends_on` に OPEN の PR がある stacked PR でも、判定は同じ表で行う。base の遅れの取り込みは ship-generic の `review-reply.md` に任せる。
- 画面を変える PR を、approve と CI だけで「マージ可」にしないのは、approve がコードを読んで出るもので、画面が意図どおりかを見ていないため。画面を変えるかは `visual` の値だけで決め、AI の判断で「見た目は変わらない」と上書きしない。
- 判定結果を「対象 → 状態 → 次の一手」の表 1 つにまとめてから、ステップ 3 に進む。sub issue の行には親の ID を添え、「着手する」「待たせる（<相手の ID> のマージ待ち）」「PR あり」「次回に回す」「分ける予定」のどれかを書く。

### CodeRabbit へのレビュー依頼

レビューが先端に付いていない PR には、判定表のどの行に当たったかによらず、autopilot が自分で依頼を投稿する。ボットの指摘への対応だけをしても、指摘のスレッドは CodeRabbit の次のレビューまで閉じず、Pre-merge checks の結果も次のレビューまで変わらないため。人には聞かない（設計原則の「やり直せる操作は聞かずに行う」）。間隔（PR 1 本につき `${AUTOPILOT_REVIEW_INTERVAL_MIN:-60}` 分に 1 回）、CodeRabbit が返した「次のレビューが使える時刻」までの待ち、使うコマンド（リポジトリのガイドに従う）、`AUTOPILOT_REVIEW_MAX_REQUESTS` 回で人に上げる決まりは `references/review-requests.md` に従う。ステップ 2 の判定の前に、その「記録を合わせる」を行う。

### dry-run

`AUTOPILOT_DRY_RUN` が `1` のとき（`echo "${AUTOPILOT_DRY_RUN:-}"` で確かめる）は、ここで止める。判定の表と事前確認の結果を報告し、ステップ 6 でロックを外して終わる。ship-generic のサブエージェントを起動しない・Slack に送らない・Linear に書き込まない・保留（`parked.json`）と親の登録（`parents.json`）と見た目の確認の記録（`visual.json`）とレビュー依頼の記録（`review_requests.json`）を書き換えない。画面を変える PR は、表に `visual.reasons` と区分（`references/visual.md` の「判定」）を添える。「分ける予定」の親だけは、`references/parents.md` の「dry-run のとき」に従って、分ける案を作るサブエージェントを読み取りだけで起動し、作る予定の sub issue の題と受け入れ条件を表に添える。判定を信用できるかを確かめるためと、定期実行の動作確認のために使う。

## ステップ 3: 実行する

1 件ごとに別のサブエージェント（Agent ツール）に渡す。本体はサブエージェントの返した結果だけを受け取る。

並べ方：

- **PR の面倒見を先に、並列 3 件まで**で回す。3 件を超えるぶんは、先に渡した件が終わってから渡す。見た目の直し（`references/visual.md` の「直す」）も PR の面倒見に含める。
- **親を分けるのはそのあと、直列で**。手順と指示は `references/parents.md` の「親を分ける」。分けた親の sub issue には、この実行では着手しない。
- **新規着手はそのあと、直列で**。ステップ 2 で「着手する」とした、依頼で受け付けたチケット（依頼の古い順）と sub issue（Linear の順）を、この順に渡す。保留を解いて再実行するものも新規着手に含める。既定では件数を制限しない。`AUTOPILOT_MAX_NEW` を入れたときはその件数まで（`0` なら着手しない）。
- **実行の開始（ステップ 0 でロックを取った時刻。`lock.sh` が `$STATE/run.lock/started_at` に書く）から `${AUTOPILOT_NEW_UNTIL_MIN:-180}` 分を過ぎたら、次の新規着手と親の分割を始めない**。1 件ぶんの ship-generic は数十分から 2 時間ほどかかるので、件数を制限しない代わりに、実行全体が `run.sh` の時間超過（`AUTOPILOT_TIMEOUT_SEC`、既定 5 時間）とロックの期限（6 時間）に収まるようにするため。始めた 1 件は最後まで続ける。
- **`AUTOPILOT_MAX_ACTIVE` を入れたときだけ、進行中の件数がそれに達していたら新しく着手しない**（未設定か `0` なら制限しない）。進行中は、ステップ 1 の `collect_prs.sh` の PR のうち、寝かせてある draft の PR（`stale` かつ `is_draft`）でなく、ステップ 2 で「マージ可」にならなかったもの。寝かせてある PR を数えないのは、autopilot が面倒を見ないので、数えると人が寝かせた PR が着手を止め続けるため。
- 上の歯止めで始めなかったぶんは次の起動に回し、状態の一覧に「次回に回した（件数の上限 / 時間 / 進行中が上限）」と書く。
- 件数を制限しないと、依存の無い sub issue がすべて着手され、PR が同時に多数開く。CodeRabbit のレビューは 1 時間に 1 回なので approve は順番待ちになり、同じファイルを触る PR どうしは、先にマージされた側に合わせて残りがコンフリクトの解消を要する。新規着手は動作確認でローカルサーバのポートを使い、CodeRabbit CLI のレビュー回数の枠（人単位）も使うので、並べると食い合う。PR の面倒見と同時に走らせないのも同じ理由。

### sub issue（新規着手・保留を解いた再実行）のサブエージェントへの指示

次の内容を必ず含める：

```
チケット <TICKET>（<タイトル>）を ship-generic の無人モードで実行する。

- $SHIP/SKILL.md を読み、`/ship-generic <TICKET> --unattended` として手順に従う
- 作業するリポジトリはチケットの内容から決め、~/<リポジトリ名> の clone の中で scripts/worktree.sh を実行する。
  リポジトリを 1 つに決められなければ実装に入らず、無人モードの停止と同じ形式で「どのリポジトリか」を質問として返す
- （保留を解いた再実行のときだけ）追加の指示: <質問のスレッドの、指示として扱う返信、またはチケットの更新内容>
- 画面を作る・変えるチケットでは、実装の前に、リポジトリの見た目の決まり（$AUTOPILOT/references/visual.md の「決まりの置き場」の文書）を読み、
  それに従う。チケットの本文に「Figma に無い挙動」の節があれば、その決め方のとおりに作る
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
- （「レビューが始まっていない」の行のときだけ）PR はすでに Open。review-reply.md の「PR を Open してレビューを完走する」を 1 から行う（2 の gh pr ready は不要）
- CodeRabbit へのレビューの依頼は、$AUTOPILOT/references/review-requests.md の「サブエージェントが依頼するとき」に従う（<coderabbit_limit.until か「なし」> を渡す）。
  人に聞かずに投稿する。このサブエージェントの中では 1 回まで
- 終わったら `bash $SHIP/scripts/cleanup.sh <worktree>` で片付ける
- 最後に、ship-generic の「完了報告」の項目のうち該当するもの（CI の結果・動作確認の結果・レビューボット対応の結果・worktree 後片付けの結果）をそのまま返す
- マージ・リリース・人のコメントへの返信・他人の PR への操作はしない
```

サブエージェントが失敗した、または結果を返さなかった件は、理由を添えて「手を付けられなかったもの」に載せる。再試行は次の実行に任せ、この実行の中では繰り返さない。

## ステップ 4: 人に聞くことを保留にする

ship-generic の無人モードが「外れた条件・質問・選択肢」を返した sub issue は、実装に入っていない。親を分けるサブエージェントが同じ形式で質問を返した親も、sub issue を作っていない。どちらも次を行う（親は親の ID をチケットとして扱う）。ほかの sub issue と親は止めずに先へ進める：

1. **質問を通知先に送る**。1 チケット 1 メッセージ。自分のユーザー ID は Slack MCP のプロフィール取得ツール（ユーザー ID を省くと自分が返る）で引く。送信ツールの宛先は、`AUTOPILOT_SLACK_CHANNEL` があればそのチャンネル ID、無ければ自分のユーザー ID（自分宛て DM になる）。チャンネルに送るときは、メッセージの先頭に自分へのメンション `<@自分のユーザー ID>` を付ける。チャンネルへの投稿だけでは通知が鳴らないため。自分宛て DM には付けない（DM は元から通知される）。ユーザー ID はスキルのファイルに書かず、毎回プロフィール取得ツールで引く。文面は次の形：

   ```
   <@自分のユーザー ID>   ← チャンネルのときだけ
   [<チケットのタイトル>](<チケットの URL>)
       <推奨の案> でよいですか → `OK` か、答えを返信
   ```

   ship-generic が返した止まった理由と選択肢は書かない。推奨の案を 1 つ選び、それでよいかを聞く。推奨を決められない問いは「<何を決めるか>を教えてください → 返信」にする。理由と選択肢は状態の一覧（ステップ 5）とログに残す。リンクとタイトルの書き方はステップ 5 の「PR とチケットの書き方」に従う。

2. **保留を記録する**。送信結果のチャンネル ID と ts を渡す：

   ```bash
   bash "$AUTOPILOT/scripts/parked.sh" add <TICKET> <チケットの updatedAt> <送信結果のチャンネル ID> <送信結果の ts>
   ```

   Slack MCP が無い・送信に失敗したときは送らず、チャンネルと ts に `""` を渡して記録し、質問は報告の「してほしいこと」にだけ載せる（番号つきの返信で答えを受けられる）。

3. 保留を解いた sub issue は ship-generic に渡す前に、親は分けるサブエージェントに渡す前に、`parked.sh remove <TICKET>` で保留を外す。再実行でもう一度止まったら、1〜2 をやり直す（新しいメッセージになる）。

親を分けるサブエージェントが「未決の挙動」（Figma にも方針にも親の本文にも無い画面の挙動）を返した sub issue も、同じ 1〜2 で質問して保留にする（`references/parents.md` の「親を分ける」）。

依頼で受け付けたチケットが保留になったときも、質問は同じく通知先に新しいメッセージで送る。依頼のスレッドには、`references/requests.md` の「スレッドに返す」に従って、止めていることだけを返す。

### 見た目の確認を頼む

ステップ 2 で「確認を頼む」にした PR と、ステップ 3 で見た目を直して push した PR は、`references/visual.md` の「確認を頼む」に従って、1 PR 1 通で通知先に送り、`visual.sh notify` で記録する。質問と同じく、答え（OK か直しの指示）をスレッドへの返信で受け取るので、報告とは別のメッセージにする。送れた確認の依頼は、報告の「してほしいこと」には載せない（ステップ 5 の「1 件 1 通」）。

## ステップ 5: 報告をまとめる

報告は 2 つに分ける。人が読む Slack の報告は、10 秒で「自分が何をすればよいか」が分かるものだけにし、全体の状況は端末とログに出す。経緯・根拠・commit の SHA・ファイルのパス・時刻・ボットの原文を Slack に送ると、人がすべきことが埋もれて読まれなくなるため。

### 状態の一覧（端末の出力とログ）

`claude -p` の標準出力（`run.sh` が `$STATE/logs/` に残す）と、手で `/autopilot-generic` を実行したときの出力には、次の見出しで対象ごとの状態の一覧を出す。当てはまる件が無い見出しは書かない。Slack には送らない。

1. **認証・環境の不足**: ステップ 0 の事前確認と MCP の失敗で見つかったもの。項目ごとに `fix` を添える
2. **保留中の質問**: チケット・質問・止まった理由・選択肢
3. **見た目の確認待ち**: PR、確認する commit、スクリーンショットのある節へのリンク（`visual.evidence_links`）、理由（`visual.reasons`）、直したあとなら決まりに足した行
4. **マージ可**: approve 済みで必須チェックも通り、コンフリクトの無い PR。画面を変える PR は、そのうえで先端の commit に人の OK を受けたものだけ。親の sub issue がすべてそろったものは `references/parents.md` の「親の完了をまとめる」の形にする
5. **進めたもの**: sub issue → PR と到達した段階、PR の面倒見でやったこと（CodeRabbit への依頼と使ったコマンド、見た目を直したときは決まりに足した行も）、分けた親と作った sub issue、登録から外した親、迷ったが進めたもの（「〜と解釈して進めた」）
6. **人の対応待ち**: 人のコメントが未解決の PR、寝かせてある draft の PR（最終更新日を添える）、PR を閉じた sub issue、親に PR があるので分けなかった親、依頼を使い切ってもレビューが付かない PR など
7. **待たせている sub issue**: sub issue と「<相手> のマージ待ち」
8. **差し替え可能な dev-pin**: PR、取り込んでいる版（`dev_pin[].ref`）と、取り込み元を含むリリース（`released_in`）
9. **手を付けられなかったもの**: 対象と理由（状態を取得できなかった・clone が無い・サブエージェントが失敗した・上限で次回に回した・CodeRabbit の枠が空くのを待つ（時刻）など）

### Slack の報告

本文に書くのは 2 種類だけ：**してほしいこと**（人の判断か操作が要るもの。下の表）と、**マージできます**（前回の報告から新しくマージできるようになった PR）。進めたこと・待っていること・前からマージできる PR は書かない。全体で 6〜8 行ほどが普通の形：

```
<@自分のユーザー ID> autopilot：対応 1 件 ／ 新しくマージ可 1 本

**してほしいこと**
1. [一覧の検索に部分一致を足す](https://github.com/my-org/my-api/pull/9999)（my-api）
    依頼を重ねてもレビューが付きません → 確かめて `1 OK`

**マージできます**
• [設定画面に通知の切り替えを足す](https://github.com/my-org/my-app/pull/9998)（my-app）
```

- 1 行目は要約。チャンネルのときはその前に自分へのメンション（DM では付けない）。してほしいことが 0 件なら「対応なし」と書き、新しくマージできる PR が 0 本なら後半を省く
- してほしいことは、今あるものすべてに番号を振り、1 件 2 行で書く。1 行目は対象のリンク、2 行目（字下げ）は聞きたいことを 15 字ほどと「→ 返し方」。理由と選択肢の説明は書かない。決めてほしいことは推奨を 1 つ決め、「〜してよいですか」と聞く
- マージできますは 1 件 1 行。親の sub issue がすべてそろったものは、親のチケットで 1 行にする
- 内部の用語（stale、dev-pin、gate、ボットの原文）を書かず、起きていることを普通の言葉で書く
- 見出しの太字とリンクは Markdown で書く（`**見出し**`、`[表示する文字](URL)`）。Slack MCP の送信ツールは Markdown を受け取って Slack の表示に直す（ツールの説明にそうある）。Slack の `<URL|文字>` の書式は説明に無いので使わない

**PR とチケットの書き方**：必ずリンクにし、番号（`#123` など）は表示しない。番号では、どの作業かを人が思い出せないため。

- PR：`[<題>](<PR の URL>)（<リポジトリ名>）`。題は `collect_prs.sh` の `short_title`（PR のタイトルから先頭の `[<repo>] <type>:` を除いたもの。全角 45 字を超えると切って `…` を付けてある。切れた位置で意味が通らなければ、手前の区切りで切り直す）
- チケット：`[<チケットのタイトル>](<チケットの URL>)`。チケット ID は出さない（人は番号で覚えていないため）。長さの扱いは PR と同じ
- URL が分からない項目は本文に出さず、状態の一覧にだけ書く

**してほしいことに載せるもの**（`種類` は番号の記録に使う）。載せるのは、設計原則で人に上げると決めたもの（着手の前と最後の判断、打てる手を使い切ったもの、根拠の無い仕様の判断、人しか直せないもので作業が止まったもの）だけ：

| 状態の一覧の項目 | 種類 | 2 行目 | `n OK` で行うこと |
| --- | --- | --- | --- |
| 保留中の質問のうち、質問を通知先に送れなかったもの（`parked.sh` の `notify_ts` が null） | `question` | <推奨の案> でよいですか → `n OK` | 推奨の案を追加の指示として保留を解く |
| 見た目の確認待ちのうち、確認の依頼を通知先に送れなかったもの（`visual.sh` の `notify_ts` が null） | `visual` | 画面を確認してください → `n OK` | `references/visual.md` の OK と同じ |
| CodeRabbit に依頼を `AUTOPILOT_REVIEW_MAX_REQUESTS` 回出しても、レビューが先端に付かない（`references/review-requests.md`） | `review_stuck` | 依頼を重ねてもレビューが付きません → 確かめて `n OK` | `review_requests.sh clear <URL>` で数え直し、次の実行から依頼を再開する |
| 認証・環境の不足で、この実行の作業が止まった（下の「認証の不足の出し分け」） | `auth_blocked` | 動作確認が残っています。`<fix>` のあと → `n OK` | その PR の `verify.md` を単体で実行する |
| 親に PR があるので分けなかった | `parent_has_pr` | 分けずに登録から外してよいですか → `n OK` | `parents.sh remove <親の ID>` |
| 人のコメントが未解決の PR | `human` | コメントへの返事が要ります → PR で対応 | なし |
| PR を閉じた sub issue | `closed` | PR が閉じています → Linear で対応 | なし |
| 差し替え可能な dev-pin | `dev_pin` | 依存先の正式版が出ました → 差し替えてください | なし |
| `gh` のログイン切れ・clone が無いなど、巡回が進めないもの | `env` | <fix> を実行してください | なし |

CodeRabbit の枠が空くのを待っているレビュー、まだ回数の残っているレビューの依頼、main の取り込み、CI の失敗や再実行、レビューの指摘への対応、次の実行でやり直す失敗、更新が止まっている Open の PR、待たせている sub issue は載せない（autopilot が自分で続けるため。設計原則）。

**1 件 1 通**：答えをスレッドへの返信で受け取る質問（ステップ 4）と見た目の確認の依頼（ステップ 4 の「見た目の確認を頼む」）は、個別のメッセージを送れたら報告には載せない。同じことを 2 通で頼むと、どちらに答えればよいかが分からなくなるため。個別のメッセージを送れなかったときだけ、報告に載せて番号つきの返信で答えを受ける。

前の版の報告に載っていた `rereview`・`stale` の番号への返信は、何もしない（どちらも、いまは autopilot が聞かずに進める）。

**認証の不足の出し分け**：`preflight.sh` で false になった項目は、それで実際に作業が止まったとき（この実行のサブエージェントが、その項目を理由に動作確認を TODO に残した・スキップした）だけ `auth_blocked` として載せる。止まった作業が無ければ Slack に出さず、状態の一覧にだけ書く。今の対象が使わない認証（API の動作確認が無いリポジトリだけのときの API のトークンなど）の切れを毎回知らせないため。`gh` が false のときは巡回そのものが進まないので `env` として載せる。`preflight.sh` の判定は変えない。

**送るか**：

1. `$STATE/report.json` に `{"todo": ["<種類> <対象の URL かチケット ID>", ...], "mergeable": ["<PR の URL か parent:<親の ID>>", ...]}` を書く（キーは時刻や件数を含めず、同じ対象なら毎回同じ文字列にする）
2. `bash "$AUTOPILOT/scripts/report_state.sh" check "$STATE/report.json"` が exit 0 なら送る、exit 1 なら送らない。送るのは、どちらかに前回の報告に無かったキーがあるときだけ。出力の `new.mergeable` が「マージできます」に書く PR
3. 送ったら `bash "$AUTOPILOT/scripts/actions.sh" save <items.json> <送信結果のチャンネル ID> <送信結果の ts>` で番号と対象を記録する。`items.json` は `[{"n": 1, "kind": "review_stuck", "target": "<URL かチケット ID>", "head": "<visual のときの head_sha か null>", "proposal": "<OK で行うこと>"}]`。送らなかった回は記録を変えない（人が見ている番号は最後に送った報告のものなので）
4. 送った（または exit 1 で送らないと決めた）あと、`report_state.sh save "$STATE/report.json"` で記録する。送信に失敗したときは記録しない（次の実行で送り直すため）

dry-run では `check` の結果と、送るはずだった本文を状態の一覧に添えるだけにし、送らず、`actions.sh save` も `report_state.sh save` もしない。

### 番号つきの返信を読む

ステップ 1 で、`actions.sh list` の報告（`channel` と `report_ts`）のスレッドを Slack MCP で読む。自分の返信だけを数える判定は「保留を解く条件」と同じ。返信ごとに `actions.sh match <返信の ts> <本文>` を実行すると、`n OK` などを番号の対象に対応づけた JSON が返る。ステップ 2 で、その対象の判定に答えとして当てはめる。読み終えたら `actions.sh seen <読んだ返信の ts の最大>` を実行する（dry-run では実行しない）。

- `question` と `visual` の答えは、それぞれの質問・確認の依頼のスレッドへの返信と同じものとして扱う。同じ実行で両方にあれば 1 つにまとめ、二重に処理しない
- OK でない文の答え：`question` は追加の指示、`visual` は直しの指示にする。ほかの種類は OK だけを受け付け、文は状態の一覧に「読んだが自動では行えない」と載せる
- 対象が今はもう当てはまらない（PR が閉じた・別の commit になった）ときは何もしない

### 依頼のスレッドに返す

依頼を読み取った直後の受け付けの返信と、この実行で起きた結果（PR を作った・保留にした・マージ可になったなど）の返信は、`references/requests.md` の「スレッドに返す」に従って、依頼の投稿のスレッドに返す。報告とは別に送り、報告には依頼の結果を重ねて書かない。

### 通知は Slack の通知先 1 か所だけ

autopilot からの通知は Slack の通知先（`AUTOPILOT_SLACK_CHANNEL`、無ければ自分宛て DM）1 か所だけにする。ntfy・メール・Linear のコメントには出さない。通知の出口が複数あると、どこを見れば全部が分かるのかが分からなくなるため。

- 報告は 1 回の実行につき 1 通まで。してほしいことも、新しくマージできる PR も増えていなければ送らない。報告のスレッドに詳細の返信は付けない（依頼のスレッドへの返信は上の「依頼のスレッドに返す」）
- 質問は 1 チケット 1 通、見た目の確認の依頼は確認する commit ごとに 1 PR 1 通。答えをそのスレッドへの返信で受け取るので、報告とは別のメッセージにする
- 唯一の例外は、`run.sh` が claude の起動自体に失敗したとき（ログアウト・時間超過・非ゼロ終了）。Slack に送る手段が無いので、`run.sh` が macOS の通知を 1 つ出し、`$STATE/last_run.json` に結果を書く。次の実行は事前確認でそれを読み、状態の一覧の「認証・環境の不足」に「前回の実行は失敗した」と載せる

## ステップ 6: 状態を記録してロックを外す

dry-run でなく、ステップ 1 の `collect_prs.sh` まで終えた実行では、ロックを外す前に、次の定期実行が claude を起動するかの判断に使う状態を記録する：

```bash
bash "$AUTOPILOT/scripts/gate.sh" record <idle> [<wake_at>]
```

- `idle` は、ステップ 2 の判定で、サブエージェントに渡す件・新しく保留にする件・保留を解く件・親を分ける件・登録から外す親・見た目の確認を頼む件・見た目の OK を記録する件・報告への番号つきの返信に答える件・読み取った依頼・依頼のスレッドに返す結果が 1 件も無かったら `true`、1 件でもあれば `false`。報告に載せるだけの行（マージ可・見た目の確認待ち・人の対応待ち・待たせる・dev-pin）は一手に数えない
- `wake_at` は、PR の状態が変わらなくても一手が出る時刻。いまは CodeRabbit への依頼の間隔が明ける時刻（`review_requests.sh due` が出した時刻）のうち最も早いもの。無ければ省く
- 次の定期実行の `run.sh` は `gate.sh check` で、この記録と、そのときの `collect_prs.sh` の結果を比べる。PR の状態が変わっておらず、`idle` が true で、`wake_at` を過ぎておらず、親の登録・保留・見た目の確認待ち・最後の報告の番号つきの項目が無い（あれば前回から `AUTOPILOT_LINEAR_CHECK_MIN` 分たっていない）ときだけ、claude を起動せずに終える。記録が無いときと迷うときは起動する

```bash
bash "$AUTOPILOT/scripts/lock.sh" release
```

途中のステップで失敗して終わる場合も、必ず実行する。外し忘れたロックは 6 時間たつと次の実行が取り直すが、それまでの実行はすべて何もせず終わる。

---

## やらないこと

- PR のマージ、リリース（approve 済みでも「マージ可」と報告するだけ。Slack で頼まれても行わず、その旨を依頼のスレッドに返す）
- 自分以外の人の投稿と、自分宛て DM の投稿を依頼として扱うこと（`references/requests.md` の「DM では読まない」）
- 画面を変える PR を、先端の commit に人の OK を受けずに「マージ可」と報告すること
- 自分以外のコメント・返信と、自分のコメントでも `/autopilot` で始まらないものを、見た目の OK や直しの指示として扱うこと
- 登録した親の sub issue でも、依頼で受け付けたチケットでもないチケットへの着手（登録していない親の sub issue・担当者が自分でない sub issue など）
- 前の PR のブランチに積む PR（stacked PR）を作ること。ship-generic の worktree はリモートの既定ブランチ（`SHIP_BASE` を指定したときはそのブランチ）から作るので、止める相手のある sub issue は相手が閉じるまで待たせる
- sub issue がすでにある親を分け直すこと（人が分けたものを尊重する）
- 本文に無人モードの目印（`<summary>実装方針（無人で承認）</summary>`）が無い PR への操作と報告。手で進めている PR に commit を積まないため
- 他人の PR への操作（自分が author の PR だけを扱う）
- Linear のチケットへのコメントの書き込み。Linear に書き込むのは、親を分けるときの sub issue の起票、チケットの無い依頼からの親の起票、ship-generic の既存の挙動（ステータスと担当者の更新）だけ
- dev-pin の正式版への差し替え（報告するだけ）

## 引数の形式

```
/autopilot-generic                   → 1 回巡回して報告する
/autopilot-generic add <親の ID>      → 親 issue を登録して終わる（巡回しない）
/autopilot-generic remove <親の ID>   → 親 issue を登録から外して終わる
/autopilot-generic list               → 登録した親 issue の一覧を出して終わる
```

## 定期実行にする

定期実行が進めるのは、`/ship-generic <チケット ID> --unattended` で作った PR と、`/autopilot-generic add` か通知先のチャンネルへの依頼で登録した親の sub issue と、依頼で受け付けたチケットだけ。どれも無ければ、新しいチケットには着手しない。

1. まず `AUTOPILOT_DRY_RUN=1` で 1 回実行し、判定の表が正しいかを確かめる
2. 手動で `/autopilot-generic` を数回通す
3. `bash "$AUTOPILOT/scripts/schedule.sh" install` で launchd に登録する（ラベルは `dev.autopilot-generic.run`。プロジェクト固有の版の autopilot と別のラベルにしている）。既定は毎日（土日・夜間を含む）15 分ごと（`AUTOPILOT_SCHEDULE="every:15m"`）。間隔は `every:30m` のように 60 を割り切る分で変えられ、`hourly:05` で毎時 1 回にもできる。平日の決まった時刻だけにしたいときは `AUTOPILOT_SCHEDULE="9:00,13:00"` の形で書く。変えたら install し直す。`schedule.sh plist` で登録内容を、`schedule.sh status` で登録の有無と、claude を起動した最後の回（`last_run.json`）と飛ばした最後の回（`last_skip.json`）を見られる
4. 止めるときは `bash "$AUTOPILOT/scripts/schedule.sh" uninstall`

- launchd は `scripts/run.sh` を呼ぶ。`run.sh` はログインシェルの環境（PATH・`~/.zprofile` のトークン）で `cd "$HOME"` して `claude -p "/autopilot-generic"` を実行し、ログを `$STATE/logs/` に残す（直近 30 本）。`AUTOPILOT_TIMEOUT_SEC`（既定 5 時間）を超えたら止めてロックを外す
- 起動しても、やることが無い回は `run.sh` が claude を起動せずに終える（`scripts/gate.sh`。ステップ 6）。15 分ごとに毎回 claude を起動すると、トークンと時間を使うため。飛ばした回は `$STATE/last_skip.json` と `$STATE/logs/skips.log` に理由を 1 行で残す
- 飛ばすと決めた回でも、通知先がチャンネルなら `scripts/probe.sh` が `AUTOPILOT_PROBE_MODEL`（既定 haiku）の claude で通知先の新しい投稿だけを読み、依頼があるときだけ巡回の本体を起動する。読み込む MCP のツールを Slack だけに絞り、ほかの MCP のツールの定義で 1 回の費用がふくらまないようにしている
- 前の実行が終わらないうちに次の時刻が来たときは、後の実行がステップ 0 のロックを取れず、何もせず終わる（手動の `/autopilot-generic` と重なったときも同じ）
- Mac がスリープしている時刻の実行は行われない（launchd は起きたときに 1 回だけ追いかけて実行することがある）。夜間・土日も動かすには、Mac を電源につなぎ、スリープしない設定にしておく必要がある。autopilot は電源の設定を変えない
