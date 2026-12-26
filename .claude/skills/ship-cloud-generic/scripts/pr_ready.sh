#!/usr/bin/env bash
# PR の draft を外す。REST に draft を外す操作は無い（GraphQL だけ）ので、gh pr ready を試し、
# 通らなければ（クラウドのセッションでは GraphQL が 403 になる）exit 5 で知らせる。呼び出し元は止まらずに注記して先へ進む。
# usage: pr_ready.sh <PR 番号>
# exit: 0 draft を外した・もともと draft でない / 5 外せなかった / 1 PR の取得に失敗 / 2 引数の不備
set -euo pipefail
# shellcheck source=/dev/null
. "$(dirname "$0")/lib.sh"

[ "$#" -eq 1 ] || {
  echo "usage: pr_ready.sh <PR 番号>" >&2
  exit 2
}
R=$(ship_repo)
N=${1#\#}

draft=$(gh api "repos/$R/pulls/$N" --jq .draft) || exit 1
if [ "$draft" != "true" ]; then
  echo "PR #${N} はもともと draft でない"
  exit 0
fi

if err=$(gh pr ready "$N" -R "$R" 2>&1); then
  echo "PR #${N} の draft を外した"
  exit 0
fi
printf '%s\n' "$err" >&2
echo "draft を外せなかった。REST に代わりの操作が無い（クラウドのセッションでは GraphQL が通らない）" >&2
exit 5
