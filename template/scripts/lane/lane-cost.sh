#!/usr/bin/env bash
# 成本汇总（总控用，D10-F）：按卡片「成本」字段统计单卡成本，按代理 / 泳道 / 流程分组。
# 成本由总控在收尾时按 Agent HUD 记下（该卡各会话的标价金额合计，数字，如 12.5）：
#   lane-status.sh <卡号> <当前状态> 成本=12.5   （沿用当前状态，已交接就写已交接）
# 用法：lane-cost.sh [--since "YYYY-MM-DD HH:MM"] [--summary]
#   --since    只统计状态时间在此之后的已合并 / 已交接卡（默认全部）
#   --summary  只输出一行合计（供晨报用）：卡数 已记成本卡数 合计
. "$(dirname "$0")/lib.sh"

since=""; summary=0
while [ $# -gt 0 ]; do
  case "$1" in
    --since) since="${2:-}"; [ -z "$since" ] && die "--since 需要时间"; shift 2;;
    --summary) summary=1; shift;;
    -h|--help) sed -n '2,8p' "$0"; exit 0;;
    *) die "未知参数：$1";;
  esac
done
now_e=$(date +%s)
since_e=0
if [ -n "$since" ]; then since_e=$(to_epoch "$since"); [ -n "$since_e" ] || die "--since 时间格式应为 YYYY-MM-DD HH:MM"; fi

US=$(printf '\037')
rows=$(for c in $(cards_all); do
  in_list "$(card_field "$c" 状态)" "已合并 已交接" || continue
  if [ "$since_e" -gt 0 ]; then
    t=$(card_field "$c" 状态时间); e=""; [ -n "$t" ] && e=$(to_epoch "$t")
    [ -n "$e" ] && [ "$e" -ge "$since_e" ] && [ "$e" -le "$now_e" ] || continue
  fi
  ag=$(card_field "$c" 开工代理); [ -z "$ag" ] && ag=$(card_agent "$c")   # 收尾时固化的实际值优先
  fl=$(card_field "$c" 开工流程); [ -z "$fl" ] && fl=$(card_flow "$c")
  printf '%s%s%s%s%s%s%s%s%s\n' "$c" "$US" "$(card_field "$c" 成本)" "$US" "$ag" "$US" "$(card_field "$c" 泳道)" "$US" "$fl"
done)

printf '%s\n' "$rows" | awk -F"$US" -v summary="$summary" '
  NF < 5 { next }
  { n++ }
  $2 ~ /^[0-9]+(\.[0-9]+)?$/ { k++; t += $2; ag[$3] += $2; agn[$3]++; ln[$4] += $2; lnn[$4]++; fl[$5] += $2; fln[$5]++; if (mxid == "" || $2 > mx) { mx = $2; mxid = $1 } }
  function table(title, sum, cnt,   x) {
    printf "\n### 按%s\n\n| %s | 卡数 | 合计 | 平均 |\n|---|---|---|---|\n", title, title
    for (x in sum) printf "| %s | %d | %.2f | %.2f |\n", x, cnt[x], sum[x], sum[x] / cnt[x]
  }
  END {
    if (summary) { printf "已合并 %d 张，记了成本 %d 张，合计 %.2f\n", n, k, t; exit }
    printf "## 成本汇总\n\n- 已合并 / 已交接 %d 张，记了成本 %d 张，合计 %.2f，平均 %.2f\n", n, k, t, (k ? t / k : 0)
    if (k) printf "- 单卡最高：%s（%.2f）\n", mxid, mx
    if (n > k) printf "- ⚠️ 有 %d 张没记成本：收尾时按 Agent HUD 补上（lane-status.sh <卡号> <当前状态> 成本=<金额>）\n", n - k
    if (k) { table("代理", ag, agn); table("泳道", ln, lnn); table("流程", fl, fln) }
  }'
