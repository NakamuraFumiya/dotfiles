#!/usr/bin/env bash
# 最後に送った報告の「してほしいこと」の番号と対象を ${XDG_STATE_HOME:-$HOME/.local/state}/autopilot-generic/actions.json に持ち、
# 報告のスレッドへの番号つきの返信（`1 OK` など）を、どの対象への答えかに対応づける。
# 中身:
#   {"channel": "C... または D...", "report_ts": "1234.5678", "reply_ts": "1234.5679" | null,   reply_ts は読み終えた返信の ts
#    "saved_at": "...",
#    "items": [{"n": 1, "kind": "review_stuck", "target": "<PR の URL かチケット ID>", "head": "<sha>" | null,
#               "proposal": "<OK で行うこと>"}]}
#   kind の意味と、OK で行うことは SKILL.md のステップ 5 の「してほしいことに載せるもの」にある。
#
# usage:
#   actions.sh save <items.json> <channel> <report_ts>   送った報告の番号と対象を記録する（前の記録は置き換える）
#   actions.sh list                                       記録を JSON で出す（ファイルが無ければ {}）
#   actions.sh count                                      記録している番号の数を出す（gate.sh が使う）
#   actions.sh match <reply_ts> <text>                    返信を読む。行ごとに「<番号> <答え>」を探し、JSON の配列で出す:
#                                                         [{"n": 1, "item": {...}, "answer": "ok" | "text", "text": "OK"}]
#                                                         exit 0 1 件以上 / 1 読む返信でない（読み終えた・報告そのもの・番号が無い）
#   actions.sh seen <reply_ts>                            読み終えた位置を進める（戻しはしない）
set -euo pipefail

STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/autopilot-generic"
FILE="$STATE_DIR/actions.json"

read_all() {
  if [ -s "$FILE" ]; then cat "$FILE"; else echo '{}'; fi
}

write_all() {
  local tmp
  mkdir -p "$STATE_DIR"
  tmp=$(mktemp "$STATE_DIR/actions.json.XXXXXX")
  cat >"$tmp"
  mv "$tmp" "$FILE"
}

case "${1:-}" in
  save)
    [ "$#" -eq 4 ] || { echo "usage: actions.sh save <items.json> <channel> <report_ts>" >&2; exit 2; }
    jq -e 'type == "array" and all(.[]; (.n | type) == "number" and (.kind | type) == "string" and (.target | type) == "string")' "$2" >/dev/null \
      || { echo "$2 が [{n, kind, target, ...}] の配列でない" >&2; exit 2; }
    updated=$(jq -n --slurpfile items "$2" --arg c "$3" --arg ts "$4" --arg now "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
      '{channel: $c, report_ts: $ts, reply_ts: null, saved_at: $now, items: $items[0]}')
    write_all <<<"$updated"
    echo "saved: $(jq '.items | length' <<<"$updated") 件"
    ;;
  list)
    read_all | jq .
    ;;
  count)
    read_all | jq '.items // [] | length'
    ;;
  match)
    [ "$#" -eq 3 ] || { echo "usage: actions.sh match <reply_ts> <text>" >&2; exit 2; }
    # Slack の ts は桁の決まった文字列なので、文字列のまま比べる（visual.sh と同じ）
    result=$(read_all | jq --arg ts "$2" --arg text "$3" '
      if (.report_ts // null) == null or $ts == .report_ts or $ts <= (.reply_ts // "") then []
      else . as $s
        # 日本語の入力で打った全角の英数字・空白（「１ ＯＫ」）も、半角と同じに読む
        | [$text | explode | map(if . >= 65281 and . <= 65374 then . - 65248 elif . == 12288 then 32 else . end) | implode
           | split("\n")[]
           | capture("^\\s*(?<n>[0-9]+)[\\s.:：、)）]*(?<rest>.*?)\\s*$")?
           | (.n | tonumber) as $n
           | ($s.items[] | select(.n == $n)) as $item
           | {n: $n, item: $item,
              answer: (if (.rest | ascii_downcase | test("^(ok|lgtm|はい|お願いします)[.!。！]?$")) then "ok" else "text" end),
              text: .rest}]
      end')
    echo "$result"
    [ "$(jq length <<<"$result")" -gt 0 ]
    ;;
  seen)
    [ "$#" -eq 2 ] || { echo "usage: actions.sh seen <reply_ts>" >&2; exit 2; }
    updated=$(read_all | jq --arg ts "$2" 'if (.reply_ts // "") >= $ts then . else .reply_ts = $ts end')
    write_all <<<"$updated"
    echo "seen: $2"
    ;;
  *)
    echo "usage: actions.sh save|list|count|match|seen" >&2
    exit 2
    ;;
esac
