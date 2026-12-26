#!/usr/bin/env bash
# 自分が author の open PR を集め、次の一手の判定に使う状態を JSON 配列で stdout に返す。
# 読み取りだけで、PR・ブランチ・チケットは変更しない。
# usage: collect_prs.sh
#   AUTOPILOT_OWNER（任意）: この owner（組織かユーザー）の PR だけに絞る。未設定なら owner で絞らない
#   AUTOPILOT_STALE_DAYS（既定 3）: PR の最終更新からこの日数を超えたら stale を true にする
#   AUTOPILOT_PIN_REPO_PATTERN（任意）: 正式版でない版で取り込んでいるかを見る依存先のリポジトリ（owner/repo）の
#     正規表現（grep -E）。例: 'my-org/api-schema'。未設定なら dev_pin は常に []
#
# 1 件の形:
#   {
#     "repo": "my-org/my-app", "number": 123, "url": "...", "title": "...",
#     "head_ref": "PROJ-123/add-...", "base_ref": "main",
#     "is_draft": true,
#     "updated_at": "2026-12-25T09:00:00Z", "stale": false,
#     "review_decision": "APPROVED" | "CHANGES_REQUESTED" | "REVIEW_REQUIRED" | null,
#     "required_checks": {"state": "pass" | "fail" | "pending" | "none", "failed": ["name", ...]},
#     "unresolved_threads": {"bot": 0, "human": 0},
#     "pre_merge_checks": {"Passed": 1, ...} | null,   CodeRabbit の要約コメントの表の結果ごとの件数。要約コメントが無ければ null
#     "base": {"behind_by": 0, "merge_state": "CLEAN" | "BEHIND" | "DIRTY" | ...},   UNKNOWN は取り直しても GitHub が計算を終えていないもの
#     "labels": ["<ラベル名>", ...],
#     "verify_todo": true,                              本文の「## 動作確認 TODO」に未完了の項目がある
#     "depends_on": [{"url": "...", "state": "MERGED", "merge_commit": "<sha>"}],  本文の「〜の続きです！」の行に書かれた PR
#     "dev_pin": [{"repo": "my-org/api-schema", "ref": "<pseudo-version か sha>",
#                  "source_pr": "<url>" | null, "released_in": "v1.2.3" | null}]
#   }
#
# exit: 0 成功 / 1 PR の一覧を取得できない（gh 未認証など）
set -euo pipefail

STALE_DAYS=${AUTOPILOT_STALE_DAYS:-3}
PIN_PATTERN=${AUTOPILOT_PIN_REPO_PATTERN:-}

owner_args=()
[ -z "${AUTOPILOT_OWNER:-}" ] || owner_args=(--owner "$AUTOPILOT_OWNER")

list=$(gh search prs --author @me --state open ${owner_args[@]+"${owner_args[@]}"} \
  --json repository,number,url,title --limit 100) || {
  echo "gh search prs に失敗した（gh auth status を確認する）" >&2
  exit 1
}

