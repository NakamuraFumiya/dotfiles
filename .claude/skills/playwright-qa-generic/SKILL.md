---
name: playwright-qa-generic
description: Use when verifying a frontend change in the browser with Playwright MCP. Playwright MCP で UI をブラウザで動作確認・Figma との比較・動画録画・受け入れ条件テストをする。「動作確認して」「テストして」「動画撮って」「Figma と比較して」「受け入れ条件テストして」で呼び出す。ship-generic の動作確認のフロント経路からも使う。特定のプロジェクトに依存しない汎用版なので、プロジェクト固有の版の playwright-qa スキルが入っている環境では、そちらを使う。
---
# Playwright QA Skill（playwright-qa-generic）

Playwright MCP を使ってUIのブラウザ動作確認・スクリーンショット比較・動画録画・受け入れ条件テストを行う。

**重要: Playwright は専用のブラウザインスタンスを使うこと。普段使いのブラウザのプロファイルを使うと、Google アカウントなどがログアウトされて、普段使っている Web サービスに再ログインが必要になる。**

---

## 1. dev server URL の特定

ポートの候補を挙げ、**どの候補でも、接続する前に「そのポートで待ち受けているプロセスが、確かめたい worktree で動いているか」を照合する**。別の worktree の dev server が同じポートで動いていると、接続は成功するので、気づかずに別のブランチを確認することになる。

**候補の挙げ方**（上から順に）:

```bash
# 1. Next.js / Vite 等のプロセスのポートを検出
lsof -i -P | grep LISTEN | grep node

# 2. .env.local / .env の PORT= を確認
grep -E '^PORT=' .env.local .env 2>/dev/null

# 3. package.json の dev スクリプトに --port があるか確認
cat package.json | grep '"dev"'

# 4. どれにも無ければ、既定の 3000 を候補にする
```

**照合**（候補ごとに必ず行う。設定値や既定の 3000 を候補にしたときも省かない）:

```bash
# 同じポートに IPv4 と IPv6 で別々のプロセスが待ち受けていることがあるので、PID ごとに cwd を出す
for PID in $(lsof -nP -iTCP:<PORT> -sTCP:LISTEN -t | sort -u); do
  CWD=$(lsof -a -p "$PID" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p')
  echo "$PID ${CWD:-<cwd を取得できない>}"
done
```

- **すべての行**のパスが確かめたい worktree（その配下を含む）なら、`http://localhost:<PORT>` を使う。別の場所の行、または `<cwd を取得できない>` の行が 1 つでもあるなら、`localhost` が対象の worktree に繋がるとは言えないので、そのポートを使わない
- 待ち受けているプロセスが無い、またはパスが別の場所なら、そのポートを使わない。確かめたい worktree で dev server を別のポートで起動し、起動したポートで同じ照合をしてから使う
- 起動できない、または照合できない（コンテナの中で動いていて cwd が取れない、など）ときは、接続しない。単体で頼まれたときはユーザーに確認する。ship-generic の動作確認から呼ばれたときは、確認のために止めず、「動作確認できなかった（dev server が対象の worktree のものか照合できない）」を PR の TODO と完了報告に残して先へ進む（ship-generic は実装方針の承認のあとで人を待たせない）

---

## 2. ログイン手順

開発環境の認証フロー:

1. `browser_navigate` でログインページへ移動
2. `browser_snapshot` で現在の状態を確認
3. メールアドレス欄に入力: `browser_type`
4. パスワード欄に入力
5. ログインボタンをクリック: `browser_click`
6. `browser_snapshot` でログイン後の状態を確認
7. 認証情報が不明な場合はユーザーに確認する

---

## 3. 動作確認フロー

基本的な動作確認の手順:

```
1. browser_navigate        -> 対象ページへ移動
   browser_wait_for        -> 対象の文言が出るのを待つ（直後は描画が済んでいないことがある）
2. browser_snapshot        -> アクセシビリティツリーで構造確認
3. browser_take_screenshot -> 画面キャプチャ
4. browser_click / browser_type -> 操作実行
5. browser_snapshot / browser_take_screenshot -> 結果確認
6. browser_wait_for        -> 非同期処理の完了待ち（必要に応じて）
```

複数ステップの操作は都度スナップショットを撮って状態変化を記録する。

---

## 4. 受け入れ条件テスト

チケット番号（例: PROJ-123）が与えられた場合:

1. **チケットを取得**
   - Linear MCP（`get_issue`）、無ければ Jira MCP（`jira_get_issue`）でチケット詳細を取得
   - 受け入れ条件・完了条件のセクションを抽出

2. **条件を一覧化**
   - 各条件に番号を振り、テスト計画を立てる

3. **Playwright で各条件を検証**
   - 条件ごとにブラウザ操作・スナップショット・スクリーンショットで確認
   - PASS / FAIL を判定

4. **結果をテーブルでレポート**

```markdown
| # | 受け入れ条件 | 結果 | 備考 |
|---|------------|------|------|
| 1 | ○○ができる | PASS | スクリーンショット確認済み |
| 2 | △△が表示される | FAIL | エラーメッセージが表示 |
```

