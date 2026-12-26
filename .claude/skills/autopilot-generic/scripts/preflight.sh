#!/usr/bin/env bash
# 巡回の前に、認証と手元の環境が揃っているかを確かめて JSON で stdout に返す。読み取りだけで、ログインなどはしない。
# トークンの実値は出力しない。
# usage: preflight.sh
#   AUTOPILOT_TOKEN_VARS（任意）: 動作確認に使うトークンの環境変数名を空白区切りで並べる。未設定なら tokens の ok は null
#
# 出力の形（項目ごとに ok と、ok が false のときに人が打つコマンド fix を持つ）:
#   {
#     "gh":         {"ok": true,  "fix": null},
#     "tokens":     {"ok": true,  "fix": null, "tokens": [{"name": "API_TOKEN_ADMIN", "set": true}]},
#                   設定されているかだけを見る。期限は見ない
#     "coderabbit": {"ok": true,  "fix": null},
#     "docker":     {"ok": null,  "fix": null},             CLI が無ければ null
#     "previous_run": {"ok": true, "finished_at": "...", "exit_code": 0, "timed_out": false, "log": "..."} | null
#   }
#   previous_run は run.sh が書いた直近の実行結果（run.sh 経由で一度も動いていなければ null）
#
# exit: 0（項目の成否は JSON で返す）
set -uo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
SHIP_DIR=${SHIP:-$(cd "$HERE/../.." && pwd)/ship-generic}
STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/autopilot-generic"

item() { # item <ok: true|false|null> <fix>
  jq -n --argjson ok "$1" --arg fix "$2" '{ok: $ok, fix: (if $ok == false then $fix else null end)}'
}

if gh auth status >/dev/null 2>&1; then gh=$(item true ""); else gh=$(item false "gh auth login"); fi

# 判定は ship-generic の check_tokens.sh（SET / unset だけを出す）に任せる
read -r -a token_vars <<<"${AUTOPILOT_TOKEN_VARS:-}"
if [ "${#token_vars[@]}" -eq 0 ]; then
  tokens=$(jq '. + {tokens: []}' <<<"$(item null "")")
else
  check_out=$(bash "$SHIP_DIR/scripts/check_tokens.sh" "${token_vars[@]}" 2>/dev/null || true)
  list='[]'
  for v in "${token_vars[@]}"; do
    set_flag=false
    grep -qx "$v: SET" <<<"$check_out" && set_flag=true
    list=$(jq --arg n "$v" --argjson set "$set_flag" '. + [{name: $n, set: $set}]' <<<"$list")
  done
  if jq -e 'all(.[]; .set)' <<<"$list" >/dev/null; then
    tokens=$(item true "")
  else
    tokens=$(item false "トークンを用意し、${SHIP_TOKEN_FILE:-~/.zprofile} で該当の環境変数を export する")
  fi
  tokens=$(jq --argjson t "$list" '. + {tokens: $t}' <<<"$tokens")
fi

if ! command -v coderabbit >/dev/null 2>&1; then
  coderabbit=$(item false "CodeRabbit CLI を公式の手順で入れ、coderabbit auth login")
elif coderabbit auth status >/dev/null 2>&1; then
  coderabbit=$(item true "")
else
  coderabbit=$(item false "coderabbit auth login")
fi

if ! command -v docker >/dev/null 2>&1; then
  docker=$(item null "")
elif docker info >/dev/null 2>&1; then
  docker=$(item true "")
else
  docker=$(item false "Docker を起動する（macOS なら open -a Docker）")
fi

if [ -s "$STATE_DIR/last_run.json" ]; then
  previous=$(jq '{ok: (.exit_code == 0), finished_at, exit_code, timed_out, log}' "$STATE_DIR/last_run.json" 2>/dev/null || echo null)
else
  previous=null
fi

jq -n --argjson gh "$gh" --argjson tokens "$tokens" \
  --argjson coderabbit "$coderabbit" --argjson docker "$docker" --argjson previous "$previous" \
  '{gh: $gh, tokens: $tokens, coderabbit: $coderabbit, docker: $docker, previous_run: $previous}'
