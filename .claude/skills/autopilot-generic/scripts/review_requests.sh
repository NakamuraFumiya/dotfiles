#!/usr/bin/env bash
# PR ごとに、CodeRabbit へのレビュー依頼（@coderabbitai review などの投稿）を最後にした時刻と、
# レビューが先端に付かないまま依頼した回数を ${XDG_STATE_HOME:-$HOME/.local/state}/autopilot-generic/review_requests.json に記録する。
# 中身は PR の URL をキーにしたオブジェクト:
#   {"https://github.com/.../pull/1": {"last": "2026-12-26T06:00:00Z", "count": 2, "refused_last": "<last の値>" | null}}
#   last          最後に依頼した時刻
#   count         レビューが先端に付かないまま依頼した回数。上限で断られた依頼は数えない（refused）
#   refused_last  refused で数えから外した依頼の last。同じ依頼を 2 回外さないために持つ
# 以前の形（URL → 時刻の文字列）は、1 回依頼した記録として読む。
#
# 依頼は PR 1 本につき AUTOPILOT_REVIEW_INTERVAL_MIN 分（既定 60）に 1 回まで。CodeRabbit のレビューの枠が
# 1 時間に 1 回で、15 分ごとの起動のたびに依頼すると、上限で止まった依頼まで回数に数えられるため。
# AUTOPILOT_REVIEW_MAX_REQUESTS 回（既定 3）依頼しても先端にレビューが付かなければ、それ以上は依頼せず人に上げる。
#
# usage:
#   review_requests.sh due <PR の URL> [<not_before>]
#                                         依頼してよいか。not_before（ISO 8601。CodeRabbit が返した、次のレビューが
#                                         使えるようになる時刻）を渡すと、その時刻までも「まだ」にする。
#                                         exit 0 よい / 1 まだ（次に依頼できる時刻を stdout に出す） /
#                                         3 回数を使い切った（依頼せず人に上げる。回数を stdout に出す）
#   review_requests.sh mark <PR の URL>   いま依頼したと記録し、回数を 1 増やす
#   review_requests.sh refused <PR の URL> <limit_at>
#                                         CodeRabbit が上限の返信（limit_at はその返信の時刻）をした。
#                                         最後の依頼より後の返信なら、その依頼を回数から外す（同じ依頼は 1 回だけ）
#   review_requests.sh clear <PR の URL>  記録を消す（レビューが先端に付いたので、回数を数え直す）
#   review_requests.sh list               記録の全件を JSON で出す（ファイルが無ければ {}）
set -euo pipefail

STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/autopilot-generic"
FILE="$STATE_DIR/review_requests.json"
INTERVAL_SEC=$((${AUTOPILOT_REVIEW_INTERVAL_MIN:-60} * 60))
MAX_REQUESTS=${AUTOPILOT_REVIEW_MAX_REQUESTS:-3}

read_all() {
  if [ -s "$FILE" ]; then
    jq 'map_values(if type == "string" then {last: ., count: 1, refused_last: null} else . end)' "$FILE"
  else
    echo '{}'
  fi
}

# 読み取りか jq が失敗したまま書くと空のファイルで上書きして記録が消えるので、結果を受けてから一時ファイル経由で置き換える
write_all() {
  local tmp
  mkdir -p "$STATE_DIR"
  tmp=$(mktemp "$STATE_DIR/review_requests.json.XXXXXX")
  cat >"$tmp"
  mv "$tmp" "$FILE"
}

case "${1:-}" in
  due)
    [ "$#" -ge 2 ] && [ "$#" -le 3 ] || { echo "usage: review_requests.sh due <PR の URL> [<not_before>]" >&2; exit 2; }
    record=$(read_all | jq -c --arg u "$2" '.[$u] // {count: 0}')
    count=$(jq -r '.count // 0' <<<"$record")
    if [ "$count" -ge "$MAX_REQUESTS" ]; then
      echo "$count"
      exit 3
    fi
    next=0
    last=$(jq -r '.last // empty' <<<"$record")
    [ -z "$last" ] || next=$(jq -rn --arg t "$last" --argjson s "$INTERVAL_SEC" '$t | fromdateiso8601 + $s')
    if [ -n "${3:-}" ]; then
      nb=$(jq -rn --arg t "$3" '$t | fromdateiso8601' 2>/dev/null) \
        || { echo "not_before が ISO 8601 の時刻でない: $3（例: 2026-12-26T07:00:00Z）" >&2; exit 2; }
      [ "$nb" -le "$next" ] || next=$nb
    fi
    if [ "$(date -u +%s)" -ge "$next" ]; then
      echo "due: 依頼 ${count} 回${last:+（前回 ${last}）}"
      exit 0
    fi
    jq -rn --argjson n "$next" '$n | todateiso8601'
    exit 1
    ;;
  mark)
    [ "$#" -eq 2 ] || { echo "usage: review_requests.sh mark <PR の URL>" >&2; exit 2; }
    updated=$(read_all | jq --arg u "$2" --arg now "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
      '.[$u] = {last: $now, count: ((.[$u].count // 0) + 1), refused_last: (.[$u].refused_last // null)}')
    write_all <<<"$updated"
    echo "marked: $2（$(jq -r --arg u "$2" '.[$u].count' <<<"$updated") 回目）"
    ;;
  refused)
    [ "$#" -eq 3 ] || { echo "usage: review_requests.sh refused <PR の URL> <limit_at>" >&2; exit 2; }
    jq -en --arg t "$3" '$t | fromdateiso8601' >/dev/null 2>&1 \
      || { echo "limit_at が ISO 8601 の時刻でない: $3" >&2; exit 2; }
    updated=$(read_all | jq --arg u "$2" --arg at "$3" '
      .[$u] as $r
      | if $r == null or ($r.last // null) == null then .
        elif ($at | fromdateiso8601) < ($r.last | fromdateiso8601) then .
        elif $r.refused_last == $r.last then .
        else .[$u] += {count: ([($r.count // 0) - 1, 0] | max), refused_last: $r.last} end')
    write_all <<<"$updated"
    echo "refused: $2（$(jq -r --arg u "$2" '.[$u].count // 0' <<<"$updated") 回）"
    ;;
  clear)
    [ "$#" -eq 2 ] || { echo "usage: review_requests.sh clear <PR の URL>" >&2; exit 2; }
    updated=$(read_all | jq --arg u "$2" 'del(.[$u])')
    write_all <<<"$updated"
    echo "cleared: $2"
    ;;
  list)
    read_all | jq .
    ;;
  *)
    echo "usage: review_requests.sh due|mark|refused|clear|list" >&2
    exit 2
    ;;
esac