---

## 5. Figma デザイン比較

Figma URL またはノード ID が与えられた場合。チケットに Figma のリンクがあるときは、頼まれなくてもこの比較をする。

1. **Figma MCP でデザインを取得**
   - `mcp__figma__get_screenshot` でデザインのキャプチャ
   - `mcp__figma__get_design_context` で色・余白・フォントサイズの値
   - `mcp__figma__get_metadata` でフレームの幅（SP の viewport に使う）

2. **Playwright で実装画面を撮影**
   - チケットに載っている画面・状態ごとに、PC と SP の両方を撮る
   - SP は `browser_resize` で Figma のフレーム幅に合わせてから撮る（375px など）
   - 同じ状態（0 件・エラー・ローディングなど）を再現してから `browser_take_screenshot`

3. **差異を列挙し、直してから撮り直す**
   - 色・余白・フォントサイズ・レイアウト・文言の差異を 1 つずつ具体的に書く
   - 実装側を Figma に合わせて直し、再撮影して差異が消えたことを確かめる
   - PR があるときは、直した内容を commit・push してから、直したあとの画像を PR に貼る（push 前に貼ると、PR のコードに無い見た目が証拠として載る）
   - 直さずに残してよいのは、デザインの側に疑問がある差異（仮置きの注記がある、仕様と食い違う）と、下の「直す範囲」の外にある差異。どちらも PR 本文の確認事項に書く
   - **直す範囲**: チケットが扱う画面のうち、Figma にフレームがあるものだけを直す。フレームは、その画面幅での見た目として扱う。次の 3 つは、差異を見つけても直さない（すでに使われている画面を、誰も頼んでいない形に変えてしまうため）
     - フレームに無い画面幅での動き（伸び縮み・折り返し・スクロール）。フレームの位置や幅を固定値として写し、横スクロールなどの新しい動きを足さない
     - フレームが無い既存の画面を、隣の画面とそろえるための変更
     - 複数の画面が使う共通の部品の見た目（対象の画面だけに効く指定にできないとき）
   - **フレームが無い画面・画面幅**（対象の画面にフレームが無い、PC のフレームしか無い、など）は、Figma との比較を省き、変更前（base ブランチ）と同じ幅で撮り比べる。PC は 1280px と 1000px、SP は 375px でも撮る（フレームの幅だけで撮ると、狭い画面での横スクロールやはみ出しに気づけない）。変更前との差が、チケットで頼まれた変化でも、実装の前に方針として示した既存の画面の変化（ship-generic ならステップ 3 の一覧）でもなければ、実装を戻して変更前と同じにする。撮り方（story かブラウザか）は、変更前と変更後でそろえる。新しく作る画面は、変更前に比較先が無いので、同じ幅で撮って崩れが無いことだけを確かめ、PR 本文に「比較先なし（新規画面）」と、確かめた幅と状態を書く

4. **判定を残す**
   - 画面・状態ごとに「デザインどおり」または「直した点」を表にする。PR に書くときは「デザイン」の節に置く

## 6. 動画録画

操作に対する反応（遷移・開閉・保存後の反応）を証拠として残すときに撮る。スクリーンショットで足りるかどうかの基準は、ship-generic の `verify.md` の「スクリーンショットで残すか、動画で残すか」。

1. **先に、録画なしで操作を通す**

   Playwright MCP で同じ操作を一度通し、押す要素の指定（role と名前）と、待つ条件（何が表示されたら次へ進むか）を決める。手探りのまま録画すると、探す時間や押し直しがそのまま映る。

2. **録画スクリプトを、対象リポジトリの直下に置いて実行する**

   リポジトリの `node_modules` の `playwright` を使うので、置き場所はリポジトリ（worktree）の直下にする。先に `node -e "require.resolve('playwright')"` で入っていることを確かめる。入っていなければ、リポジトリに依存を足さず、動画は撮らずにスクリーンショット（操作の前後の 2 枚）で残し、動画を撮れなかったことを報告に書く。スクリプトは、`mktemp -d` で worktree の直下に作った専用のディレクトリに置く（既存のファイルを上書き・削除しないため）。出力先は作業用のディレクトリ（ship-generic から呼ばれたときは `evidence/`）。録画は headless のままで撮れる。

```bash
RECDIR=$(mktemp -d ./pw-record.XXXXXX)
REC=$RECDIR/record.mjs
cat > "$REC" << 'EOF'
import { chromium } from 'playwright'

const [, , outDir, url] = process.argv
const browser = await chromium.launch()
const context = await browser.newContext({
  viewport: { width: 1280, height: 720 },
  recordVideo: { dir: outDir, size: { width: 1280, height: 720 } },
})
const page = await context.newPage()
await page.goto(url)

// --- 手順 1 で決めた操作を書く。待つのは時間ではなく、表示される要素 ---
// await page.getByRole('button', { name: '設定' }).waitFor()
// await page.waitForTimeout(2000) // 押す前の状態を 2 秒ほど見せる
// await page.getByRole('button', { name: '設定' }).click()
// await page.getByRole('dialog').waitFor()
// ---------------------------------------------------------------

// 見せたい状態は 2〜3 秒止める（止めないと、再生したときに読み取れない）
await page.waitForTimeout(2500)
await context.close()
await browser.close()
EOF

node "$REC" <出力先のディレクトリ>/raw <URL>
rm -f "$REC" && rmdir "$RECDIR"
```

   - SP の画面は `viewport` と `recordVideo.size` を SP の幅（375x812 など）にそろえる。
   - ログインが要る画面は、ログイン済みの状態を `storageState` で読み込んでから撮る。ログインの操作（email・パスワードの入力）は映さない。`storageState` のファイルはセッションの情報そのものなので、撮り終えたら消す。
   - 1 本は 1 つの流れに絞る。30 秒を超えるなら、画面や端末ごとに分ける。

