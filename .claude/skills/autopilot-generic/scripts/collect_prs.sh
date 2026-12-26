#!/usr/bin/env bash
# 自分が author の open PR（AUTOPILOT_OWNER があればその owner のリポジトリだけ）のうち、ship-generic の無人モードで作ったもの（本文に MARKER がある）を集め、
# 次の一手の判定に使う状態を JSON 配列で stdout に返す。MARKER の無い PR は配列に含めない。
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
#     "short_title": "...",                             報告のリンクに出す題。title から先頭の「[<repo>] <type>:」を除き、全角 45 字を超えたら切って … を付けたもの
#     "head_ref": "PROJ-123/add-...", "base_ref": "main",
#     "is_draft": true,
#     "updated_at": "2026-12-25T09:00:00Z", "stale": false,
#     "review_decision": "APPROVED" | "CHANGES_REQUESTED" | "REVIEW_REQUIRED" | null,
#     "coderabbit_on_head": false,                      coderabbitai[bot] の最新のレビューが head の commit に付いている
#     "coderabbit_limit": {"at": "...", "until": "..."} | null,
#                                                       coderabbitai[bot] のコメントのうち「Next included review available in N minutes」
#                                                       （または「next review will be available in N minutes」）を含む最新のもの。
#                                                       at はそのコメントの更新時刻、until は at に N 分を足した、次のレビューが使える時刻
#     "required_checks": {"state": "pass" | "fail" | "pending" | "none", "failed": ["name", ...]},
#     "unresolved_threads": {"bot": 0, "human": 0},
#     "pre_merge_checks": {"Passed": 1, ...} | null,   CodeRabbit の要約コメントの表の結果ごとの件数。要約コメントが無ければ null
#     "base": {"behind_by": 0, "merge_state": "CLEAN" | "BEHIND" | "DIRTY" | ...},   UNKNOWN は取り直しても GitHub が計算を終えていないもの
#     "labels": ["<ラベル名>", ...],
#     "verify_todo": true,                              本文の「## 動作確認 TODO」に未完了の項目がある
#     "depends_on": [{"url": "...", "state": "MERGED", "merge_commit": "<sha>"}],  本文の「〜の続きです！」の行に書かれた PR
#     "dev_pin": [{"repo": "my-org/api-schema", "ref": "<pseudo-version か sha>",
#                  "source_pr": "<url>" | null, "released_in": "v1.2.3" | null}],
#     "head_sha": "<PR の先端の commit の SHA>",
#     "visual": {                                       画面を変える PR かの見分け（references/visual.md）
#       "changes_screen": true,                         reasons が 1 つでもあれば true
#       "reasons": ["screen_files" | "image_diff" | "image_unavailable"],
#       "screen_files": ["src/.../Foo.tsx"],            変更したファイルのうち画面のファイル（visual_files.sh。先頭 20 件）
#       "screen_file_count": 1,
#       "image_diff": {"head": "<sha>", "result": "none" | "changed" | "unavailable"} | null,
#                                                       本文の VISUAL_DIFF_MARKER のうち最後のもの。先端の commit に対するものでなければ null
#       "evidence_links": ["<url>#動作確認"]            本文の「動作確認」「デザイン」「RPC 動作確認」などの見出しへのリンク
#     },
#     "visual_commands": [{"id": 123, "created_at": "...", "kind": "ok" | "fix", "text": "..."}]
#                                                       自分の PR のコメントのうち、/autopilot で始まるもの（古い順）
#   }
#
# exit: 0 成功 / 1 PR の一覧を取得できない（gh 未認証など）
set -euo pipefail