# 1 件ぶんの取得が失敗しても全体は止めない。その件は "error" を付けて返し、判定側で「手を付けられなかった」に回す
collect_one() {
  local repo=$1 number=$2 url=$3 title=$4
  local view checks threads comments behind pre_merge body todo deps pins

  view=$(gh pr view "$number" -R "$repo" \
    --json isDraft,updatedAt,reviewDecision,baseRefName,headRefName,headRefOid,mergeStateStatus,labels,body) || return 1

  # GitHub はマージできるかを裏で計算し、終わるまで UNKNOWN を返す。問い合わせが計算のきっかけになるので、少し待って 2 回まで取り直す
  local _ state
  for _ in 1 2; do
    [ "$(jq -r .mergeStateStatus <<<"$view")" = "UNKNOWN" ] || break
    sleep 5
    state=$(gh pr view "$number" -R "$repo" --json mergeStateStatus --jq .mergeStateStatus) || break
    view=$(jq --arg s "$state" '.mergeStateStatus = $s' <<<"$view")
  done

  # gh pr checks はチェックの失敗・待機中でも exit≠0 を返すので、終了コードでなく stdout が JSON の配列かで成否を見る。
  # 「チェックが 1 件も無い」「必須チェックが無い」と分かるときだけ空にし、それ以外の取得失敗はこの PR の失敗にする（none 扱いにするとマージ可と誤判定する）
  local checks_err
  checks_err=$(mktemp)
  checks=$(gh pr checks "$number" -R "$repo" --required --json name,bucket 2>"$checks_err" || true)
  if ! jq -e 'type == "array"' <<<"$checks" >/dev/null 2>&1; then
    if grep -qE 'no (required )?checks reported' "$checks_err"; then
      checks='[]'
    else
      rm -f "$checks_err"
      return 1
    fi
  fi
  rm -f "$checks_err"

  # shellcheck disable=SC2016  # $owner などは GraphQL の変数で、シェルに展開させない
  threads=$(gh api graphql -F owner="${repo%%/*}" -F name="${repo#*/}" -F number="$number" -f query='
    query($owner: String!, $name: String!, $number: Int!) {
      repository(owner: $owner, name: $name) {
        pullRequest(number: $number) {
          reviewThreads(first: 100) {
            nodes { isResolved comments(first: 1) { nodes { author { __typename } } } }
          }
        }
      }
    }' --jq '[.data.repository.pullRequest.reviewThreads.nodes[] | select(.isResolved | not)
              | .comments.nodes[0].author.__typename // "User"]
             | {bot: map(select(. == "Bot")) | length, human: map(select(. != "Bot")) | length}') || return 1

  # CodeRabbit の要約コメントのうち最新のものから、Pre-merge checks の表の行を結果（画像の alt）ごとに数える
  comments=$(gh api "repos/$repo/issues/$number/comments" --paginate \
    --jq '.[] | select(.user.login == "coderabbitai[bot]") | select(.body | contains("pre_merge_checks_walkthrough_end")) | .body | @base64' \
    | tail -1)
  if [ -n "$comments" ]; then
    pre_merge=$(base64 --decode <<<"$comments" \
      | awk '/Pre-merge checks/{on=1} /pre_merge_checks_walkthrough_end/{on=0} on' \
      | grep -E '^\|' \
      | sed -n -E 's/.*!\[([A-Za-z ]+)\]\([^)]*pre-merge-checks-.*/\1/p' \
      | jq -R -s 'split("\n") | map(select(length > 0)) | group_by(.) | map({(.[0]): length}) | add // {}')
  else
    pre_merge=null
  fi

  behind=$(gh api "repos/$repo/compare/$(jq -r .headRefOid <<<"$view")...$(jq -r .baseRefName <<<"$view")" \
    --jq .ahead_by 2>/dev/null || echo null)

  body=$(jq -r '.body // ""' <<<"$view")
  todo=$(awk '/^## 動作確認 TODO/{on=1; next} /^## /{on=0} on && /^- \[ \]/{found=1} END{print found ? "true" : "false"}' <<<"$body")

  deps='[]'
  while IFS= read -r dep_url; do
    [ -n "$dep_url" ] || continue
    deps=$(jq --argjson d "$(gh pr view "$dep_url" --json url,state,mergeCommit \
      --jq '{url, state, merge_commit: (.mergeCommit.oid // null)}' 2>/dev/null \
      || jq -n --arg u "$dep_url" '{url: $u, state: null, merge_commit: null}')" '. + [$d]' <<<"$deps")
  done < <(grep -m1 'の続きです' <<<"$body" | grep -oE 'https://github\.com/[^/ ]+/[^/ ]+/pull/[0-9]+' || true)

  pins=$(dev_pins "$repo" "$(jq -r .headRefOid <<<"$view")" "$deps")

  jq -n \
    --arg repo "$repo" --argjson number "$number" --arg url "$url" --arg title "$title" \
    --argjson view "$view" --argjson checks "$checks" --argjson threads "$threads" \
    --argjson pre_merge "$pre_merge" --argjson behind "$behind" --argjson todo "$todo" \
    --argjson deps "$deps" --argjson pins "$pins" --argjson stale_days "$STALE_DAYS" '
    {
      repo: $repo, number: $number, url: $url, title: $title,
      head_ref: $view.headRefName, base_ref: $view.baseRefName,
      is_draft: $view.isDraft,
      updated_at: $view.updatedAt,
      stale: (($view.updatedAt | fromdateiso8601) < (now - $stale_days * 86400)),
      review_decision: (if ($view.reviewDecision // "") == "" then null else $view.reviewDecision end),
      required_checks: {
        state: (if ($checks | length) == 0 then "none"
                elif any($checks[]; .bucket == "fail" or .bucket == "cancel") then "fail"
                elif any($checks[]; .bucket == "pending") then "pending"
                else "pass" end),
        failed: [$checks[] | select(.bucket == "fail" or .bucket == "cancel") | .name]
      },
      unresolved_threads: $threads,
      pre_merge_checks: $pre_merge,
      base: {behind_by: $behind, merge_state: $view.mergeStateStatus},
      labels: [$view.labels[].name],
      verify_todo: $todo,
      depends_on: $deps,
      dev_pin: $pins
    }'
}

# PR の head にある go.mod / package.json（リポジトリ直下）から、AUTOPILOT_PIN_REPO_PATTERN に一致するリポジトリを
# 正式版ではない版（Go の pseudo-version、npm の git の commit 指定）で取り込んでいる箇所を拾う。
# 取り込み元の PR（depends_on のうち同じリポジトリのもの）がマージ済みなら、最新のリリースがそのマージを含むかを見る
dev_pins() {
  local repo=$1 sha=$2 deps=$3 out='[]' file content line pin_repo ref src merged latest released
  [ -n "$PIN_PATTERN" ] || { echo '[]'; return; }
  for file in go.mod package.json; do
    content=$(gh api "repos/$repo/contents/$file?ref=$sha" --jq .content 2>/dev/null | base64 --decode 2>/dev/null || true)
    [ -n "$content" ] || continue
    while IFS= read -r line; do
      pin_repo=$(grep -oE "$PIN_PATTERN" <<<"$line" | head -1)
      [ -n "$pin_repo" ] || continue
      if [ "$file" = go.mod ]; then
        ref=$(grep -oE 'v[0-9]+\.[0-9]+\.[0-9]+-[0-9.]*[0-9]{14}-[0-9a-f]{12}' <<<"$line" || true)
      else
        # リポジトリ名の直後の「#<ref>」（「.git#<ref>」も含む）だけを読む
        ref=$(awk -v r="$pin_repo" '{ i = index($0, r); if (i) print substr($0, i + length(r)) }' <<<"$line" \
          | grep -oE '^(\.git)?#[0-9a-zA-Z._/-]+' | sed 's/.*#//' || true)
      fi
      [ -n "$ref" ] || continue

      src=$(jq -r --arg r "$pin_repo" '[.[] | select(.url | contains("github.com/" + $r + "/pull/"))][0] // empty | .url' <<<"$deps")
      merged=$(jq -r --arg r "$pin_repo" '[.[] | select(.url | contains("github.com/" + $r + "/pull/")) | select(.state == "MERGED")][0] // empty | .merge_commit' <<<"$deps")
      released=null
      if [ -n "$merged" ]; then
        latest=$(gh release view -R "$pin_repo" --json tagName --jq .tagName 2>/dev/null || true)
        # compare <merge>...<tag> が identical / ahead ＝ そのタグにマージが含まれる
        if [ -n "$latest" ] && gh api "repos/$pin_repo/compare/$merged...$latest" --jq .status 2>/dev/null | grep -qE '^(identical|ahead)$'; then
          released=$(jq -n --arg t "$latest" '$t')
        fi
      fi
      out=$(jq --arg r "$pin_repo" --arg ref "$ref" --arg src "$src" --argjson rel "$released" \
        '. + [{repo: $r, ref: $ref, source_pr: (if $src == "" then null else $src end), released_in: $rel}]' <<<"$out")
    done < <(grep -E "$PIN_PATTERN" <<<"$content" || true)
  done
  echo "$out"
}

results='[]'
while IFS=$'\t' read -r repo number url title; do
  if one=$(collect_one "$repo" "$number" "$url" "$title" 2>/dev/null); then
    results=$(jq --argjson o "$one" '. + [$o]' <<<"$results")
  else
    results=$(jq --arg repo "$repo" --argjson number "$number" --arg url "$url" --arg title "$title" \
      '. + [{repo: $repo, number: $number, url: $url, title: $title, error: "状態を取得できなかった"}]' <<<"$results")
  fi
done < <(jq -r '.[] | [.repository.nameWithOwner, .number, .url, .title] | @tsv' <<<"$list")

echo "$results"
