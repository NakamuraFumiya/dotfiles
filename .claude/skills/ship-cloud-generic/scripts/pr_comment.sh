#!/usr/bin/env bash
# PR にコメントを投稿する。行コメントへのスレッド返信もできる（REST だけで行う。gh pr comment の代わり）。
# usage: pr_comment.sh <PR 番号> <body.md>                     → PR へのコメント
#        pr_comment.sh <PR 番号> <body.md> --reply-to <comment_id> → 行コメントのスレッドへの返信
# 標準出力: 投稿したコメントの URL
# exit: 0 成功 / 1 投稿に失敗 / 2 引数の不備
set -euo pipefail
# shellcheck source=/dev/null
. "$(dirname "$0")/lib.sh"

[ "$#" -eq 2 ] || { [ "$#" -eq 4 ] && [ "$3" = "--reply-to" ]; } && [ -f "$2" ] || {
  echo "usage: pr_comment.sh <PR 番号> <body.md> [--reply-to <comment_id>]" >&2
  exit 2
}
R=$(ship_repo)
N=${1#\#}

if [ "$#" -eq 4 ]; then
  gh api -X POST "repos/$R/pulls/$N/comments/$4/replies" -f body="$(cat "$2")" --jq .html_url
else
  gh api -X POST "repos/$R/issues/$N/comments" -f body="$(cat "$2")" --jq .html_url
fi
