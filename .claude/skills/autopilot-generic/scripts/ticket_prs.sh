#!/usr/bin/env bash
# チケットごとに、自分が author の PR（AUTOPILOT_OWNER があればその owner のリポジトリだけ。open・マージ済み・閉じたものすべて）のうち、
# ブランチ名がそのチケット ID で始まる（「<チケット ID>/」）ものを JSON で stdout に返す。
# 読み取りだけで、PR・チケットは変更しない。
# usage: ticket_prs.sh <チケット ID>...
#
# 出力の形（チケット ID をキーにしたオブジェクト）:
#   {
#     "PROJ-101": [{"repo": "my-org/my-app", "url": "...", "state": "OPEN" | "MERGED" | "CLOSED",
#                   "is_draft": false, "head_ref": "PROJ-101/aggregate-..."}],
#     "PROJ-102": [],                                 PR が無い
#     "PROJ-103": {"error": "PR を検索できなかった"}   このチケットの検索に失敗した
#   }
#
# collect_prs.sh と分けているのは、あちらが無人モードの目印のある open の PR だけを扱うのに対し、
# こちらは手で作った PR やマージ済みの PR も「着手済み」と数える必要があるため。
#
# exit: 0（チケットごとの成否は JSON で返す）/ 2 引数が無い
set -euo pipefail

owner_q=
[ -z "${AUTOPILOT_OWNER:-}" ] || owner_q=" user:$AUTOPILOT_OWNER"

[ "$#" -ge 1 ] || { echo "usage: ticket_prs.sh <チケット ID>..." >&2; exit 2; }

# GitHub の検索はブランチ名の前方一致で引けないので、ID を語として本文・タイトルから探し、ブランチ名で絞る。
# ship-generic は PR 本文の「## Ticket」にチケット ID を書くので、ship-generic で作った PR はこれで見つかる。
# 検索は「PROJ-101」を「PROJ」と「101」に分けて照合し、ほかのチケットの PR も返すので、ブランチ名の絞り込みは省けない
search_one() {
  local id=$1
  # shellcheck disable=SC2016  # $q は GraphQL の変数で、シェルに展開させない
  gh api graphql -f q="is:pr author:@me${owner_q} \"$id\"" -f query='
    query($q: String!) {
      search(query: $q, type: ISSUE, first: 100) {
        nodes { ... on PullRequest { url state isDraft headRefName repository { nameWithOwner } } }
      }
    }'
}

result='{}'
for raw in "$@"; do
  id=$(tr '[:lower:]' '[:upper:]' <<<"$raw")
  if ! [[ "$id" =~ ^[A-Z][A-Z0-9]*-[0-9]+$ ]]; then
    result=$(jq --arg id "$raw" '.[$id] = {error: "チケット ID の形式が不正"}' <<<"$result")
    continue
  fi
  if found=$(search_one "$id" 2>/dev/null); then
    prs=$(jq --arg p "$id/" '[.data.search.nodes[]
      | select(.headRefName != null and (.headRefName | ascii_upcase | startswith($p)))
      | {repo: .repository.nameWithOwner, url, state, is_draft: .isDraft, head_ref: .headRefName}]' <<<"$found")
    result=$(jq --arg id "$id" --argjson prs "$prs" '.[$id] = $prs' <<<"$result")
  else
    result=$(jq --arg id "$id" '.[$id] = {error: "PR を検索できなかった"}' <<<"$result")
  fi
done

echo "$result"
