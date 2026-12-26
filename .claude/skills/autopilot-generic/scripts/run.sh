#!/usr/bin/env bash
# autopilot-generic を画面なしで 1 回実行する。launchd（schedule.sh が登録する）から呼ばれる。
# usage: run.sh
#
# - ログインシェル（/bin/zsh -l）の環境で動かす。launchd は PATH や ~/.zprofile のトークンを渡さないため
# - claude -p "/autopilot-generic" を $HOME で実行し、出力を $STATE/logs/<日時>.log に残す（直近 30 本だけ残す）
# - AUTOPILOT_TIMEOUT_SEC（既定 18000 = 5 時間）を超えたら止める。lock.sh の 6 時間より短くし、
#   止めたときは lock.sh release でロックを外す（止めた実行はロックを外せないため）
# - 終わったら $STATE/last_run.json に開始・終了・exit code・時間超過か・ログのパスを書く。次の実行の preflight.sh が読む
# - claude の起動自体に失敗した（非ゼロ終了・時間超過）ときは Slack に送る手段が無いので、macOS の通知を 1 つ出す
# - claude を起動する前に gate.sh check で、やることがあるかをシェルだけで決める。やることが無い回は claude を起動せず、
#   $STATE/last_skip.json に飛ばした時刻と理由を書き、$STATE/logs/skips.log に 1 行足して exit 0 で終わる（last_run.json は書き換えない）
# - gate.sh が飛ばすと決めた回は、probe.sh で通知先のチャンネルに新しい依頼があるかだけを確かめ、あれば claude を起動する
# - AUTOPILOT_CLAUDE_CMD を設定すると、claude の代わりにそのコマンドを bash -c で実行する（動作確認用）
#
# exit: claude の exit code（時間超過なら 124）
set -uo pipefail

if [ -z "${AUTOPILOT_IN_LOGIN_SHELL:-}" ]; then
  # shellcheck disable=SC2016  # $0 と $@ は zsh 側で展開させる
  exec /bin/zsh -lc 'AUTOPILOT_IN_LOGIN_SHELL=1 exec /bin/bash "$0" "$@"' "$0" "$@"
fi

HERE=$(cd "$(dirname "$0")" && pwd)
STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/autopilot-generic"
LOG_DIR="$STATE_DIR/logs"
LIMIT=${AUTOPILOT_TIMEOUT_SEC:-18000}
mkdir -p "$LOG_DIR"

cd "$HOME" || exit 1

# gate.sh は 0 で起動、1 で飛ばす。それ以外（gate.sh 自体の失敗）は起動する側に倒す
gate_out=$(bash "$HERE/gate.sh" check 2>&1)
gate_code=$?
gate_reason=$(tail -n 1 <<<"$gate_out")
if [ "$gate_code" -eq 1 ]; then
  probe_out=$(bash "$HERE/probe.sh" 2>&1)
  probe_code=$?
  probe_reason=$(tail -n 1 <<<"$probe_out")
  if [ "$probe_code" -eq 0 ]; then
    gate_code=0
    gate_reason="run: $probe_reason"
  else
    gate_reason="$gate_reason / $probe_reason"
  fi
fi
if [ "$gate_code" -eq 1 ]; then
  now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  skip_tmp=$(mktemp "$STATE_DIR/last_skip.json.XXXXXX")
  jq -n --arg at "$now" --arg r "$gate_reason" '{skipped_at: $at, reason: $r}' >"$skip_tmp" && mv "$skip_tmp" "$STATE_DIR/last_skip.json"
  echo "$now $gate_reason" >>"$LOG_DIR/skips.log"
  # 15 分ごとに 1 行増えるので、直近 500 行だけ残す
  tail -n 500 "$LOG_DIR/skips.log" >"$LOG_DIR/skips.log.tmp" && mv "$LOG_DIR/skips.log.tmp" "$LOG_DIR/skips.log"
  exit 0
fi

started=$(date -u +%Y-%m-%dT%H:%M:%SZ)
LOG="$LOG_DIR/$(date +%Y%m%d-%H%M%S)-$$.log"
TIMED_OUT_MARK=$(mktemp "$STATE_DIR/timed_out.XXXXXX")
rm -f "$TIMED_OUT_MARK"
echo "autopilot-generic: claude を起動する（${gate_reason}）" >"$LOG"

# macOS には timeout コマンドが無いことがあるので、バックグラウンドで動かし、見張りのプロセスで時間超過を止める
if [ -n "${AUTOPILOT_CLAUDE_CMD:-}" ]; then
  /bin/bash -c "$AUTOPILOT_CLAUDE_CMD" >>"$LOG" 2>&1 &
else
  claude -p "/autopilot-generic" >>"$LOG" 2>&1 &
fi
pid=$!
(
  sleep "$LIMIT"
  if kill -0 "$pid" 2>/dev/null; then
    : >"$TIMED_OUT_MARK"
    kill -TERM "$pid" 2>/dev/null
    sleep 30
    kill -KILL "$pid" 2>/dev/null
  fi
) 2>/dev/null &
watcher=$!

# 止めたプロセスについて bash が出す「Terminated」の行をログに混ぜない
{ wait "$pid"; } 2>/dev/null
code=$?
pkill -P "$watcher" 2>/dev/null
kill "$watcher" 2>/dev/null
{ wait "$watcher"; } 2>/dev/null

timed_out=false
if [ -e "$TIMED_OUT_MARK" ]; then
  timed_out=true
  code=124
  rm -f "$TIMED_OUT_MARK"
  bash "$HERE/lock.sh" release >/dev/null 2>&1
  echo "autopilot-generic: ${LIMIT} 秒を超えたので止めた" >>"$LOG"
fi

# 定期実行と手動実行の終了が重なっても互いの書きかけを置かないよう、一時ファイルは実行ごとに分ける
result_tmp=$(mktemp "$STATE_DIR/last_run.json.XXXXXX")
if jq -n --arg s "$started" --arg f "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --argjson c "$code" \
  --argjson t "$timed_out" --arg l "$LOG" \
  '{started_at: $s, finished_at: $f, exit_code: $c, timed_out: $t, log: $l}' >"$result_tmp"; then
  mv "$result_tmp" "$STATE_DIR/last_run.json"
else
  rm -f "$result_tmp"
fi

# 直近 30 本だけ残す（ファイル名が日時なので、名前の降順が新しい順）
find "$LOG_DIR" -maxdepth 1 -name '*.log' -type f | sort -r | tail -n +31 | while IFS= read -r old; do rm -f "$old"; done

if [ "$code" -ne 0 ]; then
  reason="exit code $code"
  [ "$timed_out" = true ] && reason="${LIMIT} 秒を超えたので止めた"
  osascript -e "display notification \"実行に失敗した（${reason}）。ログ: ${LOG}\" with title \"autopilot-generic\"" >/dev/null 2>&1 || true
fi

exit "$code"
