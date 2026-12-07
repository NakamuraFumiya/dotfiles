#!/usr/bin/env bash
# PR 本文の下書きが参照している手元の画像・動画を GitHub にアップロードし、その下書きで PR 本文を置き換える。
#
# usage: pr_attach.sh <worktree> <PR 番号> <body.md>
#
# body.md の書き方（パスは body.md のあるディレクトリから見た相対パス）:
#   画像: ![何が写っているか](./01-empty.png)
#   動画: ./02-open-dialog.mp4 だけの行（前後に空行を置く。リストの項目の中なら字下げする）
#
# 終わると body.md は PR 本文と同じ内容になる（手元のパスが URL に置き換わる）。
# 途中で失敗しても、同じコマンドをもう一度実行すれば続きから進む。
#
# exit: 0 成功 / 1 アップロードか本文の更新に失敗 / 2 引数・参照先の不備 / 4 gh が --attach に対応していない
set -euo pipefail

if [ "$#" -ne 3 ]; then
  echo "usage: pr_attach.sh <worktree> <PR 番号> <body.md>" >&2
  exit 2
fi

WT=$1
PR=$2
BODY=$3

[ -f "$BODY" ] || {
  echo "not a file: $BODY" >&2
  exit 2
}

# 相対パスで渡された body.md は、cd の前に呼び出し元から見た絶対パスにしておく
BODY_DIR=$(cd "$(dirname "$BODY")" && pwd -P)
BODY=$BODY_DIR/$(basename "$BODY")

cd "$WT"

# grep -q に直接つなぐと、grep が先に終わって gh が SIGPIPE で落ち、pipefail で「非対応」と誤判定する
GH_EDIT_HELP=$(gh pr edit --help 2>/dev/null || true)
[[ "$GH_EDIT_HELP" == *--attach* ]] || {
  echo "この gh は --attach に対応していない（gh を更新する）: $(gh --version | head -1)" >&2
  exit 4
}

VIDEO_LINE='^[[:space:]]*\./[^[:space:]]+\.(mp4|mov|webm)[[:space:]]*$'

# 画像の記法で動画を参照すると、GitHub はプレイヤーではなくリンクとして表示する
if grep -nE '!\[[^]]*\]\(\./[^)]+\.(mp4|mov|webm)\)' "$BODY" >&2; then
  echo "動画は ![...](...) で参照しない。パスだけの行にする（上の行）" >&2
  exit 2
fi

IMAGES=()
while IFS= read -r rel; do
  [ -n "$rel" ] || continue
  [ -f "$BODY_DIR/$rel" ] || {
    echo "本文が参照している画像が無い: $rel" >&2
    exit 2
  }
  IMAGES+=("$BODY_DIR/$rel")
done < <(grep -oE '!\[[^]]*\]\(\./[^)]+\)' "$BODY" | sed -E 's/^!\[[^]]*\]\((.*)\)$/\1/' | sort -u)

VIDEOS=()
while IFS= read -r rel; do
  [ -n "$rel" ] || continue
  [ -f "$BODY_DIR/$rel" ] || {
    echo "本文が参照している動画が無い: $rel" >&2
    exit 2
  }
  VIDEOS+=("$rel")
done < <(grep -E "$VIDEO_LINE" "$BODY" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//' | sort -u)

# PR 本文の取得の失敗を「添付なし」と取り違えると、既存の添付の URL を新しい動画の URL として拾う
attachment_urls() {
  local body
  body=$(gh pr view "$PR" --json body -q .body) || return 1
  printf '%s\n' "$body" | { grep -oE 'https://github\.com/user-attachments/assets/[0-9a-f-]+' || true; } | sort -u
}

# 動画は本文から参照せずに添付すると、gh が PR 本文の末尾に URL を 1 行足す。
# その URL を拾い、下書きのパスだけの行と入れ替える（末尾に足された行は、最後の本文の置き換えで消える）
for rel in ${VIDEOS[@]+"${VIDEOS[@]}"}; do
  before=$(attachment_urls) || {
    echo "PR 本文を取得できなかった" >&2
    exit 1
  }
  gh pr edit "$PR" --attach "$BODY_DIR/$rel" >/dev/null || {
    echo "動画のアップロードに失敗: $rel" >&2
    exit 1
  }
  after=$(attachment_urls) || {
    echo "PR 本文を取得できなかった（動画は上がっている。PR 本文の末尾の URL を確かめる）: $rel" >&2
    exit 1
  }
  url=$(comm -13 <(printf '%s\n' "$before") <(printf '%s\n' "$after"))
  # 0 件は拾えなかった、2 件以上は同じ間にほかの添付が足された。どれが自分の動画か決められない
  [ "$(printf '%s' "$url" | grep -c .)" -eq 1 ] || {
    echo "アップロードした動画の URL を PR 本文から 1 つに決められなかった（PR 本文の末尾を確かめる）: $rel" >&2
    exit 1
  }
  REL=$rel URL=$url perl -0pi -e 's/^([ \t]*)\Q$ENV{REL}\E[ \t]*$/$1$ENV{URL}/mg' "$BODY"
  echo "uploaded: $rel" >&2
done

# 上の抽出・置き換えから漏れた動画の行（パスに空白がある、行末が CRLF など）を残したまま本文を公開しない
if grep -nE '^[[:space:]]*\./.*\.(mp4|mov|webm)[[:space:]]*$' "$BODY" >&2; then
  echo "動画の行を URL に置き換えられなかった（上の行）。ファイル名は空白を含めず、行末は LF にする" >&2
  exit 2
fi

ARGS=(--body-file "$BODY")
for f in ${IMAGES[@]+"${IMAGES[@]}"}; do
  ARGS+=(--attach "$f")
done

gh pr edit "$PR" "${ARGS[@]}" >/dev/null || {
  echo "PR 本文の更新に失敗（画像の一部だけ上がっていることがある。PR 本文を確かめてから再実行する）" >&2
  exit 1
}

# 取り直しに失敗したときに下書きを空にしないよう、成功してから置き換える
FINAL=$(gh pr view "$PR" --json body -q .body) || {
  echo "PR 本文は更新したが、取り直しに失敗した。body.md は更新前の下書きのまま（再実行すると画像を上げ直す）" >&2
  exit 1
}
printf '%s\n' "$FINAL" >"$BODY"
echo "updated: PR #${PR}（画像 ${#IMAGES[@]} 枚・動画 ${#VIDEOS[@]} 本）"
