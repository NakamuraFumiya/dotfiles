#!/usr/bin/env bash
# 「ローカルの全コミットがリモートの実体に載っている」ことを機械的に確認してから
# worktree を削除する。リモート追跡なし・fetch 不能・リモート未反映のコミットあり・
# 未コミット変更（untracked 含む）あり、のいずれかなら exit 1 で削除を拒否する
# （作業消失の防止）。ブランチ自体は削除しない。
# usage: cleanup.sh <worktree-path>
set -euo pipefail

WT=${1:?usage: cleanup.sh <worktree-path>}

BR=$(git -C "$WT" symbolic-ref --short -q HEAD) || {
  echo "refuse: detached HEAD の worktree は対象外" >&2
  exit 1
}
UPSTREAM=$(git -C "$WT" rev-parse --abbrev-ref --symbolic-full-name '@{upstream}' 2>/dev/null) || {
  echo "refuse: リモート追跡ブランチが無い（push -u していない）: $BR" >&2
  exit 1
}

# ローカルの remote-tracking ref は古い可能性がある（force-push・ブランチ削除後など）ため、
# 削除判定はリモートの実体と照合する。fetch できない場合も削除しない＝安全側に倒す
git -C "$WT" fetch -q "${UPSTREAM%%/*}" "${UPSTREAM#*/}" || {
  echo "refuse: fetch 失敗のためリモートの実体を確認できない: $UPSTREAM" >&2
  exit 1
}
if ! git -C "$WT" merge-base --is-ancestor HEAD "$UPSTREAM"; then
  echo "refuse: リモートに載っていないコミットがある（未 push か force-push 後）: HEAD not in $UPSTREAM" >&2
  exit 1
fi

# 一度だけ取得して判定する（`... | grep -q` は SIGPIPE + pipefail で誤判定し得る）。
# untracked（??）もコミット漏れの可能性があるため拒否する。
# gitignore 済み（node_modules 等）はここに現れないので削除を妨げない
STATUS=$(git -C "$WT" status --porcelain)
if [ -n "$STATUS" ]; then
  echo "refuse: 未コミットの変更（untracked 含む）が残っている:" >&2
  echo "$STATUS" >&2
  exit 1
fi

MAIN=$(git -C "$WT" worktree list --porcelain | awk '/^worktree /{print $2; exit}')
# --force なしの remove が失敗するのは、gitignore 済みファイル（node_modules 等）が残るときと、
# 上の status 確認のあとに作業ファイルが増えたとき。後者を --force で消さないよう、直前に取り直す
if ! git -C "$MAIN" worktree remove "$WT" 2>/dev/null; then
  STATUS=$(git -C "$WT" status --porcelain)
  if [ -n "$STATUS" ]; then
    echo "refuse: 確認のあとに未コミットの変更が増えた:" >&2
    echo "$STATUS" >&2
    exit 1
  fi
  git -C "$MAIN" worktree remove --force "$WT"
fi

echo "removed: $WT"
