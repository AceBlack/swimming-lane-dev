#!/usr/bin/env bash
# 健康度快照（总控用，只读）：主目录、worktree、PR、任务卡停留、待人定、测试库。
# 用法：lane-health.sh [--no-fetch] [--summary]   （在仓库任意目录运行；--no-fetch 不刷新远端）
#   --summary  只输出标题、红黄项和总体一行（总控短会话开局读，D13）；退出码同完整版
# 最后一行"总体"贴进看板的每日健康度表（不用看板文件的项目写进总控交接）。
. "$(dirname "$0")/lib.sh"

nofetch=0; summary=0
for a in "$@"; do
  case "$a" in
    --no-fetch) nofetch=1;;
    --summary) summary=1;;
    -h|--help) sed -n '2,5p' "$0"; exit 0;;
    *) die "未知参数：$a";;
  esac
done
if [ "$summary" = 1 ]; then
  bash "$0" $([ "$nofetch" = 1 ] && echo --no-fetch) | grep -E '^(# |🔴|🟡|\*\*总体)'
  exit "${PIPESTATUS[0]}"
fi

wip=$(cfg WIP '开发=3 待审查=2 待合并=2 会话=6')
WIP_DEV=$(kv "$wip" 开发); WIP_PR=$(( $(kv "$wip" 待审查) + $(kv "$wip" 待合并) ))
PR_AGE_H=$(cfg PR超时 24); ST_AGE_H=$(cfg 状态超时 48); ASK_AGE_H=$(cfg 待人定超时 48)
# --no-fetch：只读快照，不刷新远端（晨报等只读场景用）
[ "$nofetch" = 1 ] || { git remote | grep -qx "$REMOTE" && git fetch -q --prune "$REMOTE" 2>/dev/null; }
red=0; yellow=0
flag() { echo "🔴 $*"; red=$((red+1)); }
warn() { echo "🟡 $*"; yellow=$((yellow+1)); }
gh_ok=0; has_gh && gh_ok=1

echo "# 泳道健康度 $(now_str)"

