#!/usr/bin/env bash
# 定期実行で claude を起動するかを、シェルだけで決める。run.sh が claude の前に呼ぶ。
# 15 分ごとに起動するので、やることが無い回まで claude を起動すると、トークンと時間を使うため。
#
# usage:
#   gate.sh check                      起動するかを決め、理由を 1 行で stdout に出す。exit 0 起動する / 1 飛ばす
#   gate.sh record <idle> [<wake_at>]  claude が巡回を最後まで終えたときに呼ぶ（SKILL.md のステップ 6）。
#                                      $STATE/prs.json（その実行のステップ 1 の結果）を、前回の状態として記録する。
#                                      idle: その実行で次の一手が 1 つも無かったら true、あれば false
#                                      wake_at: 状態が変わらなくても次の一手が出る時刻（ISO 8601。CodeRabbit への
#                                               依頼の間隔が明ける時刻など）。無ければ省く
#
# check が飛ばすのは、次のすべてに当たるときだけ。迷う場合は起動する側に倒す（飛ばしすぎると止まったままになるため）:
#   - 別の実行がロックを持っていない（持っていれば、起動しても何もせず終わるので飛ばす）
#   - 前回の記録があり、その実行で次の一手が無かった（idle が true）
#   - 前回の記録の wake_at を過ぎていない
#   - 無人モードの PR の状態（collect_prs.sh の出力）が前回の記録から変わっていない
#   - 親の登録・保留・見た目の確認待ち・最後の報告の番号つきの項目・終わっていない Slack の依頼が 1 件でもあるなら、前回の記録から
#     AUTOPILOT_LINEAR_CHECK_MIN 分（既定 60）たっていない（Linear の sub issue の変化と Slack の返信は、シェルからは読めないため）
#
# 見た目の確認待ちの PR への自分の /autopilot のコメントは、collect_prs.sh の visual_commands に入るので、
# 状態の比較で「変わった」になり、60 分を待たずに次の起動で拾う。
#
# 状態を比べるときは、時刻とともに変わるだけで次の一手に関わらない項目（updated_at、base.behind_by）を除く。
# AUTOPILOT_COLLECT_CMD を設定すると、collect_prs.sh の代わりにそのコマンドの出力を使う（動作確認用）。
set -uo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/autopilot-generic"
FILE="$STATE_DIR/last_seen.json"
LINEAR_MIN=${AUTOPILOT_LINEAR_CHECK_MIN:-60}

fingerprint() { # stdin の collect_prs.sh の出力から、比べる値を作る
  jq -S '[.[] | del(.updated_at, .base.behind_by)] | sort_by(.url)' | shasum -a 256 | cut -d' ' -f1
}

count_keys() { # count_keys <file> → JSON オブジェクトのキーの数（ファイルが無い・読めなければ 0）
  if [ -s "$1" ]; then jq 'length' "$1" 2>/dev/null || echo 0; else echo 0; fi
}

count_visual_pending() { # visual.sh の記録のうち、見た目の確認待ち（返事待ち）の数（ファイルが無い・読めなければ 0）
  if [ -s "$1" ]; then jq '[.[] | select(.status == "pending")] | length' "$1" 2>/dev/null || echo 0; else echo 0; fi
}

now_epoch() { date -u +%s; }
to_epoch() { jq -rn --arg t "$1" '$t | fromdateiso8601' 2>/dev/null; }

