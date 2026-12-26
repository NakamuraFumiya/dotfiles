#!/usr/bin/env bash
# 今いるリポジトリの owner/repo を出す（gh repo view の代わり。クラウドのセッションでは gh repo view が 403 になる）。
# usage: repo.sh [--name]
#   --name: owner を除いたリポジトリ名だけを出す（PR のタイトルの [<リポジトリ名>] に使う）
# exit: 0 成功 / 2 owner/repo を決められない
set -euo pipefail
# shellcheck source=/dev/null
. "$(dirname "$0")/lib.sh"

R=$(ship_repo)
if [ "${1:-}" = "--name" ]; then
  printf '%s\n' "${R#*/}"
else
  printf '%s\n' "$R"
fi
