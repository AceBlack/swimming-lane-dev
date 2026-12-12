#!/usr/bin/env bash
# 晨报（总控用，D6）：汇总一段时间内的推进情况和需要人决定的事，人每天早上看一次即可。
# 用法：lane-report.sh [--since "YYYY-MM-DD HH:MM"] [--controller-cost <金额>] [--post]
#   --since  统计起点，默认昨天 18:00；终点是现在
#   --controller-cost  期间总控会话的标价金额（总控按 Agent HUD 统计传入），用来算总控成本占比
#   --post   发到 GitHub Issue「总控日报」（按标签 总控日报 查找，没有就新建）；需要 gh
# 只读：不改卡片、不加锁、不写 FETCH_HEAD / 远端跟踪分支；巡检只调用一次、结果复用。
# 没有 gh 时跳过 Issue 相关段落；gh 查询失败会在报告里明确告警，不当作"没有"。
. "$(dirname "$0")/lib.sh"

since=""; post=0; ctrl=""
while [ $# -gt 0 ]; do
  case "$1" in
    --since) since="${2:-}"; [ -z "$since" ] && die "--since 需要时间"; shift 2;;
    --post) post=1; shift;;
    --controller-cost) ctrl="${2:-}"; echo "$ctrl" | grep -qE '^[0-9]+(\.[0-9]+)?$' || die "--controller-cost 需要数字金额"; shift 2;;
    -h|--help) sed -n '2,7p' "$0"; exit 0;;
    *) die "未知参数：$1";;
  esac
done
[ "$ROOT" = "$MAIN_WT" ] || die "在主目录运行（总控）"
if [ -z "$since" ]; then
  since="$(date -v-1d '+%Y-%m-%d' 2>/dev/null || date -d yesterday '+%Y-%m-%d') 18:00"
fi
since_e=$(to_epoch "$since") || true
[ -n "$since_e" ] || die "--since 时间格式应为 YYYY-MM-DD HH:MM"
now_e=$(date +%s); now_s=$(now_str)
here="$(dirname "$0")"
gh_ok=0; has_gh && gh_ok=1
trap 'priv_cleanup' EXIT
log_ref="$BASE_REF"
if git remote | grep -qx "$REMOTE"; then r=$(priv_fetch "$MAIN_BRANCH" report) && log_ref="$r"; fi

