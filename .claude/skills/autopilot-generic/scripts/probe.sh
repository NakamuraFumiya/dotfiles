#!/usr/bin/env bash
# 通知先のチャンネルに新しい依頼があるかだけを、安いモデルの claude で確かめる。run.sh が、gate.sh が飛ばすと決めた回に呼ぶ。
# Slack はシェルから読めないので claude の起動が要るが、巡回の本体を毎回起動すると費用がかさむため、
# 読むのはチャンネルの新しい投稿だけにし、依頼かどうかの絞り込み（送り手・autopilot 自身の投稿・読み終えた位置）は requests.sh が行う。
#
# usage: probe.sh
# exit: 0 依頼がある（巡回の本体を起動する）/ 1 依頼が無い・確かめる回でない / 4 確かめられなかった
#       どの場合も、理由を 1 行で stdout の最後に出す
#
# - AUTOPILOT_SLACK_CHANNEL が無い（通知先が自分宛て DM）ときは確かめない。references/requests.md の「DM では読まない」
# - 前回確かめてから AUTOPILOT_REQUEST_CHECK_MIN 分（既定 15）たっていなければ確かめない
# - 別の実行がロックを持っていれば確かめない。持っていなければ、確かめる間だけロックを取る（requests.json の書き込みが重ならないように）
# - モデルは AUTOPILOT_PROBE_MODEL（既定 haiku）。Slack の MCP のサーバー名は AUTOPILOT_SLACK_MCP（既定 claude_ai_Slack）
# - 読み込む MCP のツールを Slack だけにする。ほかの MCP のツールの定義を読み込むと、それだけで 1 回数十万トークンになるため。
#   ほかのサーバーの名前は `claude mcp list` から作り、$STATE/probe_deny.txt に 1 日持つ
# - AUTOPILOT_PROBE_CMD を設定すると、claude の代わりにそのコマンドを bash -c で実行し、その出力を claude -p --output-format json の
#   出力として読む（動作確認用）。コマンドには、読み始める ts を環境変数 AUTOPILOT_PROBE_OLDEST で渡す
set -uo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/autopilot-generic"
CHANNEL=${AUTOPILOT_SLACK_CHANNEL:-}
MODEL=${AUTOPILOT_PROBE_MODEL:-haiku}
SLACK_MCP=${AUTOPILOT_SLACK_MCP:-claude_ai_Slack}
DENY_FILE="$STATE_DIR/probe_deny.txt"
mkdir -p "$STATE_DIR"

if [ -z "$CHANNEL" ]; then
  echo "probe: 通知先がチャンネルでないので依頼を読まない"
  exit 1
fi
if ! bash "$HERE/requests.sh" due; then
  echo "probe: 前回の確認から ${AUTOPILOT_REQUEST_CHECK_MIN:-15} 分たっていない"
  exit 1
fi
if ! bash "$HERE/lock.sh" acquire >/dev/null 2>&1; then
  echo "probe: 別の実行が進行中"
  exit 1
fi
trap 'bash "$HERE/lock.sh" release >/dev/null 2>&1' EXIT

deny_list() { # Slack 以外の MCP のサーバーを、claude のツール名の接頭辞（mcp__<名前>）にして 1 行ずつ出す
  if [ -s "$DENY_FILE" ] && [ $(($(date +%s) - $(stat -f %m "$DENY_FILE" 2>/dev/null || stat -c %Y "$DENY_FILE"))) -lt 86400 ]; then
    cat "$DENY_FILE"
    return
  fi
  # 「<名前>: <接続先> - <状態>」の行の名前を、claude がツール名に使う形（英数字・_・- 以外を _ にし、続く _ を 1 つにまとめる）にする
  claude mcp list 2>/dev/null \
    | sed -n 's/^\(.*\): .* - .*$/\1/p' \
    | sed -E 's/[^A-Za-z0-9_-]+/_/g; s/_+/_/g; s/^_//; s/_$//' \
    | grep -vx "$SLACK_MCP" | sed 's/^/mcp__/' >"$DENY_FILE.tmp" && mv "$DENY_FILE.tmp" "$DENY_FILE"
  cat "$DENY_FILE" 2>/dev/null
}

oldest=$(bash "$HERE/requests.sh" cursor)
read_tool="mcp__${SLACK_MCP}__slack_read_channel"
schema='{"type":"object","properties":{"ok":{"type":"boolean"},"messages":{"type":"array","items":{"type":"object","properties":{"ts":{"type":"string"},"user":{"type":"string"},"thread_ts":{"type":"string"},"text":{"type":"string"}},"required":["ts","user","text"]}}},"required":["ok","messages"]}'
prompt="${read_tool} を channel_id=${CHANNEL}, oldest=${oldest}, limit=100 で 1 回だけ呼ぶ。返ったメッセージを、本文を変えずに messages に入れる（ts は Message TS、user はユーザー ID、スレッドの返信なら thread_ts に親の ts）。読めたら ok を true、ツールが失敗したら ok を false にする。ほかのツールは使わない。"

if [ -n "${AUTOPILOT_PROBE_CMD:-}" ]; then
  out=$(AUTOPILOT_PROBE_OLDEST="$oldest" /bin/bash -c "$AUTOPILOT_PROBE_CMD")
else
  # shellcheck disable=SC2046  # サーバーごとに別の引数にする
  out=$(cd "$STATE_DIR" && claude -p --model "$MODEL" --tools "" \
    --allowedTools "$read_tool" \
    --disallowedTools $(deny_list) "mcp__${SLACK_MCP}__slack_send_message" "mcp__${SLACK_MCP}__slack_send_message_draft" "mcp__${SLACK_MCP}__slack_schedule_message" \
    --permission-mode dontAsk --disable-slash-commands --no-session-persistence \
    --max-budget-usd 0.1 --json-schema "$schema" --output-format json "$prompt" 2>/dev/null)
fi
cost=$(jq -r '.total_cost_usd // empty' <<<"$out" 2>/dev/null)
messages=$(jq -c 'if .structured_output.ok == true then .structured_output.messages else empty end' <<<"$out" 2>/dev/null)
if [ -z "$messages" ]; then
  echo "probe: 通知先のチャンネルを読めなかった${cost:+（\$${cost}）}"
  exit 4
fi

tmp=$(mktemp "$STATE_DIR/probe.XXXXXX")
echo "$messages" >"$tmp"
found=$(bash "$HERE/requests.sh" candidates "$tmp")
code=$?
bash "$HERE/requests.sh" checked
if [ "$code" -ne 0 ]; then
  # 依頼が無ければ読んだ位置まで進める。依頼があれば進めず、巡回の本体がもう一度読んで take する
  max=$(jq -r 'map(.ts) | max // empty' "$tmp")
  [ -n "$max" ] && bash "$HERE/requests.sh" seen "$max" >/dev/null
fi
rm -f "$tmp"
if [ "$code" -eq 0 ]; then
  echo "probe: 依頼が $(jq length <<<"$found") 件ある${cost:+（\$${cost}）}"
  exit 0
fi
echo "probe: 依頼は無い${cost:+（\$${cost}）}"
exit 1