# ---------- 主目录 ----------
echo; echo "## 主目录（总控）"
mb=$(git -C "$MAIN_WT" rev-parse --abbrev-ref HEAD)
# 主目录只容忍总控专属的卡片、看板、总控交接（总控随后自己提交）
dirty_main=$(git -C "$MAIN_WT" -c core.quotepath=off status --porcelain | awk -v cd="$CARD_DIR/" -v bf="$BOARD_FILE" -v hd="$HANDOFF_DIR/总控/" '
  { f = substr($0, 4); if (index(f, cd) != 1 && f != bf && index(f, hd) != 1 && f != hd) c++ }
  END { print c + 0 }')
[ "$mb" = "$MAIN_BRANCH" ] && echo "🟢 在 $MAIN_BRANCH 上" || flag "主目录在 $mb 上：主目录只给总控用、只停在 ${MAIN_BRANCH}，功能开发挪进 worktree"
[ "$dirty_main" -eq 0 ] && echo "🟢 除卡片 / 看板 / 总控交接外无未提交改动" || flag "主目录有 $dirty_main 个卡片 / 看板 / 总控交接以外的未提交改动"
ahead=$(git -C "$MAIN_WT" rev-list --count "$BASE_REF..$MAIN_BRANCH" 2>/dev/null || echo 0)
[ "$ahead" -gt 0 ] && warn "总控有 $ahead 个提交没推送：git push"

# ---------- worktree ----------
echo; echo "## worktree"
merged_brs=""
[ "$gh_ok" = 1 ] && merged_brs=" $(gh pr list --state merged --limit 200 --json headRefName --jq '.[].headRefName' | xargs) "
dev=0; ro=0
while IFS="$(printf '\t')" read -r wt br; do
  [ "$wt" = "$MAIN_WT" ] && continue
  ln=$(lane_get 泳道 "$wt"); id=$(lane_get 卡号 "$wt"); pr=$(lane_get PR "$wt")
  name=$(basename "$wt")
  if [ "$br" = "(detached)" ]; then
    ro=$((ro+1))
    if [ -n "$pr" ] && [ "$gh_ok" = 1 ]; then
      s=$(gh pr view "$pr" --json state --jq .state 2>/dev/null)
      [ "$s" = OPEN ] && echo "- $name [${ln:-?} PR #$pr]" || flag "${name}：PR #$pr 已 ${s}，${ln:-只读} worktree 该清理（git worktree remove）"
    else echo "- $name [${ln:-detached}]"; fi
    continue
  fi
  if [ "$ln" = 总控 ]; then echo "- $name [$br · 总控 worktree]（不计开发名额）"; continue; fi
  case "$ln" in 审查|验收) ro=$((ro+1));; *) dev=$((dev+1));; esac
  behind=$(git rev-list --count "$br..$BASE_REF" 2>/dev/null || echo ?)
  dirty=$(git -C "$wt" -c core.quotepath=off status --porcelain 2>/dev/null | wc -l | tr -d ' ')
  merges=$(git rev-list --count --merges "$BASE_REF..$br" 2>/dev/null || echo 0)
  line="$name [$br${ln:+ · $ln}] 落后 $behind · 未提交 $dirty · 合主分支 $merges 次"
  # 合入判断看 PR（squash / rebase 合并后分支不是主分支的祖先，不能用 merge-base 判断）；没有 gh 时看卡片状态
  is_merged=0
  in_list "$br" "$merged_brs" && is_merged=1
  [ "$gh_ok" = 0 ] && [ -n "$id" ] && in_list "$(card_field "$id" 状态)" "$DONE_STATUSES" && is_merged=1
  if [ -z "$ln" ]; then flag "$line · 没有 .lane（lane-new.sh <卡号> --here 接管）"
  elif [ "$is_merged" = 1 ]; then
    flag "$line · 已合入未清理：lane-done.sh $id"
  elif [ "$merges" -gt 2 ]; then warn "$line · 反复合主分支：可能在踩热点文件，考虑拆文件或改单写者"
  else echo "- $line"; fi
done < <(git worktree list --porcelain | awk '/^worktree /{w=substr($0,10); b="(detached)"} /^branch /{b=substr($0,19)} /^$/{print w "\t" b} END{if(w!="")print w "\t" b}' | awk '!seen[$0]++')
[ "$dev" -gt "$WIP_DEV" ] && flag "开发 worktree $dev 个，超过上限 ${WIP_DEV}：停止派卡" || echo "🟢 开发 worktree $dev / ${WIP_DEV}（另有只读 $ro 个）"

# ---------- PR ----------
echo; echo "## 打开的 PR"
if [ "$gh_ok" = 1 ]; then
  npr=0
  while IFS="$(printf '\t')" read -r num created mg ci title; do
    [ -z "${num:-}" ] && continue
    npr=$((npr+1)); age=$(hours_since "$created")
    line="#$num ${age:-?}h · CI $ci · 冲突 $mg · $title"
    if [ "$ci" = 红 ]; then flag "$line → 退回原会话修"
    elif [ "$mg" = CONFLICTING ]; then flag "$line → 原会话合主分支解决"
    elif [ -n "$age" ] && [ "$age" -ge "$PR_AGE_H" ]; then flag "$line → 等待超过 ${PR_AGE_H}h：先清它，停止派新卡"
    else echo "- $line"; fi
  done < <(gh pr list --state open --limit 50 --json number,createdAt,mergeable,statusCheckRollup,title \
    --jq '.[] | [.number, .createdAt, .mergeable,
      ([.statusCheckRollup[]? | (.conclusion // .state)] | if length == 0 then "无" elif any(. == "FAILURE" or . == "ERROR" or . == "CANCELLED" or . == "TIMED_OUT") then "红" elif all(. == "SUCCESS" or . == "SKIPPED" or . == "NEUTRAL") then "绿" else "跑" end),
      .title] | @tsv')
  [ "$npr" -gt "$WIP_PR" ] && flag "打开的 PR $npr 个，超过 待审查+待合并 上限 $WIP_PR" || echo "🟢 打开的 PR $npr / $WIP_PR"
else echo "（gh 不可用或未登录，跳过）"; fi

# ---------- 任务卡 ----------
echo; echo "## 任务卡"
nc=0
for id in $(cards_all); do
  st=$(card_field "$id" 状态); t=$(card_field "$id" 状态时间); h=""; [ -n "$t" ] && h=$(hours_since "$t")
  case "$st" in
    开发中|修复中|待审查|待验收|待合并) [ -n "$h" ] && [ "$h" -ge "$ST_AGE_H" ] && { flag "${id}「${st}」已 ${h}h：卡粒度不对或卡住了"; nc=$((nc+1)); };;
    阻塞) warn "$id 阻塞中（${h:-?}h）：$(card_field "$id" 备注)"; nc=$((nc+1));;
    已合并|已交接) [ -f "$MAIN_WT/$HANDOFF_DIR/$id.md" ] || git cat-file -e "$BASE_REF:$HANDOFF_DIR/$id.md" 2>/dev/null || { flag "$id 已合并但没有 $HANDOFF_DIR/$id.md"; nc=$((nc+1)); };;
  esac