build_report() {
  echo "## $(date '+%Y-%m-%d') 晨报"
  echo "> 统计区间：$since 至 $now_s"
  [ "$log_ref" = "$BASE_REF" ] && git remote | grep -qx "$REMOTE" && echo "> ⚠️ 刷新远端主干失败，以下合并记录基于本地 ${BASE_REF}"

  # ---------- 期间推进 ----------
  echo; echo "### 期间推进"
  subj=$(git log "$log_ref" --since="$since" --until="$now_s" --first-parent --format='%s' 2>/dev/null)
  mrg=$(printf '%s\n' "$subj" | grep -E '\(#[0-9]+\)|^Merge pull request' )
  oth=$(printf '%s\n' "$subj" | grep -vE '\(#[0-9]+\)|^Merge pull request|^chore\(看板\)' | grep .)
  n_mrg=$(printf '%s\n' "$mrg" | grep -c .); n_auto=$(printf '%s\n' "$mrg" | grep -c '\[自动合并\]')
  echo "- 合并 PR 约 $n_mrg 个（按主干提交标题里的「(#号)」/「Merge pull request」识别，其中自动合并 ${n_auto} 个）"
  printf '%s\n' "$mrg" | grep . | head -15 | sed 's/^/  - /'
  n_oth=$(printf '%s\n' "$oth" | grep -c .)
  [ "$n_oth" -gt 0 ] && { echo "- 其他直接提交 $n_oth 个："; printf '%s\n' "$oth" | head -5 | sed 's/^/  - /'; }
  chg=""
  for c in $(cards_all); do
    t=$(card_field "$c" 状态时间); [ -z "$t" ] && continue
    e=$(to_epoch "$t"); [ -n "$e" ] && [ "$e" -ge "$since_e" ] && [ "$e" -le "$now_e" ] && chg="$chg
  - $c → $(card_field "$c" 状态)（${t}）"
  done
  if [ -n "$chg" ]; then echo "- 卡片状态变化：$chg"; else echo "- 卡片状态无变化"; fi

  # ---------- 在途 ----------
  echo; echo "### 在途"
  line=""
  for s in 开发中 修复中 待审查 待验收 待合并 阻塞 就绪; do
    n=0; for c in $(cards_all); do [ "$(card_field "$c" 状态)" = "$s" ] && n=$((n+1)); done
    [ "$n" -gt 0 ] && line="$line · $s $n"
  done
  if [ -n "$line" ]; then echo "- ${line# · }"; else echo "- 没有在途的卡"; fi

  # ---------- 等你决定 ----------
  echo; echo "### 等你决定"
  k=0
  if [ "$gh_ok" = 1 ]; then
    if asks=$(gh issue list --state open --label 待人定 --limit 30 --json number,title --jq '.[] | [.number, .title] | @tsv' 2>/dev/null); then
      while IFS="$(printf '\t')" read -r num title; do
        [ -z "${num:-}" ] && continue; k=$((k+1)); echo "- 待人定 #${num}：$title"
      done <<< "$asks"
    else k=$((k+1)); echo "- ⚠️ 查询「待人定」Issue 失败：本报告可能漏了待人定，请到 GitHub 查看"; fi
  fi
  [ "$PATROL_OK" = 1 ] || { k=$((k+1)); echo "- ⚠️ 巡检脚本执行失败（退出码 ${PATROL_RC}）：${PATROL_ERR}，本报告的待办可能不全，请人工跑 lane-patrol.sh"; }
  dec=$(printf '%s\n' "$PATROL" | grep -E '^- (⏸|⏳|❌)|^- [^ ]+ 阻塞：|^- ⚠️ 有未确认完成的自动合并')
  if [ -n "$dec" ]; then printf '%s\n' "$dec"; k=$((k + $(printf '%s\n' "$dec" | grep -c .))); fi
  # 期间 --apply 巡检记下的失败 / 待确认 / 告警（重跑计划看不到的）
  plog="$(git rev-parse --git-common-dir)/lane-patrol.log"
  if [ -f "$plog" ]; then
    night=$(while IFS="$(printf '\t')" read -r t msg; do
      e=$(to_epoch "$t"); [ -n "$e" ] && [ "$e" -ge "$since_e" ] && [ "$e" -le "$now_e" ] && printf '%s（巡检 %s）\n' "$msg" "$t"
    done < "$plog" | awk '!seen[$0]++' | tail -10)
    [ -n "$night" ] && { echo "- 期间巡检（--apply）记录："; printf '%s\n' "$night" | sed 's/^- /  - /'; k=$((k+1)); }
  fi
  [ "$k" = 0 ] && echo "- 无"

  # ---------- 异常 ----------
  echo; echo "### 异常"
  h=$("$here/lane-health.sh" --no-fetch 2>&1)   # 有红项时它本来就返回非零，所以按有没有「总体」行判断是否跑完
  if ! printf '%s\n' "$h" | tail -1 | grep -q '^\*\*总体：'; then
    echo "- ⚠️ 健康检查没有跑完：$(printf '%s\n' "$h" | tail -1)"
  else
    reds=$(printf '%s\n' "$h" | grep '^🔴' | head -10)
    errs=$(printf '%s\n' "$PATROL" | grep '^- ❌' | head -5)
    if [ -n "$reds$errs" ]; then printf '%s\n' "$reds" | grep . | sed 's/^/- /'; [ -n "$errs" ] && printf '%s\n' "$errs"; else echo "- 无"; fi
    echo "- $(printf '%s\n' "$h" | tail -1 | tr -d '*')"
  fi

  # ---------- 成本 ----------
  echo; echo "### 成本"
  dev=$("$here/lane-cost.sh" --since "$since" --summary 2>/dev/null); drc=$?
  cost_ok=1
  if [ "$drc" -ne 0 ] || [ "$(printf '%s\n' "$dev" | wc -l | tr -d ' ')" != 1 ] \
     || ! printf '%s\n' "$dev" | grep -qE '^已合并 [0-9]+ 张，记了成本 [0-9]+ 张，合计 [0-9]+\.[0-9]{2}$'; then
    cost_ok=0; echo "- ⚠️ 成本汇总失败（数据不全）：${dev:-无输出}"
  else
    echo "- 期间合并的卡：$dev"
    printf '%s\n' "$dev" | grep -q '^已合并 \([0-9]*\) 张，记了成本 \1 张' || echo "- ⚠️ 有卡没记成本，以下占比偏高（数据不全）"
  fi
  if [ -n "$ctrl" ] && [ "$cost_ok" = 0 ]; then echo "- 总控 ${ctrl}：开发成本缺失，不计算占比"
  elif [ -n "$ctrl" ]; then
    dsum=$(printf '%s\n' "$dev" | sed -nE 's/.*合计 ([0-9.]+).*/\1/p'); dsum=${dsum:-0}
    lim=$(cfg 总控成本告警 30)
    awk -v c="$ctrl" -v d="$dsum" -v lim="$lim" 'BEGIN {
      tot = c + d; r = (tot > 0) ? c * 100 / tot : 0
      printf "- 总控 %.2f / 总计 %.2f，占比 %.0f%%", c, tot, r
      if (r > lim) printf "（⚠️ 超过 %s%%：协调开销过高，检查总控是否在用短会话、是否读了大文件）", lim
      printf "\n" }'
  fi

  # ---------- 今天建议 ----------
  echo; echo "### 今天建议"
  sug=$(printf '%s\n' "$PATROL" | grep -E '^- (⏸|⏳|❌|派审|免审|退修|送审|验收|可派|⚠️)' | head -8)
  [ "$PATROL_OK" = 1 ] || sug="- ⚠️ 巡检失败，无法给出建议：${PATROL_ERR}"
  if [ -n "$sug" ]; then printf '%s\n' "$sug"; else echo "- 无需处理"; fi
  echo; printf '%s\n' "$PATROL" | grep '^巡检小结'
}

