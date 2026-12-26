#!/usr/bin/env bash
# 報告を通知先に送るかを、前回送った（または送らないと決めた）報告と比べて決める。
# 前回の報告は ${XDG_STATE_HOME:-$HOME/.local/state}/autopilot-generic/last_report.json に持つ。
#
# 報告の形（見出しごとに、項目を見分けるキーの配列。キーは見出しの中で項目を 1 つに決め、時刻や件数を含めない）:
#   {
#     "todo":      ["review_stuck https://github.com/.../pull/1", "question PROJ-123"],   してほしいこと（「<種類> <対象>」）
#     "mergeable": ["https://github.com/.../pull/2", "parent:PROJ-100"]             マージできる PR（親の単位は "parent:<ID>"）
#   }
#
# usage:
#   report_state.sh check <報告の JSON ファイル>   送るかを判定し、JSON で stdout に出す（状態は書き換えない）
#                                                  exit 0 送る / 1 送らない
#     出力: {"send": true, "new": {"todo": [...], "mergeable": [...]}, "kept": {"todo": [...], "mergeable": [...]}}
#           new は前回の報告に無かったキー、kept は前回からあるキー（見出しごと）
#   report_state.sh save <報告の JSON ファイル>    この報告を「前回の報告」として記録する
#
# 送るのは、todo か mergeable に前回の報告に無かったキーがあるときだけ。人がすることも、新しくマージできる PR も
# 増えていない回に送ると、読む価値の無い通知が届き続けて、報告が読まれなくなるため。
# 項目が消えた（片付いた）だけの回は送らない。
set -euo pipefail

STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/autopilot-generic"
FILE="$STATE_DIR/last_report.json"
SECTIONS='["todo","mergeable"]'

previous() {
  if [ -s "$FILE" ]; then cat "$FILE"; else echo '{}'; fi
}

case "${1:-}" in
  check)
    [ "$#" -eq 2 ] || { echo "usage: report_state.sh check <報告の JSON ファイル>" >&2; exit 2; }
    result=$(jq --argjson prev "$(previous)" --argjson sections "$SECTIONS" '
      . as $cur
      | {
          new: ([$sections[] as $s | {($s): (($cur[$s] // []) - ($prev[$s] // []))}] | add),
          kept: ([$sections[] as $s | {($s): [($cur[$s] // [])[] | select(. as $k | ($prev[$s] // []) | index($k))]}] | add)
        }
      | .send = ([.new[] | length] | add > 0)
      | {send, new, kept}' "$2")
    echo "$result"
    [ "$(jq -r .send <<<"$result")" = true ]
    ;;
  save)
    [ "$#" -eq 2 ] || { echo "usage: report_state.sh save <報告の JSON ファイル>" >&2; exit 2; }
    # 壊れた JSON を記録すると次の check が毎回失敗するので、読めることを確かめてから置き換える
    jq -e 'type == "object"' "$2" >/dev/null
    mkdir -p "$STATE_DIR"
    tmp=$(mktemp "$STATE_DIR/last_report.json.XXXXXX")
    jq . "$2" >"$tmp"
    mv "$tmp" "$FILE"
    echo "saved: $FILE"
    ;;
  *)
    echo "usage: report_state.sh check|save <報告の JSON ファイル>" >&2
    exit 2
    ;;
esac