case "${1:-}" in
  check)
    if bash "$HERE/lock.sh" held >/dev/null 2>&1; then
      echo "skip: 別の実行が進行中"
      exit 1
    fi
    if ! [ -s "$FILE" ] || ! jq -e 'type == "object"' "$FILE" >/dev/null 2>&1; then
      echo "run: 前回の記録が無い"
      exit 0
    fi
    if [ "$(jq -r '.idle' "$FILE")" != true ]; then
      echo "run: 前回の実行で次の一手があった"
      exit 0
    fi
    wake_at=$(jq -r '.wake_at // empty' "$FILE")
    if [ -n "$wake_at" ]; then
      wake=$(to_epoch "$wake_at")
      if [ -z "$wake" ] || [ "$(now_epoch)" -ge "$wake" ]; then
        echo "run: 前回の記録の再確認の時刻（${wake_at}）を過ぎた"
        exit 0
      fi
    fi
    parents=$(count_keys "$STATE_DIR/parents.json")
    parked=$(count_keys "$STATE_DIR/parked.json")
    visual=$(count_visual_pending "$STATE_DIR/visual.json")
    actions=$(bash "$HERE/actions.sh" count 2>/dev/null || echo 0)
    requests=$(bash "$HERE/requests.sh" count 2>/dev/null || echo 0)
    if [ "$parents" -gt 0 ] || [ "$parked" -gt 0 ] || [ "$visual" -gt 0 ] || [ "$actions" -gt 0 ] || [ "$requests" -gt 0 ]; then
      recorded=$(to_epoch "$(jq -r '.recorded_at // empty' "$FILE")")
      if [ -z "$recorded" ] || [ $(($(now_epoch) - recorded)) -ge $((LINEAR_MIN * 60)) ]; then
        echo "run: 親の登録（${parents} 件）・保留（${parked} 件）・見た目の確認待ち（${visual} 件）・報告の番号つきの項目（${actions} 件）・Slack の依頼（${requests} 件）のどれかがあり、前回の巡回から ${LINEAR_MIN} 分たった"
        exit 0
      fi
    fi
    if [ -n "${AUTOPILOT_COLLECT_CMD:-}" ]; then
      prs=$(/bin/bash -c "$AUTOPILOT_COLLECT_CMD")
    else
      prs=$(bash "$HERE/collect_prs.sh")
    fi
    # shellcheck disable=SC2181  # 直前の代入の終了コードを見る
    if [ $? -ne 0 ] || ! jq -e 'type == "array"' >/dev/null 2>&1 <<<"$prs"; then
      echo "run: PR の状態を取得できなかった"
      exit 0
    fi
    if [ "$(fingerprint <<<"$prs")" != "$(jq -r '.prs_fingerprint // empty' "$FILE")" ]; then
      echo "run: 無人モードの PR の状態が変わった"
      exit 0
    fi
    echo "skip: 前回の巡回（$(jq -r .recorded_at "$FILE")）から PR の状態が変わっておらず、次の一手が無い"
    exit 1
    ;;
  record)
    [ "$#" -ge 2 ] && [ "$#" -le 3 ] || { echo "usage: gate.sh record <idle: true|false> [<wake_at>]" >&2; exit 2; }
    case "$2" in true | false) ;; *) echo "idle は true か false" >&2; exit 2 ;; esac
    if [ -n "${3:-}" ] && [ -z "$(to_epoch "$3")" ]; then
      echo "wake_at が ISO 8601 の時刻でない: $3（例: 2026-12-26T07:00:00Z）" >&2
      exit 2
    fi
    [ -s "$STATE_DIR/prs.json" ] || { echo "$STATE_DIR/prs.json が無い（ステップ 1 の collect_prs.sh の結果を置く）" >&2; exit 2; }
    fp=$(fingerprint <"$STATE_DIR/prs.json") || exit 1
    tmp=$(mktemp "$STATE_DIR/last_seen.json.XXXXXX")
    jq -n --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg fp "$fp" --argjson idle "$2" --arg wake "${3:-}" \
      '{recorded_at: $at, prs_fingerprint: $fp, idle: $idle, wake_at: (if $wake == "" then null else $wake end)}' >"$tmp" \
      && mv "$tmp" "$FILE"
    echo "recorded: idle=$2${3:+ wake_at=$3}"
    ;;
  *)
    echo "usage: gate.sh check|record" >&2
    exit 2
    ;;
esac
