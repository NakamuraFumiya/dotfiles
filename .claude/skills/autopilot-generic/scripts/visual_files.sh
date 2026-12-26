#!/usr/bin/env bash
# PR で変更したファイルのパス（stdin に 1 行 1 つ）のうち、画面の見た目を変えうるもの（画面のファイル）を stdout に出す。
# パスだけで決め、ファイルの中身は読まない。AI の判断を挟まずに、同じ入力からいつも同じ答えを出すため。
#
# usage: visual_files.sh [<リポジトリ側の決まりのファイル>]
#   リポジトリ側の決まり（collect_prs.sh が PR の base のブランチから読む .claude/autopilot/visual-paths）は、
#   1 行に 1 つ、次のどちらかを書く。空行と # で始まる行は読まない。それ以外の行は stderr に警告を出して読まない:
#     include <拡張正規表現>   この形に当たるパスも画面のファイルにする（スキル側の既定に足す）
#     exclude <拡張正規表現>   この形に当たるパスは画面のファイルにしない（スキル側の既定の除外に足す）
#   画面のファイルになるのは、include（既定＋リポジトリ側）のどれかに当たり、exclude（既定＋リポジトリ側）のどれにも当たらないパス。
#
# exit: 0（当たるパスが無くても 0）/ 2 使い方の誤り
set -euo pipefail

[ "$#" -le 1 ] || { echo "usage: visual_files.sh [<リポジトリ側の決まりのファイル>]" >&2; exit 2; }

# 既定は、画面を持つよくあるリポジトリの構成（src/ の下に画面の部品やページを置く形）で、
# 画面の部品・ページ・スタイル・story・画像と、画面の機能のディレクトリの下の .ts（表示する文言や値を作る処理）を拾う。
# バックエンド・API 定義・スキル・CI・文書だけの変更は拾わない
DEFAULT_INCLUDE=(
  '\.(tsx|jsx|vue|svelte|css|scss|sass|less|html|mdx)$'
  '\.stories\.[cm]?[jt]sx?$'
  '(^|/)src/(features|components|pages|routes|app|hooks|styles|theme|themes)/.*\.[cm]?[jt]s$'
  '(^|/)(styles?|themes?)/'
  '(^|/)(public|assets|images|icons|fonts)/.*\.(png|jpe?g|gif|svg|webp|avif|ico|woff2?|ttf|otf)$'
)
# テスト・リポジトリの道具（スキル・CI）・文書は、画面に出ない
DEFAULT_EXCLUDE=(
  '\.(test|spec)\.[cm]?[jt]sx?$'
  '(^|/)(__tests__|__mocks__|e2e)/'
  '(^|/)\.(claude|github)/'
  '\.md$'
)

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
printf '%s\n' "${DEFAULT_INCLUDE[@]}" >"$tmp/include"
printf '%s\n' "${DEFAULT_EXCLUDE[@]}" >"$tmp/exclude"

if [ -n "${1:-}" ] && [ -s "$1" ]; then
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      '' | '#'*) ;;
      'include '*) printf '%s\n' "${line#include }" >>"$tmp/include" ;;
      'exclude '*) printf '%s\n' "${line#exclude }" >>"$tmp/exclude" ;;
      *) echo "visual_files.sh: 読めない行を飛ばした: $line" >&2 ;;
    esac
  done <"$1"
fi

grep -v '^[[:space:]]*$' | grep -E -f "$tmp/include" | grep -v -E -f "$tmp/exclude" || true
