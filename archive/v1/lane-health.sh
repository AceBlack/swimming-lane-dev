#!/usr/bin/env bash
# 泳道健康度快照（给总控用，只读）：在途数 vs 上限、PR 等待与卡点、孤儿 worktree / 测试库、交接缺失。
# 用法：在仓库任意 worktree 里运行 lane-health.sh
# 环境变量：WIP_DEV（开发 worktree 上限，默认 3）· WIP_PR（待合并 PR 上限，默认 2）
#           PR_AGE_H（PR 等待多少小时告警，默认 24）· TEST_DB_PREFIX（测试库前缀，默认 wy_test_）
#           HANDOFF_DIR（交接记录目录，默认 docs/交接记录）
set -u
root=$(git rev-parse --show-toplevel 2>/dev/null) || { echo "不在 git 仓库里"; exit 2; }
cd "$root"
WIP_DEV=${WIP_DEV:-3}; WIP_PR=${WIP_PR:-2}; PR_AGE_H=${PR_AGE_H:-24}
git fetch -q origin 2>/dev/null
red=0
flag() { echo "🔴 $*"; red=$((red+1)); }

echo "# 泳道健康度 $(date '+%F %H:%M')"
echo
echo "## worktree"
main_wt=$(git worktree list --porcelain | awk '/^worktree /{print substr($0,10); exit}')
dev=0
git worktree list --porcelain | awk '/^worktree /{w=substr($0,10)} /^branch /{print w "\t" substr($0,19)}' |
while IFS="$(printf '\t')" read -r wt br; do
  [ "$wt" = "$main_wt" ] && continue
  behind=$(git rev-list --count "$br..origin/main" 2>/dev/null || echo ?)
  dirty=$(git -C "$wt" status --porcelain 2>/dev/null | wc -l | tr -d ' ')
  merges=$(git rev-list --count --merges "origin/main..$br" 2>/dev/null || echo 0)
  state="在途"
  if [ "$dirty" -eq 0 ] && git merge-base --is-ancestor "$br" origin/main 2>/dev/null; then state="🔴已全部进 main（合入后未清理，或尚无新提交）"; fi
  echo "- $(basename "$wt") [$br] 落后 main $behind · 未提交 $dirty · 合 main 次数 $merges · $state"
  [ "$merges" -gt 2 ] && echo "  ⚠️ 反复合 main：可能踩热点文件，考虑拆文件或改由总控串行写"
done
dev=$(git worktree list | tail -n +2 | wc -l | tr -d ' ')
echo
[ "$dev" -gt "$WIP_DEV" ] && flag "开发 worktree $dev 个，超过上限 $WIP_DEV" || echo "🟢 开发 worktree $dev / $WIP_DEV"

echo
echo "## 待合并 PR"
if command -v gh >/dev/null && gh auth status >/dev/null 2>&1; then
  now=$(date +%s)
  prs=$(gh pr list --state open --limit 50 --json number,title,createdAt,mergeable,reviewDecision,statusCheckRollup \
    --jq '.[] | [.number, .createdAt, .mergeable, (if (.reviewDecision // "") == "" then "-" else .reviewDecision end),
          ([.statusCheckRollup[]? | (.conclusion // .state)] | if length==0 then "无CI" elif all(.=="SUCCESS" or .=="SKIPPED" or .=="NEUTRAL") then "绿" elif any(.=="FAILURE" or .=="ERROR" or .=="CANCELLED") then "红" else "跑" end),
          .title] | @tsv')
  npr=0
  while IFS="$(printf '\t')" read -r num created mg rv ci title; do
    [ -z "${num:-}" ] && continue
    npr=$((npr+1))
    ts=$(date -j -u -f '%Y-%m-%dT%H:%M:%SZ' "$created" +%s 2>/dev/null || date -u -d "$created" +%s)
    age=$(( (now - ts) / 3600 ))
    line="#$num ${age}h · CI $ci · 冲突 $mg · 审查 $rv · $title"
    if [ "$ci" = 红 ] || [ "$mg" = CONFLICTING ] || [ "$age" -gt "$PR_AGE_H" ]; then flag "$line"; else echo "- $line"; fi
  done <<EOF
$prs
EOF
  [ "$npr" -gt "$WIP_PR" ] && flag "待合并 PR $npr 个，超过上限 $WIP_PR" || echo "🟢 待合并 PR $npr / $WIP_PR"

  echo
  echo "## 近 7 天合入但交接记录没提到卡号"
  since=$(date -v-7d +%F 2>/dev/null || date -d '7 days ago' +%F)
  miss=0
  for br in $(gh pr list --state merged --search "merged:>=$since" --limit 50 --json headRefName --jq '.[].headRefName'); do
    card=$(echo "$br" | grep -oE '/[0-9]+[a-z]?' | head -1 | tr -d /)
    [ -z "$card" ] && continue
    if ! grep -rqE "(卡 ?|#)$card" "${HANDOFF_DIR:-docs/交接记录}" 2>/dev/null; then flag "卡 $card（$br）"; miss=$((miss+1)); fi
  done
  [ "$miss" -eq 0 ] && echo "🟢 无"
else
  echo "（gh 不可用或未登录，跳过 PR 检查）"
fi

echo
echo "## 测试库"
if command -v psql >/dev/null; then
  dbs=$(psql -U postgres -d postgres -Atqc "select datname from pg_database where datname like '${TEST_DB_PREFIX:-wy_test_}%'" 2>/dev/null)
  if [ -z "$dbs" ]; then echo "🟢 无残留"; else
    for d in $dbs; do
      card=${d#${TEST_DB_PREFIX:-wy_test_}}
      if git worktree list | grep -qE "[-/]$card( |$)|/$card-"; then echo "- $d（对应 worktree 在）"; else flag "$d 无对应 worktree，疑似残留"; fi
    done
  fi
else echo "（psql 不在 PATH，先 source scripts/dev-env.sh）"; fi

echo
[ "$red" -eq 0 ] && echo "**总体：🟢 健康**" || echo "**总体：🔴 $red 项需要总控处理**"
