#!/usr/bin/env bash
# 今のブランチの PR を draft で作る（gh pr list --head / gh pr create --draft の代わり。REST だけで行う）。
# すでに open な PR があれば作らずにその URL を出す（再実行で落ちないように）。
# usage: pr_create.sh <title> <body.md> [base]
#   base を省くと、リポジトリの既定のブランチ。ブランチは先に push しておく
# 標準出力: PR の URL
# exit: 0 作った / 3 既存の PR を再利用した（本文は更新していない。要るなら pr_body.sh で更新）/ 1 失敗 / 2 引数の不備
set -euo pipefail
# shellcheck source=/dev/null
. "$(dirname "$0")/lib.sh"

[ "$#" -ge 2 ] && [ -f "$2" ] || {
  echo "usage: pr_create.sh <title> <body.md> [base]" >&2
  exit 2
}
TITLE=$1
BODY=$2
R=$(ship_repo)
BRANCH=$(git rev-parse --abbrev-ref HEAD)

rc=0
found=$(ship_pr_for_branch "$R" "$BRANCH") || rc=$?
case "$rc" in
  0)
    echo "既存の PR を再利用する: #${found%% *}" >&2
    printf '%s\n' "${found#* }"
    exit 3
    ;;
  3) ;;
  *) exit 1 ;;
esac

BASE=${3:-$(gh api "repos/$R" --jq .default_branch)}
gh api -X POST "repos/$R/pulls" -f title="$TITLE" -f head="$BRANCH" -f base="$BASE" \
  -f body="$(cat "$BODY")" -F draft=true --jq .html_url
