#!/usr/bin/env bash
# PR 本文を読む・置き換える（gh pr view --json body / gh pr edit --body-file の代わり。REST だけで行う）。
# usage: pr_body.sh <PR 番号> get            → 本文を標準出力に出す
#        pr_body.sh <PR 番号> set <body.md>  → 本文を body.md の内容で置き換える（全置換。直前に get した本文から作る）
# exit: 0 成功 / 1 取得・更新に失敗 / 2 引数の不備
set -euo pipefail
# shellcheck source=/dev/null
. "$(dirname "$0")/lib.sh"

usage() {
  echo "usage: pr_body.sh <PR 番号> get | set <body.md>" >&2
  exit 2
}
[ "$#" -ge 2 ] || usage
R=$(ship_repo)
N=${1#\#}

case "$2" in
  get)
    gh api "repos/$R/pulls/$N" --jq '.body // ""'
    ;;
  set)
    [ "$#" -eq 3 ] && [ -f "$3" ] || usage
    # 末尾の改行を落とす。get の出力は末尾に改行が 1 つ付くので、そのまま送ると get → set のたびに本文の末尾の空行が増える
    gh api -X PATCH "repos/$R/pulls/$N" -f body="$(cat "$3")" --silent
    echo "updated: PR #${N} の本文"
    ;;
  *) usage ;;
esac