done
[ "$nc" -eq 0 ] && echo "🟢 无停留超时、阻塞或缺交接"
bad=$("$(dirname "$0")/lane-board.sh" --check >/dev/null 2>&1; echo $?)
[ "$bad" = 0 ] && echo "🟢 卡片一致性检查通过" || flag "卡片一致性检查有错误：lane-board.sh --check"

# ---------- 待人定 / 补漏 ----------
echo; echo "## 待人定 / 补漏（GitHub Issue）"
if [ "$gh_ok" = 1 ]; then
  na=0
  while IFS="$(printf '\t')" read -r num created title; do
    [ -z "${num:-}" ] && continue; na=$((na+1)); age=$(hours_since "$created")
    if [ -n "$age" ] && [ "$age" -ge "$ASK_AGE_H" ]; then flag "待人定 #$num 已 ${age}h：$title"
    else echo "- 待人定 #$num ${age:-?}h：$title"; fi
  done < <(gh issue list --state open --label 待人定 --limit 50 --json number,createdAt,title --jq '.[] | [.number, .createdAt, .title] | @tsv' 2>/dev/null)
  [ "$na" -eq 0 ] && echo "🟢 没有待人定"
  nb=$(gh issue list --state open --label 补漏 --limit 200 --json number --jq length 2>/dev/null || echo 0)
  [ "${nb:-0}" -gt 0 ] && warn "未处理的补漏 $nb 个：总控分诊成修复卡或关闭"
else echo "（gh 不可用，跳过）"; fi

# ---------- 测试库 ----------
echo; echo "## 测试库"
pfx=$(cfg 测试库前缀 app_test_); dbs=""
case "$(cfg 测试库命令 none)" in
  mysql) dbs=$(mysql -N -e "SHOW DATABASES LIKE '${pfx}%'" 2>/dev/null);;
  psql)  dbs=$(psql -d postgres -Atqc "select datname from pg_database where datname like '${pfx}%'" 2>/dev/null);;
  *) echo "（测试库命令为 none，跳过）";;
esac
for d in $dbs; do
  found=0
  while read -r wt_p; do
    [ -f "$wt_p/.lane" ] && grep -qxF "测试库=$d" "$wt_p/.lane" && { found=1; break; }
  done < <(git worktree list --porcelain | awk '/^worktree /{print substr($0,10)}')
  if [ "$found" = 1 ]; then echo "- ${d}（worktree 在）"; else flag "$d 没有对应的 worktree，疑似残留"; fi
done

echo
if [ "$red" -eq 0 ]; then echo "**总体：🟢 健康$( [ "$yellow" -gt 0 ] && echo "（🟡 $yellow 项留意）")**"
else echo "**总体：🔴 $red 项需要总控处理 · 🟡 $yellow 项留意**"; fi
[ "$red" -eq 0 ]
