#!/usr/bin/env bash
# PR の情報を、gh pr view --json と同じ名前の項目の JSON で出す（REST だけで取る）。
# usage: pr_view.sh [PR 番号] [jq の式]
#   PR 番号を省くと、今のブランチの open な PR。jq の式を渡すと、その結果を出す（文字列は引用符なし。gh pr view -q と同じ）
#   例: pr_view.sh 123 .baseRefName
# 出す項目: number url title body state(OPEN/CLOSED/MERGED) isDraft baseRefName headRefName headRefOid
#           author.login labels[].name mergeable(MERGEABLE/CONFLICTING/UNKNOWN) mergeStateStatus(CLEAN/DIRTY/BLOCKED/…)
# reviewDecision は REST に無いので出さない。
# exit: 0 成功 / 1 取得に失敗 / 2 引数の不備 / 3 今のブランチに open な PR が無い
set -euo pipefail
# shellcheck source=/dev/null
. "$(dirname "$0")/lib.sh"

R=$(ship_repo)
N=$(ship_pr_number "$R" "${1:-}")
EXPR=${2:-.}

gh api "repos/$R/pulls/$N" --jq '{
  number,
  url: .html_url,
  title,
  body: (.body // ""),
  state: (if .merged_at then "MERGED" elif .state == "open" then "OPEN" else "CLOSED" end),
  isDraft: .draft,
  baseRefName: .base.ref,
  headRefName: .head.ref,
  headRefOid: .head.sha,
  author: {login: .user.login},
  labels: [.labels[] | {name}],
  mergeable: (if .mergeable == null then "UNKNOWN" elif .mergeable then "MERGEABLE" else "CONFLICTING" end),
  mergeStateStatus: ((.mergeable_state // "unknown") | ascii_upcase)
} | '"$EXPR"
