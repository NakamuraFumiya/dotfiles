#!/usr/bin/env bash
# autopilot-generic の定期実行を launchd に登録・解除する（macOS）。
# usage:
#   schedule.sh plist       登録する plist を stdout に出す（登録はしない）
#   schedule.sh install     ~/Library/LaunchAgents/dev.autopilot-generic.run.plist を書き、launchctl bootstrap する
#   schedule.sh uninstall   launchctl bootout し、plist を消す
#   schedule.sh status      登録されているかと、直近の実行結果（last_run.json）を出す
#
# 実行時刻は AUTOPILOT_SCHEDULE（既定 "every:15m"）。install のときの値で plist に書き込むので、変えたら install し直す。
#   every:Nm           毎日（土日・夜間を含む）、N 分ごと（毎時 0 分から）に起動する。N は 60 を割り切る数（5・10・15・20・30・60 など）
#   hourly:MM          毎日、毎時 MM 分に起動する。"hourly" だけなら 00 分
#   9:00,13:00 の形    平日（月〜金）の、書いた時刻にだけ起動する
# 起動しても、やることが無い回は run.sh が claude を起動せずに終える（gate.sh）。
# Mac がスリープ中の時刻は実行されない（launchd は起きたときに 1 回だけ追いかけて実行することがある）。
set -euo pipefail

LABEL=dev.autopilot-generic.run
HERE=$(cd "$(dirname "$0")" && pwd)
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/autopilot-generic"
DOMAIN="gui/$(id -u)"

xml_escape() { sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'; }

SCHEDULE=${AUTOPILOT_SCHEDULE:-every:15m}

describe() {
  if [[ "$SCHEDULE" =~ ^every:([0-9]+)m$ ]]; then
    echo "毎日、${BASH_REMATCH[1]} 分ごと"
  elif [[ "$SCHEDULE" =~ ^hourly(:([0-9]{2}))?$ ]]; then
    echo "毎日、毎時 ${BASH_REMATCH[2]:-00} 分"
  else
    echo "${SCHEDULE}、平日"
  fi
}

intervals() {
  local t h m day times
  # Weekday と Hour を書かず Minute だけを書くと、launchd は毎日毎時その分に起動する
  if [[ "$SCHEDULE" =~ ^every:([0-9]+)m$ ]]; then
    local n=$((10#${BASH_REMATCH[1]}))
    if [ "$n" -lt 1 ] || [ "$n" -gt 60 ] || [ $((60 % n)) -ne 0 ]; then
      echo "AUTOPILOT_SCHEDULE の間隔が不正: ${SCHEDULE}（60 を割り切る分。例: every:15m）" >&2
      exit 2
    fi
    for ((m = 0; m < 60; m += n)); do
      printf '    <dict><key>Minute</key><integer>%d</integer></dict>\n' "$m"
    done
    return
  fi
  if [[ "$SCHEDULE" =~ ^hourly(:([0-9]{2}))?$ ]]; then
    m=$((10#${BASH_REMATCH[2]:-00}))
    if [ "$m" -gt 59 ]; then
      echo "AUTOPILOT_SCHEDULE の分が不正: ${SCHEDULE}（例: hourly:05）" >&2
      exit 2
    fi
    printf '    <dict><key>Minute</key><integer>%d</integer></dict>\n' "$m"
    return
  fi
  IFS=',' read -r -a times <<<"$SCHEDULE"
  for t in "${times[@]}"; do
    t=${t// /}
    if ! [[ "$t" =~ ^([0-9]{1,2}):([0-9]{2})$ ]] || [ "${BASH_REMATCH[1]#0}" -gt 23 ] 2>/dev/null || [ "${BASH_REMATCH[2]#0}" -gt 59 ] 2>/dev/null; then
      echo "AUTOPILOT_SCHEDULE の形式が不正: ${t}（例: every:15m / hourly:00 / 9:00,13:00）" >&2
      exit 2
    fi
    h=$((10#${BASH_REMATCH[1]}))
    m=$((10#${BASH_REMATCH[2]}))
    for day in 1 2 3 4 5; do
      printf '    <dict><key>Weekday</key><integer>%d</integer><key>Hour</key><integer>%d</integer><key>Minute</key><integer>%d</integer></dict>\n' "$day" "$h" "$m"
    done
  done
}

plist() {
  local run_sh log iv
  iv=$(intervals) || exit 2
  run_sh=$(printf '%s' "$HERE/run.sh" | xml_escape)
  log=$(printf '%s' "$STATE_DIR/logs/launchd.log" | xml_escape)
  cat <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>/bin/bash</string>
    <string>$run_sh</string>
  </array>
  <key>StartCalendarInterval</key>
  <array>
$iv
  </array>
  <key>StandardOutPath</key><string>$log</string>
  <key>StandardErrorPath</key><string>$log</string>
</dict>
</plist>
PLIST
}

case "${1:-}" in
  plist)
    plist
    ;;
  install)
    mkdir -p "$(dirname "$PLIST")" "$STATE_DIR/logs"
    tmp=$(mktemp)
    plist >"$tmp"
    plutil -lint "$tmp" >/dev/null
    # 登録済みなら一度外す（同じラベルを bootstrap し直すと失敗するため）
    launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null || true
    mv "$tmp" "$PLIST"
    launchctl bootstrap "$DOMAIN" "$PLIST"
    echo "installed: ${PLIST}（$(describe)）"
    ;;
  uninstall)
    launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null || true
    rm -f "$PLIST"
    echo "uninstalled: $LABEL"
    ;;
  status)
    if launchctl print "$DOMAIN/$LABEL" >/dev/null 2>&1; then
      echo "loaded: ${LABEL}（${PLIST}）"
    else
      echo "not loaded: $LABEL"
    fi
    if [ -s "$STATE_DIR/last_skip.json" ]; then
      echo "last skip（claude を起動せずに終えた最後の回）:"
      jq . "$STATE_DIR/last_skip.json"
    else
      echo "last skip: なし"
    fi
    if [ -s "$STATE_DIR/last_run.json" ]; then
      echo "last run（claude を起動した最後の回）:"
      jq . "$STATE_DIR/last_run.json"
    else
      echo "last run: なし"
    fi
    ;;
  *)
    echo "usage: schedule.sh plist|install|uninstall|status" >&2
    exit 2
    ;;
esac