3. **H.264 の mp4 に変換する**

   Playwright の録画は webm（VP8）。GitHub は webm も受け付けるが、古い Safari でも再生できるように H.264 の mp4 にする。

```bash
ffmpeg -n -v error -i <出力先>/raw/<録画>.webm \
  -vf "scale=trunc(iw/2)*2:trunc(ih/2)*2" \
  -c:v libx264 -pix_fmt yuv420p -crf 23 -movflags +faststart \
  <出力先>/03-open-settings-dialog.mp4 \
  && echo "converted" || echo "変換に失敗（同じ名前の出力が既にある場合を含む）。以降の手順に進まない"
```

   - `-n` は、同じ名前の出力があれば上書きせずに失敗させる（報告済み・貼付済みの動画を消さない）。撮り直すときは、別の名前で出すか、古いファイルを自分で消してから実行する。
   - 変換に失敗したら、手順 4・5 に進まない。失敗したのに同じパスを確かめると、前に撮った古い動画を、新しい録画の証拠として確認・添付することになる。
   - `scale=trunc(iw/2)*2:trunc(ih/2)*2` は、幅・高さを偶数にそろえる（`yuv420p` は奇数だと変換に失敗する）。
   - 冒頭の読み込み中の白い画面が長いときは、`-ss <秒>` を `-i` の前に足して切る。
   - ffmpeg が無ければ webm のまま使う。その場合、手順 4 の確認はできないので、中身を確かめていないことを報告に書く。

4. **中身を確かめる**

   動画は会話の中で再生できないので、コマを並べた画像を作って Read ツールで開く。1 枚に入るのは 6 秒分で、動画の長さに応じて `sheet-01.png`、`sheet-02.png`… と続くので、最後の 1 枚まで開く。見せたい状態が写っていなければ撮り直す。中身を見ずに「撮れた」と報告しない。

```bash
# 確認のたびに別のディレクトリへ出し、前の画像を上書きしない。
# ディレクトリを作れなかったときは ffmpeg を実行しない（SHEETS が空だと、ルート直下へ書こうとする）
SHEETS=$(mktemp -d <出力先>/raw/sheets.XXXXXX) \
  && ffmpeg -n -v error -i <出力先>/03-open-settings-dialog.mp4 \
       -vf "fps=2,scale=320:-1,tile=4x3" "$SHEETS/sheet-%02d.png"
```

5. **PR に貼る、またはパスを報告する**

   ship-generic から呼ばれたときは、`verify.md` の「画像・動画を PR 本文に添付する」に従って PR 本文に貼る。単体で頼まれたときは、動画のパスをユーザーに報告する。

---

## Tips

- `browser_snapshot` はインタラクティブ要素のロール・名前・状態を返すため、クリック対象の特定に活用する
- `browser_console_messages` で JS エラーを確認できる
- `browser_network_requests` で API リクエスト・レスポンスを確認できる
- 操作が見つからない場合は `browser_evaluate` で DOM を直接調査する

## 7. 後処理

動作確認・テストが終わったら、自分が作ったものだけを片付ける。

1. **ブラウザを閉じる**: `browser_close` でブラウザインスタンスを終了
2. **自分が撮ったスクリーンショット・動画を消す**: 撮ったファイルを名前で指定して消す。`rm -f *.png` や `rm -rf .playwright-mcp/` のようにまとめて消さない（同じ場所に、別の作業が撮ったファイルが残っていることがある）
3. ユーザーにパスを報告した動画・画像は消さない（消すのは、途中で作った webm やコマ一覧などの中間ファイル）
4. **Playwright MCP が残したファイルを消す**: 操作のたびに MCP の出力先（`.playwright-mcp/`）にできる `page-<時刻>.yml` と `console-<時刻>.log` のうち、自分の作業の時刻のものを消す
5. PR 本文に貼るために撮ったもの（ship-generic の `evidence/`）は、PR がマージされるまで消さない（撮り直しと本文の差し替えに使う）

---

## 注意事項

- Playwright は独自のブラウザインスタンスを起動する。**絶対にデフォルトブラウザのプロファイルを共有しないこと**
- 録画スクリプトでは `chromium.launch()` を使い、普段使いのブラウザのユーザープロファイルは指定しない
- テスト完了後は必ず「7. 後処理」を実行する
