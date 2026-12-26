#!/usr/bin/env bash
# autopilot-generic に登録した親 issue を ${XDG_STATE_HOME:-$HOME/.local/state}/autopilot-generic/parents.json に記録する。
# 中身は親の ID をキーにしたオブジェクト:
#   {"PROJ-100": {"added_at": "2026-12-26T00:00:00Z"}}
#
# usage:
#   parents.sh add <親の ID>      登録する（登録済みなら added_at を変えずに終わる）
#   parents.sh remove <親の ID>   登録から外す（登録されていなくても exit 0）
#   parents.sh list               登録の全件を JSON で出す（ファイルが無ければ {}）
#
# Linear には問い合わせない。ID が実在するかは、巡回のときに Linear から読んで確かめる。
set -euo pipefail

STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/autopilot-generic"
FILE="$STATE_DIR/parents.json"

read_all() {
  if [ -s "$FILE" ]; then cat "$FILE"; else echo '{}'; fi
}

# 書きかけのファイルを別の読み手に見せないよう、一時ファイルに書いてから置き換える
write_all() {
  local tmp
  mkdir -p "$STATE_DIR"
  tmp=$(mktemp "$STATE_DIR/parents.json.XXXXXX")
  cat >"$tmp"
  mv "$tmp" "$FILE"
}

# 小文字で渡されても、ブランチ名や Linear の表示と同じ大文字の形で持つ。同じ親が 2 つの形で登録されないようにするため
normalize_id() {
  local id
  id=$(tr '[:lower:]' '[:upper:]' <<<"$1")
  if ! [[ "$id" =~ ^[A-Z][A-Z0-9]*-[0-9]+$ ]]; then
    echo "チケット ID の形式が不正: $1（例: PROJ-100）" >&2
    exit 2
  fi
  echo "$id"
}

case "${1:-}" in
  add)
    [ "$#" -eq 2 ] || { echo "usage: parents.sh add <親の ID>" >&2; exit 2; }
    id=$(normalize_id "$2")
    # 読み取りか jq が失敗したまま書くと空のファイルで上書きして登録が消えるので、結果を受けてから書く
    updated=$(read_all | jq --arg id "$id" --arg now "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
      'if has($id) then . else .[$id] = {added_at: $now} end')
    write_all <<<"$updated"
    echo "added: $id"
    ;;
  remove)
    [ "$#" -eq 2 ] || { echo "usage: parents.sh remove <親の ID>" >&2; exit 2; }
    id=$(normalize_id "$2")
    updated=$(read_all | jq --arg id "$id" 'del(.[$id])')
    write_all <<<"$updated"
    echo "removed: $id"
    ;;
  list)
    read_all | jq .
    ;;
  *)
    echo "usage: parents.sh add|remove|list" >&2
    exit 2
    ;;
esac