PATROL=$("$here/lane-patrol.sh" 2>&1); PATROL_RC=$?   # 只出计划、无副作用；全报告复用这一份
PATROL_OK=1; PATROL_ERR=""
if [ "$PATROL_RC" -ne 0 ] || ! printf '%s\n' "$PATROL" | grep -q '^巡检小结'; then PATROL_OK=0; PATROL_ERR=$(printf '%s\n' "$PATROL" | tail -1); fi
report=$(build_report)
printf '%s\n' "$report"

if [ "$post" = 1 ]; then
  [ "$gh_ok" = 1 ] || die "--post 需要已登录的 gh 和 GitHub 远端"
  found=$(gh issue list --state open --label 总控日报 --limit 1 --json number --jq '.[0].number // empty' 2>/dev/null) \
    || die "查询「总控日报」Issue 失败，未发送（不新建，避免重复）"
  num="$found"
  if [ -z "$num" ]; then
    gh label create 总控日报 --color 0E8A16 --description "总控每日晨报" --force >/dev/null 2>&1
    url=$(gh issue create --title "总控日报" --label 总控日报 --body "总控每天在这里发晨报；需要你决定的事请直接回复评论（如：#12 选 A）。") || die "新建「总控日报」Issue 失败"
    num="${url##*/}"
  fi
  printf '%s\n' "$report" | gh issue comment "$num" --body-file - >/dev/null || die "发晨报到 Issue #$num 失败"
  echo; echo "✅ 晨报已发到 Issue #$num"
fi
