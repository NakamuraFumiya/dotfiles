#!/usr/bin/env bash
# autopilot-generic の実行が同時に 2 本走らないようにするロック。
# usage:
#   lock.sh acquire   ロックを取る。exit 0 取れた / 3 別の実行が進行中（何もせず終わる合図）
#   lock.sh release   ロックを外す（持っていなくても exit 0）
#   lock.sh held      ロックを持つ実行が進行中か（取り直せるほど古いロックは進行中に数えない）。exit 0 進行中 / 1 進行中でない
#
# ロックは ${XDG_STATE_HOME:-$HOME/.local/state}/autopilot-generic/run.lock ディレクトリ。
# mkdir は「無ければ作る」を 1 回の操作で行い、2 本が同時に取りに来ても片方しか成功しないので、ファイルの有無を見てから作る方式は採らない。
set -euo pipefail

STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/autopilot-generic"
LOCK="$STATE_DIR/run.lock"
# 実行が途中で落ちてロックが外れなかったときに、次の実行が永久に止まらないようにする上限。
# autopilot-generic の 1 回の実行は、CodeRabbit の回数の上限で待つ時間を含めても数時間で終わる想定なので、それより十分長くとる
STALE_SEC=$((6 * 60 * 60))

case "${1:-}" in
  acquire)
    mkdir -p "$STATE_DIR"
    if mkdir "$LOCK" 2>/dev/null; then
      date -u +%Y-%m-%dT%H:%M:%SZ >"$LOCK/started_at"
      echo "acquired: $LOCK"
      exit 0
    fi
    started=$(cat "$LOCK/started_at" 2>/dev/null || echo unknown)
    age=$(($(date +%s) - $(stat -f %m "$LOCK" 2>/dev/null || stat -c %Y "$LOCK")))
    if [ "$age" -ge "$STALE_SEC" ]; then
      rm -rf "$LOCK"
      mkdir "$LOCK"
      date -u +%Y-%m-%dT%H:%M:%SZ >"$LOCK/started_at"
      echo "acquired: ${LOCK}（${started} に取られたまま ${age} 秒たっていたロックを外して取り直した）"
      exit 0
    fi
    echo "busy: 別の実行が進行中（${started} 開始）" >&2
    exit 3
    ;;
  held)
    [ -d "$LOCK" ] || exit 1
    age=$(($(date +%s) - $(stat -f %m "$LOCK" 2>/dev/null || stat -c %Y "$LOCK")))
    [ "$age" -lt "$STALE_SEC" ] || exit 1
    echo "held: $(cat "$LOCK/started_at" 2>/dev/null || echo unknown) 開始"
    exit 0
    ;;
  release)
    rm -rf "$LOCK"
    echo "released: $LOCK"
    ;;
  *)
    echo "usage: lock.sh acquire|release|held" >&2
    exit 2
    ;;
esac
