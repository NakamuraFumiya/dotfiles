# shellcheck shell=bash
# pr_*.sh が source する。GitHub の操作を REST（gh api）だけで行うための共通部分。
# クラウドのセッションでは GitHub への通信がプロキシを通り、GraphQL（gh pr / gh repo view / gh api graphql）が 403 になる。
# REST はどこでも通るので、手元でもクラウドでも同じ経路を使う。

# owner/repo を返す。GH_REPO（[HOST/]OWNER/REPO）があればそれ、無ければ origin の URL の末尾 2 つ。
# クラウドのセッションの origin は GitHub ではなくプロキシの URL（…/git/<owner>/<repo>）なので、ホスト名では判定しない。
ship_repo() {
  local src path repo owner
  src=${GH_REPO:-}
  if [ -z "$src" ]; then
    src=$(git remote get-url origin 2>/dev/null) || {
      echo "origin の remote が無い。GH_REPO=<owner>/<repo> で指定する" >&2
      return 2
    }
  fi
  path=${src%/}
  path=${path%.git}
  repo=${path##*/}
  path=${path%/*}
  owner=${path##*[/:]}
  if [ -z "$owner" ] || [ -z "$repo" ] || [[ "$src" != */* ]]; then
    echo "owner/repo を読み取れない: $src" >&2
    return 2
  fi
  printf '%s/%s\n' "$owner" "$repo"
}

# ブランチの open な PR を「番号 URL」で返す。無ければ何も出さず 3 を返す。
ship_pr_for_branch() {
  local repo=$1 branch=$2 out
  out=$(gh api -X GET "repos/$repo/pulls" -f state=open -f head="${repo%%/*}:$branch" -f per_page=1 \
    --jq '.[0] | select(. != null) | "\(.number) \(.html_url)"') || return 1
  [ -n "$out" ] || return 3
  printf '%s\n' "$out"
}

# 引数の PR 番号を返す。省略時は今のブランチの open な PR。
ship_pr_number() {
  local repo=$1 n=${2:-} found
  if [ -n "$n" ]; then
    printf '%s\n' "${n#\#}"
    return 0
  fi
  found=$(ship_pr_for_branch "$repo" "$(git rev-parse --abbrev-ref HEAD)") || {
    echo "今のブランチに open な PR が無い（PR 番号を渡す）" >&2
    return 3
  }
  printf '%s\n' "${found%% *}"
}
