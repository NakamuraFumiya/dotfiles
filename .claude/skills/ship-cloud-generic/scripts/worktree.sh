#!/usr/bin/env bash
# チケット単位の worktree を冪等に用意し、そのパスを stdout に返す。
# usage: worktree.sh <TICKET> <branch-summary>
#   例: worktree.sh PROJ-123 add-settings-page
# カレントディレクトリが worktree でもメイン作業ツリーを特定して動く。
set -euo pipefail

TICKET=${1:?usage: worktree.sh <TICKET> <branch-summary>}
SUMMARY=${2:?usage: worktree.sh <TICKET> <branch-summary>}

# パス・ref にそのまま埋め込む値なので、形式を先に検証する（../ 等の混入を拒否）
if ! [[ "$TICKET" =~ ^[A-Za-z][A-Za-z0-9]*-[0-9]+$ ]]; then
  echo "refuse: チケット ID の形式が不正: ${TICKET}（例: PROJ-123）" >&2
  exit 1
fi
if ! [[ "$SUMMARY" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
  echo "refuse: summary の形式が不正: ${SUMMARY}（英数字・ハイフン等のみ）" >&2
  exit 1
fi

MAIN=$(git worktree list --porcelain | awk '/^worktree /{print $2; exit}')
WT="${MAIN}-worktrees/${TICKET}"
BR="${TICKET}/${SUMMARY}"
git check-ref-format --branch "$BR" >/dev/null

# 既存 worktree の再利用は fetch より先に判定する（ネットワーク断でも再利用は成立させる）。
# ただしディレクトリの存在だけでは信用せず、worktree 登録済みかつ $BR を指すことを確認する
# （別ブランチの worktree を掴むと、以降の commit/push が別チケットに乗る）。
if [ -e "$WT" ]; then
  REGISTERED=$(git -C "$MAIN" worktree list --porcelain \
    | awk -v wt="$WT" '$0 == "worktree " wt {found=1; next} found && /^worktree /{exit} found && /^branch /{print $2; exit}')
  if [ "${REGISTERED:-}" != "refs/heads/$BR" ]; then
    echo "refuse: $WT は worktree 未登録か別ブランチ（${REGISTERED:-登録なし}）を指している" >&2
    exit 1
  fi
  echo "$WT"
  exit 0
fi

# 起点は SHIP_BASE、無ければリモートの既定ブランチ（main とは限らない）、それも分からなければ main。
# 手元の origin/HEAD は clone した時点の値のままなので（リモートが既定ブランチを変えても追従しない）、
# 先にリモートへ聞き、聞けないときだけ手元の値を使う
BASE=${SHIP_BASE:-}
if [ -z "$BASE" ]; then
  BASE=$(git -C "$MAIN" ls-remote --symref origin HEAD 2>/dev/null | sed -n 's#^ref: refs/heads/\(.*\)[[:space:]]HEAD$#\1#p' | head -1 || true)
fi
if [ -z "$BASE" ]; then
  BASE=$(git -C "$MAIN" symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null || true)
  BASE=${BASE#origin/}
  BASE=${BASE:-main}
fi
# 取得先を明示する。--single-branch の clone では、既定の refspec に無いブランチを fetch しても
# origin/$BASE が作られず、下の worktree add が参照できない
git -C "$MAIN" fetch -q origin "+refs/heads/$BASE:refs/remotes/origin/$BASE"

if git -C "$MAIN" show-ref --verify --quiet "refs/heads/$BR"; then
  # ローカルブランチ既存 → checkout のみ（-b を付けると衝突する）
  git -C "$MAIN" worktree add "$WT" "$BR" >&2
elif git -C "$MAIN" ls-remote --exit-code --heads origin "$BR" >/dev/null 2>&1; then
  # リモートにだけ存在（別マシン・worktree 削除後の再実行）→ その履歴から復元する。
  # 既定ブランチ起点で作り直すと別履歴になり push が拒否されるため。
  # 取得先は上の既定ブランチと同じ理由で明示する（--single-branch の clone では origin/$BR が作られない）
  git -C "$MAIN" fetch -q origin "+refs/heads/$BR:refs/remotes/origin/$BR"
  # --track は既定の refspec に無いブランチを追跡先にできず失敗するので、追跡先は設定に直接書く
  git -C "$MAIN" worktree add --no-track -b "$BR" "$WT" "origin/$BR" >&2
  git -C "$MAIN" config "branch.$BR.remote" origin
  git -C "$MAIN" config "branch.$BR.merge" "refs/heads/$BR"
else
  git -C "$MAIN" worktree add -b "$BR" "$WT" "origin/$BASE" >&2
fi

echo "$WT"
