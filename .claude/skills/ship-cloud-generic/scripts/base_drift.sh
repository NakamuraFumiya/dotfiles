#!/usr/bin/env bash
# ブランチの base が分岐後に進んでいないか、進んだぶんが自分の変更と同じファイルに触れていないかを調べる。
# usage: base_drift.sh <worktree> [base-branch]
#   base-branch 省略時は PR の base（REST で取得）、取れなければ SHIP_BASE、リモートの既定ブランチ、main の順
#
# exit 0 = base は進んでいない / 3 = 進んだが変更ファイルの重なり無し / 4 = 重なりあり（着手前に要判断）
# 4 は「同じ画面・同じファイルを base 側でも直している」状態で、そのまま実装を積むと
# 方針が二重になり、後でどちらかを丸ごと取り下げることになる。
set -euo pipefail

WT=${1:?usage: base_drift.sh <worktree> [base-branch]}
BASE=${2:-}

HERE=$(cd "$(dirname "$0")" && pwd)

cd "$WT"
BRANCH=$(git rev-parse --abbrev-ref HEAD)

if [ -z "$BASE" ]; then
  BASE=$(bash "$HERE/pr_view.sh" "" .baseRefName 2>/dev/null || true)
  BASE=${BASE:-${SHIP_BASE:-}}
fi
# 手元の origin/HEAD は clone した時点の値のままなので、先にリモートへ既定ブランチを聞く
if [ -z "$BASE" ]; then
  BASE=$(git ls-remote --symref origin HEAD 2>/dev/null | sed -n 's#^ref: refs/heads/\(.*\)[[:space:]]HEAD$#\1#p' | head -1 || true)
fi
if [ -z "$BASE" ]; then
  BASE=$(git symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null || true)
  BASE=${BASE#origin/}
  BASE=${BASE:-main}
fi

git fetch -q origin "$BASE"
MB=$(git merge-base HEAD FETCH_HEAD)

if [ "$MB" = "$(git rev-parse FETCH_HEAD)" ]; then
  echo "base=$BASE 進行なし（分岐点が base の先端）"
  exit 0
fi

echo "base=$BASE branch=$BRANCH"
echo
echo "## base 側だけにあるコミット"
git log --format='%h %ad %s' --date=short "$MB"..FETCH_HEAD

MINE=$(mktemp)
THEIRS=$(mktemp)
trap 'rm -f "$MINE" "$THEIRS"' EXIT
git diff --name-only "$MB" HEAD | sort >"$MINE"
git diff --name-only "$MB" FETCH_HEAD | sort >"$THEIRS"
OVERLAP=$(comm -12 "$MINE" "$THEIRS")

if [ -z "$OVERLAP" ]; then
  echo
  echo "変更ファイルの重なり: なし（取り込みは機械的に済む見込み）"
  exit 3
fi

echo
echo "## 変更ファイルの重なり（base 側でも触られている）"
echo "$OVERLAP"
echo
echo "着手・再開の前に、重なったファイルで base 側が何をしたかを読み、方針が二重になっていないか判断すること。"
exit 4
