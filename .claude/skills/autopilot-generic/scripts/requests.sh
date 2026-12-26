#!/usr/bin/env bash
# 通知先のチャンネルに自分が書いた依頼を ${XDG_STATE_HOME:-$HOME/.local/state}/autopilot-generic/requests.json に持つ。
# 中身:
#   {"cursor": "1234.5678",          この ts 以下のスレッドの親の投稿は、依頼として読み終えた（依頼でなかったものを含む）
#    "me": "U...",                   自分の Slack のユーザー ID（take で記録する。probe.sh が送り手を絞るのに使う）
#    "checked_at": "...",            probe.sh が最後に依頼の有無を確かめた時刻
#    "paused": {"<PR の URL>": "<止める依頼の ts>"},
#    "requests": {"<依頼の ts>": {
#        "status": "new" | "accepted" | "asked" | "done",
#        "kind": null | "ticket" | "parent_add" | "parent_remove" | "status" | "pause" | "resume" | "new_parent" | "refused" | "unclear",
#        "target": null | "<チケット ID か PR の URL>",
#        "text": "<依頼の本文>",
#        "replies": ["<autopilot がスレッドに返した ts>", ...],   スレッドの返信を読むとき、自分の返信と見分けるため
#        "notes": ["<スレッドに返した結果のキー>", ...],          同じ結果を 2 回返さないため（例: "pr https://..."）
#        "taken_at": "...", "updated_at": "..."}}}
#   status と kind の意味は references/requests.md にある。
#
# autopilot が送るスレッドの親の投稿（質問・見た目の確認の依頼・報告）は、parked.json・visual.json・actions.json が
# 送ったときの ts を持っているので、candidates はそれを除く。依頼として読むのは、そのどれにも無い自分の投稿だけ。
#
# usage:
#   requests.sh cursor                      読み終えた位置を出す。記録が無ければ今の時刻で始める（入れる前の投稿は読まない）
#   requests.sh candidates <messages.json>  まだ読んでいない依頼を JSON の配列で出す。exit 0 1 件以上 / 1 無し
#   requests.sh take <messages.json> <me>   依頼を status "new" で記録し、読み終えた位置を messages の最大の ts まで進める
#   requests.sh seen <ts>                   読み終えた位置を進める（戻しはしない）
#   requests.sh due                         依頼の有無を確かめる間隔が明けたか。exit 0 明けた / 1 まだ
#   requests.sh checked                     依頼の有無を確かめた時刻を記録する
#   requests.sh set <ts> <status> [<kind> [<target>]]   依頼の状態を変える
#   requests.sh reply <ts> <reply_ts>       依頼のスレッドに返した ts を記録する
#   requests.sh note <ts> <key>             結果をスレッドに返したと記録する。exit 0 初めて / 1 返し済み
#   requests.sh pause <url> <ts> | resume <url>   PR の作業を止める・再開する
#   requests.sh list                        終わっていない依頼と止めた PR を JSON で出す
#   requests.sh count                       終わっていない依頼の数を出す（gate.sh が使う）
#
# messages.json は [{"ts": "...", "user": "U...", "text": "...", "thread_ts": "..."（スレッドの返信のときだけ）}]。
set -euo pipefail

STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/autopilot-generic"
FILE="$STATE_DIR/requests.json"
CHECK_MIN=${AUTOPILOT_REQUEST_CHECK_MIN:-15}

read_all() {
  if [ -s "$FILE" ]; then cat "$FILE"; else echo '{}'; fi
}

# 読み取りか jq が失敗したまま書くと空のファイルで上書きして記録が消えるので、結果を受けてから一時ファイル経由で置き換える
write_all() {
  local tmp
  mkdir -p "$STATE_DIR"
  tmp=$(mktemp "$STATE_DIR/requests.json.XXXXXX")
  cat >"$tmp"
  mv "$tmp" "$FILE"
}