STALE_DAYS=${AUTOPILOT_STALE_DAYS:-3}
PIN_PATTERN=${AUTOPILOT_PIN_REPO_PATTERN:-}
# ship-generic の SKILL.md が、無人モードで承認した PR の本文に入れる折りたたみの見出し
MARKER='<summary>実装方針（無人で承認）</summary>'
# 画面のファイルの決まりを、リポジトリ側で足すファイル（visual_files.sh の usage）。PR の base のブランチから読む。
# PR 自身のブランチから読むと、その PR が決まりを書き換えて自分を見分けから外せるため
VISUAL_RULES_PATH=.claude/autopilot/visual-paths
# 画像の差の結果を PR 本文に書く行（references/visual.md の「画像の差」）
VISUAL_DIFF_RE='<!-- autopilot:visual-diff head=[0-9a-f]{7,40} result=(none|changed|unavailable) -->'
HERE=$(cd "$(dirname "$0")" && pwd)

# 一覧の時点で本文を見て絞る。1 件ぶんの取得に失敗した PR も、目印が無ければ報告に出さないため
owner_args=()
[ -z "${AUTOPILOT_OWNER:-}" ] || owner_args=(--owner "$AUTOPILOT_OWNER")

list=$(gh search prs --author @me --state open ${owner_args[@]+"${owner_args[@]}"} \
  --json repository,number,url,title,body --limit 100) || {
  echo "gh search prs に失敗した（gh auth status を確認する）" >&2
  exit 1
}
list=$(jq --arg m "$MARKER" '[.[] | select((.body // "") | contains($m))]' <<<"$list")
ME=$(gh api user --jq .login) || {
  echo "gh api user に失敗した（gh auth status を確認する）" >&2
  exit 1
}

