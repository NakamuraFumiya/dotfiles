#!/usr/bin/env bash
# 引数で渡した環境変数（API 検証用のトークンなど）が使えるかを SET / unset でだけ報告する。
# 実値は構造的に出力しない（トークン漏洩防止）。
# env を優先する: 既に export 済み（direnv / .bashrc / .zshenv 等）ならファイルを読まない。
# 足りないときだけ ${SHIP_TOKEN_FILE:-~/.zprofile} を source して再判定する。
#
# usage: check_tokens.sh <VAR_NAME> [<VAR_NAME>...]
#   例: check_tokens.sh API_TOKEN_ADMIN API_TOKEN_USER
#
# exit: 0 すべて SET / 3 unset あり / 2 引数の不備
set -u

if [ "$#" -eq 0 ]; then
  echo "usage: check_tokens.sh <VAR_NAME> [<VAR_NAME>...]" >&2
  exit 2
fi

# 間接参照 ${!v} に渡す名前なので、変数名として正しい形だけを受け付ける
for v in "$@"; do
  if ! [[ "$v" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
    echo "refuse: 環境変数名の形式が不正: $v" >&2
    exit 2
  fi
done

for v in "$@"; do
  if [ -z "${!v:-}" ]; then
    # stdout も破棄する（トークンファイル内の echo がトークンを含んでいても漏れないように）
    # shellcheck source=/dev/null
    source "${SHIP_TOKEN_FILE:-$HOME/.zprofile}" >/dev/null 2>&1 || true
    break
  fi
done

missing=0
for v in "$@"; do
  if [ -n "${!v:-}" ]; then
    echo "$v: SET"
  else
    echo "$v: unset"
    missing=1
  fi
done

[ "$missing" -eq 0 ] || exit 3