read_or_empty() { # read_or_empty <file> → JSON オブジェクト（無い・読めなければ {}）
  if [ -s "$1" ] && jq -e 'type == "object"' "$1" >/dev/null 2>&1; then cat "$1"; else echo '{}'; fi
}

now() { date -u +%Y-%m-%dT%H:%M:%SZ; }

ensure_cursor() {
  local cur
  cur=$(read_all | jq -r '.cursor // empty')
  if [ -z "$cur" ]; then
    cur="$(date +%s).000000"
    write_all <<<"$(read_all | jq --arg c "$cur" '.cursor = $c')"
  fi
  echo "$cur"
}

# Slack の ts は桁の決まった文字列（秒 10 桁.6 桁）なので、数にせず文字列のまま比べる（visual.sh と同じ）
candidates() { # candidates <messages.json> → 依頼の配列
  local own
  own=$(jq -n \
    --argjson parked "$(read_or_empty "$STATE_DIR/parked.json")" \
    --argjson visual "$(read_or_empty "$STATE_DIR/visual.json")" \
    --argjson actions "$(read_or_empty "$STATE_DIR/actions.json")" \
    '[($parked[] | .notify_ts), ($visual[] | .notify_ts), $actions.report_ts] | map(select(. != null))')
  read_all | jq --slurpfile m "$1" --argjson own "$own" '
    . as $s
    | ($s.cursor // "") as $cur
    | [$m[0][]
       | select(.ts > $cur)
       | select((.thread_ts // .ts) == .ts)
       | select(($s.me // null) == null or .user == $s.me)
       | select(.ts as $t | ($own | index($t)) == null)
       | select(.ts as $t | ($s.requests // {}) | has($t) | not)]
    | sort_by(.ts)'
}

case "${1:-}" in
  cursor)
    ensure_cursor
    ;;
  candidates)
    [ "$#" -eq 2 ] || { echo "usage: requests.sh candidates <messages.json>" >&2; exit 2; }
    jq -e 'type == "array"' "$2" >/dev/null || { echo "$2 が投稿の配列でない" >&2; exit 2; }
    ensure_cursor >/dev/null
    result=$(candidates "$2")
    echo "$result"
    [ "$(jq length <<<"$result")" -gt 0 ]
    ;;
  take)
    [ "$#" -eq 3 ] || { echo "usage: requests.sh take <messages.json> <me>" >&2; exit 2; }
    jq -e 'type == "array"' "$2" >/dev/null || { echo "$2 が投稿の配列でない" >&2; exit 2; }
    [[ "$3" =~ ^[UW][A-Z0-9]+$ ]] || { echo "me が Slack のユーザー ID の形でない" >&2; exit 2; }
    ensure_cursor >/dev/null
    updated=$(read_all | jq --arg me "$3" '.me = $me')
    write_all <<<"$updated"
    found=$(candidates "$2")
    # 終わってから 7 日たった依頼は消す。読み終えた位置より前の ts なので、消しても 2 回読まれない
    updated=$(read_all | jq --argjson found "$found" --slurpfile m "$2" --arg now "$(now)" '
      .requests = ((.requests // {})
        | with_entries(select(.value.status != "done"
            or ((.value.updated_at | fromdateiso8601) > (($now | fromdateiso8601) - 7 * 86400)))))
      | reduce $found[] as $r (.; .requests[$r.ts] = {status: "new", kind: null, target: null, text: $r.text,
                                                      replies: [], notes: [], taken_at: $now, updated_at: $now})
      | .cursor = ([.cursor, ($m[0][] | .ts)] | max)')
    write_all <<<"$updated"
    echo "$found"
    ;;
  seen)
    [ "$#" -eq 2 ] || { echo "usage: requests.sh seen <ts>" >&2; exit 2; }
    ensure_cursor >/dev/null
    updated=$(read_all | jq --arg ts "$2" 'if .cursor >= $ts then . else .cursor = $ts end')
    write_all <<<"$updated"
    echo "seen: $(jq -r .cursor <<<"$updated")"
    ;;
  due)
    checked=$(read_all | jq -r '.checked_at // empty')
    [ -n "$checked" ] || exit 0
    [ $(($(date -u +%s) - $(jq -rn --arg t "$checked" '$t | fromdateiso8601'))) -ge $((CHECK_MIN * 60)) ]
    ;;
  checked)
    updated=$(read_all | jq --arg now "$(now)" '.checked_at = $now')
    write_all <<<"$updated"
    ;;
  set)
    [ "$#" -ge 3 ] && [ "$#" -le 5 ] || { echo "usage: requests.sh set <ts> <status> [<kind> [<target>]]" >&2; exit 2; }
    case "$3" in new | accepted | asked | done) ;; *) echo "status は new / accepted / asked / done" >&2; exit 2 ;; esac
    read_all | jq -e --arg ts "$2" '.requests // {} | has($ts)' >/dev/null || { echo "記録に無い依頼: $2" >&2; exit 1; }
    updated=$(read_all | jq --arg ts "$2" --arg st "$3" --arg k "${4:-}" --arg t "${5:-}" --arg now "$(now)" '
      .requests[$ts] += ({status: $st, updated_at: $now}
        + (if $k == "" then {} else {kind: $k} end)
        + (if $t == "" then {} else {target: $t} end))')
    write_all <<<"$updated"
    echo "set: $2 $3${4:+ $4}${5:+ $5}"
    ;;
  reply)
    [ "$#" -eq 3 ] || { echo "usage: requests.sh reply <ts> <reply_ts>" >&2; exit 2; }
    updated=$(read_all | jq -e --arg ts "$2" --arg r "$3" '
      if (.requests // {}) | has($ts) then .requests[$ts].replies = ((.requests[$ts].replies // []) + [$r] | unique) else error("no") end') \
      || { echo "記録に無い依頼: $2" >&2; exit 1; }
    write_all <<<"$updated"
    echo "reply: $2 ← $3"
    ;;
  note)
    [ "$#" -eq 3 ] || { echo "usage: requests.sh note <ts> <key>" >&2; exit 2; }
    read_all | jq -e --arg ts "$2" '.requests // {} | has($ts)' >/dev/null || { echo "記録に無い依頼: $2" >&2; exit 2; }
    if read_all | jq -e --arg ts "$2" --arg k "$3" '.requests[$ts].notes // [] | index($k) != null' >/dev/null; then
      echo "already: $3"
      exit 1
    fi
    updated=$(read_all | jq --arg ts "$2" --arg k "$3" '.requests[$ts].notes = ((.requests[$ts].notes // []) + [$k])')
    write_all <<<"$updated"
    echo "noted: $3"
    ;;
  pause)
    [ "$#" -eq 3 ] || { echo "usage: requests.sh pause <url> <ts>" >&2; exit 2; }
    updated=$(read_all | jq --arg u "$2" --arg ts "$3" '.paused[$u] = $ts')
    write_all <<<"$updated"
    echo "paused: $2"
    ;;
  resume)
    [ "$#" -eq 2 ] || { echo "usage: requests.sh resume <url>" >&2; exit 2; }
    updated=$(read_all | jq --arg u "$2" '.paused = ((.paused // {}) | del(.[$u]))')
    write_all <<<"$updated"
    echo "resumed: $2"
    ;;
  list)
    read_all | jq '{requests: ((.requests // {}) | with_entries(select(.value.status != "done"))), paused: (.paused // {})}'
    ;;
  count)
    read_all | jq '[(.requests // {})[] | select(.status != "done")] | length'
    ;;
  *)
    echo "usage: requests.sh cursor|candidates|take|seen|due|checked|set|reply|note|pause|resume|list|count" >&2
    exit 2
    ;;
esac
