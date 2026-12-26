#!/usr/bin/env bash
# 人の判断待ちで止めたチケット（保留）を ${XDG_STATE_HOME:-$HOME/.local/state}/autopilot-generic/parked.json に記録する。
# 中身はチケット ID をキーにしたオブジェクト:
#   {"PROJ-123": {"parked_at": "...", "ticket_updated_at": "...", "notify_channel": "C... または D...", "notify_ts": "1234.5678"}}
#
# usage:
#   parked.sh list                                            保留の全件を JSON で出す（ファイルが無ければ {}）
#   parked.sh add <ticket> <ticket_updated_at> <notify_channel> <notify_ts>
#                                                             保留を記録する（同じチケットは上書き）。通知先に送れなかったときは channel と ts に "" を渡す
#   parked.sh changed <ticket> <current_updated_at>           exit 0 チケットが保留後に更新された / 1 更新なし / 2 保留にない
#   parked.sh remove <ticket>                                 保留を解く
set -euo pipefail

STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/autopilot-generic"
FILE="$STATE_DIR/parked.json"

read_all() {
  if [ -s "$FILE" ]; then cat "$FILE"; else echo '{}'; fi
}

# 書きかけのファイルを別の読み手に見せないよう、一時ファイルに書いてから置き換える
write_all() {
  local tmp
  mkdir -p "$STATE_DIR"
  tmp=$(mktemp "$STATE_DIR/parked.json.XXXXXX")
  cat >"$tmp"
  mv "$tmp" "$FILE"
}

case "${1:-}" in
  list)
    read_all | jq .
    ;;
  add)
    [ "$#" -eq 5 ] || { echo "usage: parked.sh add <ticket> <ticket_updated_at> <notify_channel> <notify_ts>" >&2; exit 2; }
    # 読み取りか jq が失敗したまま書くと空のファイルで上書きして記録が消えるので、結果を受けてから書く
    updated=$(read_all | jq --arg t "$2" --arg u "$3" --arg c "$4" --arg ts "$5" \
      --arg now "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
      '.[$t] = {parked_at: $now, ticket_updated_at: $u,
                notify_channel: (if $c == "" then null else $c end), notify_ts: (if $ts == "" then null else $ts end)}')
    write_all <<<"$updated"
    echo "parked: $2"
    ;;
  changed)
    [ "$#" -eq 3 ] || { echo "usage: parked.sh changed <ticket> <current_updated_at>" >&2; exit 2; }
    recorded=$(read_all | jq -r --arg t "$2" '.[$t].ticket_updated_at // empty')
    [ -n "$recorded" ] || { echo "not parked: $2" >&2; exit 2; }
    if [ "$recorded" != "$3" ]; then
      echo "changed: $2（保留時 $recorded → 現在 $3）"
      exit 0
    fi
    echo "unchanged: $2"
    exit 1
    ;;
  remove)
    [ "$#" -eq 2 ] || { echo "usage: parked.sh remove <ticket>" >&2; exit 2; }
    updated=$(read_all | jq --arg t "$2" 'del(.[$t])')
    write_all <<<"$updated"
    echo "unparked: $2"
    ;;
  *)
    echo "usage: parked.sh list|add|changed|remove" >&2
    exit 2
    ;;
esac
