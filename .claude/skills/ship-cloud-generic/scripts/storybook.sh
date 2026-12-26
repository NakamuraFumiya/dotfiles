#!/usr/bin/env bash
# 対象 worktree の Storybook を、他 worktree の居座りプロセスと取り違えずに扱う。
# usage:
#   storybook.sh start <worktree>        空きポートで起動し、READY 後に PORT=<n> を stdout に返す
#   storybook.sh check <port> <worktree> そのポートを持つプロセスの cwd が worktree と一致するか（計測前に必須）
#   storybook.sh stop  <port>            そのポートのプロセスを止める
#   storybook.sh stale                   cwd が消えた Storybook（削除済み worktree の残骸）を一覧する
#
# 計測を別 worktree の古いコードに対して行う事故を防ぐのが目的。ポートは使い回されるので、
# 「繋がった＝自分のコード」は成り立たない。
set -euo pipefail

# 探索するポート帯。既定の 6006 付近は他 worktree が居座りやすいので外す
PORT_MIN=6100
PORT_MAX=6199
READY_TIMEOUT_SEC=240

port_pid() { lsof -nP -iTCP:"$1" -sTCP:LISTEN -t 2>/dev/null | head -1; }

port_cwd() {
  local pid
  pid=$(port_pid "$1") || return 1
  [ -n "$pid" ] || return 1
  lsof -a -p "$pid" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p' | head -1
}

# Storybook のプロセスだけを対象にする（無関係な node を落とさない）
storybook_pids() {
  pgrep -f 'node_modules/storybook/bin' 2>/dev/null || true
}

abs_path() { cd "$1" && pwd -P; }

cmd_start() {
  local wt
  wt=$(abs_path "${1:?usage: storybook.sh start <worktree>}")
  [ -d "$wt/node_modules/storybook" ] || {
    echo "refuse: $wt に storybook が入っていない（yarn install 済みか確認する）" >&2
    exit 1
  }

  # 同じ worktree の古いインスタンスは、これから起動するものと区別がつかないので先に落とす
  local pid pcwd
  for pid in $(storybook_pids); do
    pcwd=$(lsof -a -p "$pid" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p' | head -1)
    if [ "$pcwd" = "$wt" ]; then
      echo "note: 同じ worktree の Storybook (pid $pid) を停止する" >&2
      kill "$pid" 2>/dev/null || true
    fi
  done

  local port=""
  local p
  for ((p = PORT_MIN; p <= PORT_MAX; p++)); do
    if [ -z "$(port_pid "$p")" ]; then
      port=$p
      break
    fi
  done
  [ -n "$port" ] || {
    echo "refuse: $PORT_MIN-$PORT_MAX に空きポートが無い（storybook.sh stale で残骸を確認する）" >&2
    exit 1
  }

  local log="${TMPDIR:-/tmp}/ship-storybook-${port}.log"
  # --ci: ポート衝突時に対話プロンプトへ落ちず失敗させる（別ポートへ黙って逃げると計測先がずれる）
  (cd "$wt" && exec nohup yarn storybook --port "$port" --ci >"$log" 2>&1) >/dev/null 2>&1 &

  # 接続は受けるが応答を返さない状態でも待ちが伸びないよう、1 回の確認にも上限を付け、全体は経過時間で打ち切る
  local deadline=$((SECONDS + READY_TIMEOUT_SEC))
  while [ "$SECONDS" -lt "$deadline" ]; do
    # 状態コードだけで判断しない。200 のヘッダが届いても、本文が時間内に終わらなければ curl は失敗で終わる
    local code
    if code=$(curl -s --connect-timeout 2 --max-time 5 -o /dev/null -w '%{http_code}' "http://127.0.0.1:$port/index.json") && [ "$code" = "200" ]; then
      # 起動待ちの間に他プロセスがそのポートを取っていないか、ここで確定させる
      if [ "$(port_cwd "$port" || true)" != "$wt" ]; then
        echo "refuse: :$port を握っているのは $wt ではない（$(port_cwd "$port" || echo 不明)）" >&2
        exit 1
      fi
      echo "PORT=$port"
      echo "LOG=$log" >&2
      exit 0
    fi
    sleep 3
  done

  echo "refuse: ${READY_TIMEOUT_SEC}s 以内に :$port が応答しなかった（ログ: ${log}）" >&2
  exit 1
}

cmd_check() {
  local port wt actual
  port=${1:?usage: storybook.sh check <port> <worktree>}
  wt=$(abs_path "${2:?usage: storybook.sh check <port> <worktree>}")
  actual=$(port_cwd "$port" || true)
  if [ -z "$actual" ]; then
    echo "refuse: :$port で待ち受けているプロセスが無い" >&2
    exit 1
  fi
  if [ "$actual" != "$wt" ]; then
    echo "refuse: :$port は $actual のコードを配信している（期待: ${wt}）" >&2
    exit 1
  fi
  # cwd 一致でも、起動が古いインスタンスは取り込み直後の変更を拾い切れていないことがある。
  # 起動時刻を添えて、掴んだものが今回起動したものか判断できるようにする
  echo "OK: :$port = $wt (起動: $(ps -o lstart= -p "$(port_pid "$port")" | sed 's/  */ /g'))"
}

cmd_stop() {
  local port pid
  port=${1:?usage: storybook.sh stop <port>}
  pid=$(port_pid "$port" || true)
  [ -n "$pid" ] || {
    echo "note: :$port は既に空いている"
    exit 0
  }
  kill "$pid" 2>/dev/null || true
  echo "stopped: :$port (pid $pid)"
}

cmd_stale() {
  local pid pcwd port found=0
  for pid in $(storybook_pids); do
    pcwd=$(lsof -a -p "$pid" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p' | head -1)
    [ -d "${pcwd:-/}" ] && continue
    port=$(lsof -nP -iTCP -sTCP:LISTEN -a -p "$pid" 2>/dev/null | awk 'NR>1 {sub(/.*:/, "", $9); print $9}' | sort -u | tr '\n' ' ')
    echo "$pid | port ${port:-不明} | cwd 削除済み: ${pcwd:-不明}"
    found=$((found + 1))
  done
  [ "$found" -gt 0 ] || echo "残骸なし"
}

case "${1:-}" in
  start) shift && cmd_start "$@" ;;
  check) shift && cmd_check "$@" ;;
  stop) shift && cmd_stop "$@" ;;
  stale) shift && cmd_stale "$@" ;;
  *)
    echo "usage: storybook.sh {start <worktree>|check <port> <worktree>|stop <port>|stale}" >&2
    exit 1
    ;;
esac
