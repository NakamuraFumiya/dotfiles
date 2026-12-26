#!/usr/bin/env bash
# 画面を変える PR の「見た目の確認待ち」と、人の OK を受けた記録を
# ${XDG_STATE_HOME:-$HOME/.local/state}/autopilot-generic/visual.json に持つ。
# 中身は PR の URL をキーにしたオブジェクト:
#   {"https://github.com/.../pull/1": {
#      "status": "pending" | "approved" | "none",       none は、確認を頼む前に直しの指示だけを読んだもの
#      "head": "<確認を頼んだ commit の SHA>",
#      "approved_head": "<OK を受けた commit の SHA>" | null, "approved_at": "..." | null, "approved_via": "github" | "slack" | null,
#      "notify_channel": "C... または D..." | null, "notify_ts": "1234.5678" | null,   確認を頼んだ Slack のメッセージ
#      "comment_cursor": 0,          読み終えた PR のコメントの ID（これ以下の ID の /autopilot のコメントは読まない）
#      "reply_ts": "1234.5679" | null,  読み終えた Slack の返信の ts（これ以下の ts の返信は読まない）
#      "updated_at": "..."}}
#
# OK は、確認を頼んだ commit（head）に対するものとして記録する。PR の先端がその commit から動いたら（push があったら）、
# status は new になり、確認を頼み直す。動いたあとの画面を人が見ていないため。
#
# usage:
#   visual.sh list                                    全件を JSON で出す（ファイルが無ければ {}）
#   visual.sh status <url> <head>                     approved（head に OK を受けた）/ pending（head の確認を頼んで返事待ち）/
#                                                     new（記録が無いか、先端が動いた。確認を頼む）のどれかを stdout に出す
#   visual.sh notify <url> <head> <channel> <ts> <comment_cursor>
#                                                     head の確認を頼んだと記録する。送れなかったときは channel と ts に "" を渡す。
#                                                     comment_cursor には、頼んだ時点の PR のコメントの ID の最大を渡す
#                                                     （それまでの OK は、前の commit に対するものなので数えない）
#   visual.sh approve <url> <head> <github|slack>     head に OK を受けたと記録する。head の確認を頼んでいなければ exit 1
#   visual.sh seen <url> <comment_cursor> [<reply_ts>]  読み終えた位置を進める（戻しはしない）。確認を頼む前に直しの指示を
#                                                     受けたときは記録が無いので、status が none の記録を作る（status では new になる）
#   visual.sh prune <prs.json>                        prs.json（collect_prs.sh の出力）に無い PR（閉じた・マージした）の記録を消す
set -euo pipefail

STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/autopilot-generic"
FILE="$STATE_DIR/visual.json"

read_all() {
  if [ -s "$FILE" ]; then cat "$FILE"; else echo '{}'; fi
}

# 読み取りか jq が失敗したまま書くと空のファイルで上書きして記録が消えるので、結果を受けてから一時ファイル経由で置き換える
write_all() {
  local tmp
  mkdir -p "$STATE_DIR"
  tmp=$(mktemp "$STATE_DIR/visual.json.XXXXXX")
  cat >"$tmp"
  mv "$tmp" "$FILE"
}

now() { date -u +%Y-%m-%dT%H:%M:%SZ; }

case "${1:-}" in
  list)
    read_all | jq .
    ;;
  status)
    [ "$#" -eq 3 ] || { echo "usage: visual.sh status <url> <head>" >&2; exit 2; }
    read_all | jq -r --arg u "$2" --arg h "$3" '
      .[$u] as $r
      | if $r == null then "new"
        elif $r.status == "approved" and $r.approved_head == $h then "approved"
        elif $r.status == "pending" and $r.head == $h then "pending"
        else "new" end'
    ;;
  notify)
    [ "$#" -eq 6 ] || { echo "usage: visual.sh notify <url> <head> <channel> <ts> <comment_cursor>" >&2; exit 2; }
    updated=$(read_all | jq --arg u "$2" --arg h "$3" --arg c "$4" --arg ts "$5" --argjson cur "$6" --arg now "$(now)" '
      .[$u] = {
        status: "pending", head: $h,
        approved_head: null, approved_at: null, approved_via: null,
        notify_channel: (if $c == "" then null else $c end), notify_ts: (if $ts == "" then null else $ts end),
        comment_cursor: ([(.[$u].comment_cursor // 0), $cur] | max),
        reply_ts: null,
        updated_at: $now
      }')
    write_all <<<"$updated"
    echo "pending: $2 @ $3"
    ;;
  approve)
    [ "$#" -eq 4 ] || { echo "usage: visual.sh approve <url> <head> <github|slack>" >&2; exit 2; }
    case "$4" in github | slack) ;; *) echo "via は github か slack" >&2; exit 2 ;; esac
    current=$(read_all | jq -r --arg u "$2" '.[$u] | if . == null then "" else "\(.status) \(.head)" end')
    if [ "$current" != "pending $3" ]; then
      echo "not pending: $2 の $3 は確認を頼んでいない（記録: ${current:-なし}）" >&2
      exit 1
    fi
    updated=$(read_all | jq --arg u "$2" --arg h "$3" --arg via "$4" --arg now "$(now)" '
      .[$u] += {status: "approved", approved_head: $h, approved_at: $now, approved_via: $via, updated_at: $now}')
    write_all <<<"$updated"
    echo "approved: $2 @ $3（$4）"
    ;;
  seen)
    [ "$#" -ge 3 ] && [ "$#" -le 4 ] || { echo "usage: visual.sh seen <url> <comment_cursor> [<reply_ts>]" >&2; exit 2; }
    # Slack の ts は桁の決まった文字列（秒 10 桁.6 桁）なので、数にせず文字列のまま比べる。数にすると下の桁が丸められる
    updated=$(read_all | jq --arg u "$2" --argjson cur "$3" --arg ts "${4:-}" --arg now "$(now)" '
      if .[$u] == null then .[$u] = {status: "none", head: null, comment_cursor: 0, reply_ts: null} else . end
      | .[$u].comment_cursor = ([(.[$u].comment_cursor // 0), $cur] | max)
      | if $ts == "" then .
        elif (.[$u].reply_ts // "") >= $ts then .
        else .[$u].reply_ts = $ts end
      | .[$u].updated_at = $now')
    write_all <<<"$updated"
    echo "seen: $2"
    ;;
  prune)
    [ "$#" -eq 2 ] || { echo "usage: visual.sh prune <prs.json>" >&2; exit 2; }
    # 一覧を取れなかった実行の出力で消すと、確認待ちの記録をすべて失うので、配列であることを確かめてから使う
    jq -e 'type == "array"' "$2" >/dev/null || { echo "$2 が collect_prs.sh の出力（配列）でない" >&2; exit 2; }
    updated=$(read_all | jq --slurpfile prs "$2" '
      ($prs[0] | map(.url)) as $open | with_entries(select(.key as $k | $open | index($k)))')
    write_all <<<"$updated"
    echo "pruned"
    ;;
  *)
    echo "usage: visual.sh list|status|notify|approve|seen|prune" >&2
    exit 2
    ;;
esac