# 1 件ぶんの取得が失敗しても全体は止めない。その件は "error" を付けて返し、判定側で「手を付けられなかった」に回す
collect_one() {
  local repo=$1 number=$2 url=$3 title=$4
  local view checks threads comments behind pre_merge body todo deps pins cr_commit visual commands limit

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

  # CodeRabbit が枠を使い切っていると返したコメントから、次のレビューが使える時刻を出す。文言の時間は
  # 「1 hour and 5 minutes」「37 minutes and 12 seconds」の形があるので、時間と分を足し、秒は切り上げて 1 分にする
  limit=$(gh api "repos/$repo/issues/$number/comments" --paginate \
    --jq '.[] | select(.user.login == "coderabbitai[bot]") | {at: .updated_at, body}' | jq -s '
    [.[] | (.body | capture("(?i)(next included review|next review will be) available in (?<t>[0-9]+ *(hours?|minutes?|seconds?)( *(,|and|, and) *[0-9]+ *(hours?|minutes?|seconds?))*)") ? ) as $c
      | select($c != null) | {at, t: $c.t}] | sort_by(.at) | last
    | if . == null then null else
        (.t | [scan("([0-9]+) *hours?") | .[0] | tonumber] | add // 0) as $h
        | (.t | [scan("([0-9]+) *minutes?") | .[0] | tonumber] | add // 0) as $m
        | (.t | if test("[0-9]+ *seconds?") then 1 else 0 end) as $s
        | {at, until: ((.at | fromdateiso8601) + ($h * 60 + $m + $s) * 60 | todateiso8601)} end') || return 1

  cr_commit=$(gh api "repos/$repo/pulls/$number/reviews" --paginate \
    --jq '.[] | select(.user.login == "coderabbitai[bot]") | .commit_id' | tail -1) || return 1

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
  visual=$(visual_of "$repo" "$number" "$url" "$view") || return 1

  # 自分のコメントには autopilot 自身が投稿したもの（@coderabbitai review など）も混ざるので、/autopilot で始まるものだけを人の指示として拾う
  commands=$(gh api "repos/$repo/issues/$number/comments" --paginate | jq -s --arg me "$ME" '
    add // [] | [.[] | select(.user.login == $me)
      | ((.body // "") | sub("^\\s+"; "")) as $b
      | select($b | test("^/autopilot(\\s|$)"; "i"))
      | ($b | sub("^/autopilot"; ""; "i") | sub("^\\s+"; "") | sub("\\s+$"; "")) as $rest
      | select($rest != "")
      | {id, created_at,
         kind: (if ($rest | ascii_downcase | test("^(ok|lgtm)[.!。！]?$")) then "ok" else "fix" end),
         text: $rest}] | sort_by(.id)') || return 1

  jq -n \
    --arg repo "$repo" --argjson number "$number" --arg url "$url" --arg title "$title" \
    --argjson view "$view" --argjson checks "$checks" --argjson threads "$threads" \
    --argjson pre_merge "$pre_merge" --argjson behind "$behind" --argjson todo "$todo" \
    --argjson deps "$deps" --argjson pins "$pins" --argjson stale_days "$STALE_DAYS" --arg cr_commit "$cr_commit" \
    --argjson limit "$limit" --argjson visual "$visual" --argjson commands "$commands" '
    {
      repo: $repo, number: $number, url: $url, title: $title,
      short_title: ($title | sub("^\\[[^]]*\\]\\s*"; "") | sub("^[A-Za-z]+(\\([^)]*\\))?!?:\\s*"; "")
                    | if length > 45 then .[:44] + "…" else . end),
      head_ref: $view.headRefName, base_ref: $view.baseRefName,
      is_draft: $view.isDraft,
      updated_at: $view.updatedAt,
      stale: (($view.updatedAt | fromdateiso8601) < (now - $stale_days * 86400)),
      review_decision: (if ($view.reviewDecision // "") == "" then null else $view.reviewDecision end),
      coderabbit_on_head: ($cr_commit == $view.headRefOid),
      coderabbit_limit: $limit,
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
      dev_pin: $pins,
      head_sha: $view.headRefOid,
      visual: $visual,
      visual_commands: $commands
    }'
}

# 画面を変える PR かを、変更したファイルのパスと、本文に書かれた画像の差の結果だけで決める（references/visual.md）
visual_of() {
  local repo=$1 number=$2 url=$3 view=$4 files rules_file screen marker
  files=$(gh api "repos/$repo/pulls/$number/files" --paginate --jq '.[].filename') || return 1
  rules_file=$(mktemp)
  # 決まりのファイルが無い（404）リポジトリが普通なので、読めなければスキル側の既定だけで見分ける
  gh api "repos/$repo/contents/$VISUAL_RULES_PATH?ref=$(jq -r .baseRefName <<<"$view")" --jq .content 2>/dev/null \
    | base64 --decode >"$rules_file" 2>/dev/null || : >"$rules_file"
  screen=$(bash "$HERE/visual_files.sh" "$rules_file" <<<"$files" 2>/dev/null | jq -R -s 'split("\n") | map(select(length > 0))')
  rm -f "$rules_file"
  marker=$(jq -r '.body // ""' <<<"$view" | grep -oE "$VISUAL_DIFF_RE" | tail -1 || true)

  jq -n --argjson view "$view" --arg url "$url" --argjson screen "$screen" --arg marker "$marker" '
    ($marker | capture("head=(?<head>[0-9a-f]+) result=(?<result>[a-z]+)")? // null) as $m
    | (if $m != null and ($view.headRefOid | startswith($m.head)) then $m else null end) as $diff
    | [ (if ($screen | length) > 0 then "screen_files" else empty end),
        (if $diff.result == "changed" then "image_diff" else empty end),
        (if $diff.result == "unavailable" then "image_unavailable" else empty end) ] as $reasons
    | {
        changes_screen: (($reasons | length) > 0),
        reasons: $reasons,
        screen_files: $screen[:20],
        screen_file_count: ($screen | length),
        image_diff: $diff,
        evidence_links: [($view.body // "") | split("\n")[]
          | select(test("^#{1,3} +"))
          | sub("^#+ +"; "") | sub(" +$"; "")
          | select(test("^([A-Za-z]+ )?(動作確認|デザイン)( \\([0-9]+\\))?$"))
          | ascii_downcase
          | gsub("[^\\p{L}\\p{N} _-]"; "") | gsub(" "; "-")
          | $url + "#" + .] | unique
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
