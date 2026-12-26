#!/usr/bin/env bash
# PR の必須チェックの状態を出す（gh pr checks --required [--watch] の代わり。REST だけで行う）。
# usage: pr_checks.sh <PR 番号> [--watch] [--interval 秒]
#
# チェックは、PR の先端のコミットの check run と commit status の両方を見る。
# 必須かどうかは、base のブランチの保護（branches/<base> の protection）と rulesets（rules/branches/<base>）の
# required_status_checks を合わせて決める。どちらも読めないときは、報告されたチェックをすべて必須として扱い、
# 標準エラーにその旨を出す（通っていないものを通ったと取り違えないよう、厳しい側に倒す）。
# 必須でもまだ報告されていないチェックは、gh pr checks --required と同じく数えない（標準エラーに名前を出す）。
#
# 標準出力: 「名前<TAB>結果<TAB>リンク」を 1 行ずつ。結果は gh pr checks --json bucket と同じ pass / fail / pending / skipping / cancel
# exit: 0 すべて pass か skipping / 1 fail か cancel がある / 8 pending がある（--watch では終わるまで待つ）
#   cancel を 1 にするのは gh と違う（gh は cancel だけなら 0 を返す）。取り消された必須チェックは通っていないので、
#   通ったものとして PR を Open しないため
#       4 必須のチェックが 1 つも報告されていない / 2 引数の不備 / 6 PR やチェックを取得できない
set -uo pipefail
# shellcheck source=/dev/null
. "$(dirname "$0")/lib.sh"

usage() {
  echo "usage: pr_checks.sh <PR 番号> [--watch] [--interval 秒]" >&2
  exit 2
}
[ "$#" -ge 1 ] || usage
N=${1#\#}
shift
WATCH=0
INTERVAL=10
while [ "$#" -gt 0 ]; do
  case "$1" in
    --watch) WATCH=1 ;;
    --interval)
      [ "$#" -ge 2 ] || usage
      INTERVAL=$2
      shift
      ;;
    *) usage ;;
  esac
  shift
done

R=$(ship_repo) || exit 2

# 必須のチェック名を 1 行ずつ。どちらも読めなければ 1 を返す
required_names() {
  local base=$1 ok=0 out
  if out=$(gh api "repos/$R/branches/$base" \
    --jq '.protection.required_status_checks // {} | ((.contexts // [])[]), ((.checks // [])[] | .context)' 2>/dev/null); then
    ok=1
    printf '%s\n' "$out"
  fi
  if out=$(gh api --paginate "repos/$R/rules/branches/$base" \
    --jq '.[] | select(.type == "required_status_checks") | .parameters.required_status_checks[].context' 2>/dev/null); then
    ok=1
    printf '%s\n' "$out"
  fi
  [ "$ok" -eq 1 ]
}

# 「名前<TAB>結果<TAB>リンク」。同じ名前の check run は、始まった時刻が新しいものだけを残す
all_checks() {
  local sha=$1 runs statuses
  runs=$(gh api --paginate "repos/$R/commits/$sha/check-runs?per_page=100" --jq '.check_runs[] | [
      .name,
      (if .status != "completed" then "pending"
       elif .conclusion == "success" then "pass"
       elif .conclusion == "skipped" or .conclusion == "neutral" then "skipping"
       elif .conclusion == "cancelled" then "cancel"
       else "fail" end),
      (.details_url // .html_url // ""),
      (.started_at // "")
    ] | @tsv') || return 1
  statuses=$(gh api "repos/$R/commits/$sha/status?per_page=100" --jq '.statuses[] | [
      .context,
      (if .state == "success" then "pass" elif .state == "pending" then "pending" else "fail" end),
      (.target_url // ""),
      (.updated_at // "")
    ] | @tsv') || return 1
  printf '%s\n%s\n' "$runs" "$statuses" | awk 'NF' | sort -t "$(printf '\t')" -k4,4r |
    awk -F '\t' -v OFS='\t' '!seen[$1]++ { print $1, $2, $3 }' | sort
}

evaluate() {
  local pr base sha req req_ok=1 checks selected missing
  pr=$(gh api "repos/$R/pulls/$N" --jq '"\(.base.ref) \(.head.sha)"') || {
    echo "PR #${N} を取得できない" >&2
    return 6
  }
  base=${pr% *}
  sha=${pr#* }
  req=$(required_names "$base") || req_ok=0
  checks=$(all_checks "$sha") || {
    echo "チェックの状態を取得できない" >&2
    return 6
  }

  if [ "$req_ok" -eq 1 ]; then
    selected=$(awk -F '\t' 'NR == FNR { if ($0 != "") want[$0] = 1; next } ($1 in want)' \
      <(printf '%s\n' "$req") <(printf '%s\n' "$checks"))
    missing=$(awk -F '\t' 'NR == FNR { have[$1] = 1; next } $0 != "" && !($0 in have)' \
      <(printf '%s\n' "$checks") <(printf '%s\n' "$req" | sort -u))
    [ -z "$missing" ] || printf '必須だがまだ報告されていないチェック: %s\n' "$(printf '%s' "$missing" | paste -sd, -)" >&2
  else
    echo "base の保護と rulesets を読めなかったので、報告されたチェックをすべて必須として扱う" >&2
    selected=$checks
  fi

  if [ -z "$selected" ]; then
    echo "必須のチェックが報告されていない（base: ${base}）" >&2
    return 4
  fi
  RESULT=$selected
  if printf '%s\n' "$selected" | cut -f2 | grep -qxE 'fail|cancel'; then
    return 1
  fi
  if printf '%s\n' "$selected" | cut -f2 | grep -qx pending; then
    return 8
  fi
  return 0
}

while :; do
  RESULT=
  evaluate
  rc=$?
  if [ "$WATCH" -eq 1 ] && [ "$rc" -eq 8 ]; then
    sleep "$INTERVAL"
    continue
  fi
  [ -z "$RESULT" ] || printf '%s\n' "$RESULT"
  exit "$rc"
done
