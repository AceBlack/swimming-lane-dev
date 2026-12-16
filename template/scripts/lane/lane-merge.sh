#!/usr/bin/env bash
# 低风险卡自动合并（总控用，D4）：逐条核对硬条件，全部满足才合并；任何一条不满足，卡片留在「待合并」等人。
# 用法：lane-merge.sh <卡号> [--dry-run]
#   .lanes 的 @自动合并：off 不做 | dry-run 只报告"本来会合并" | on 真的合并
#   --dry-run 本次强制只报告，不合并
# 退出码：0 已合并并收尾（dry-run 下为"本来会合并"）· 1 条件不满足，交人合并 · 2 用法或环境错误
#         4 已提交合并但未确认完成（如进入合并队列），未收尾
# 低风险判定只认脚本结果，模型不能自行认定。任何查询失败、取值异常一律按"不满足"处理。
. "$(dirname "$0")/lib.sh"

id=""; dry=0
for a in "$@"; do
  case "$a" in
    --dry-run) dry=1;;
    -h|--help) sed -n '2,8p' "$0"; exit 0;;
    --*) die "未知选项：$a";;
    *) [ -z "$id" ] && id="$a" || die "多余参数：$a";;
  esac
done
[ -z "$id" ] && { sed -n '2,8p' "$0"; exit 2; }
[ "$ROOT" = "$MAIN_WT" ] || die "在主目录运行（总控）"
card_exists "$id" || die "没有任务卡 $id"

mode=$(cfg 自动合并 off)
case "$mode" in
  off) echo "ℹ️  @自动合并 为 off，$id 交人合并"; exit 1;;
  dry-run) dry=1;;
  on) ;;
  *) die "@自动合并 只能是 off / dry-run / on，现在是「${mode}」";;
esac

# 同一仓库同时只跑一个 lane-merge，避免并发超出当日限额或交叉合并
# dry-run 只读评估，不加锁；拉取一律进本进程的临时引用（priv_fetch），不写 FETCH_HEAD、不动远端跟踪分支
lock=""
if [ "$dry" = 0 ]; then
  lock="$(git rev-parse --git-common-dir)/lane-merge.lock"
  mkdir "$lock" 2>/dev/null || die "另一个 lane-merge.sh 正在运行（锁：${lock}）；确认没有在跑后可删除该目录"
fi
trap 'priv_cleanup; [ -n "$lock" ] && rmdir "$lock" 2>/dev/null' EXIT

fails=0
pass() { echo "✅ $*"; }
miss() { echo "❌ $*"; fails=$((fails+1)); }
is_uint() { case "$1" in ''|*[!0-9]*) return 1;; *) return 0;; esac; }
US=$(printf '\037')

# ---------- 卡片侧条件 ----------
st=$(card_field "$id" 状态)
[ "$st" = 待合并 ] && pass "状态：待合并" || miss "状态是「${st}」，不是待合并"
risk=$(card_field "$id" 风险)
[ "$risk" = 低 ] && pass "风险：低" || miss "风险是「${risk:-空（按高）}」，只有「低」能自动合并"
flow=$(card_flow "$id")
if ! word_in "$flow" "$FLOWS_ALLOWED"; then miss "流程「${flow}」不认识，只能是：$FLOWS_ALLOWED"
elif [ "$flow" = 严 ]; then miss "流程「严」：永不自动合并，交人合并"
else pass "流程：$flow"; fi
acc=$(card_field "$id" 需验收)
[ "$acc" = 否 ] && pass "不需单卡验收" || miss "需验收是「${acc:-空}」，只有明确写「否」才能自动合并"

# 写代码的代理只认开发 worktree 里开工时的记录；核实不了就不自动合并（避免回退到配置值导致自审）
dev_wt=$(card_field "$id" worktree)
dev_agent=""
if [ -z "$dev_wt" ] || [ ! -f "$dev_wt/.lane" ]; then
  miss "核实不了写代码的代理：卡片 worktree「${dev_wt}」下没有 .lane"
elif [ "$(lane_key_count 卡号 "$dev_wt")" != 1 ] || [ "$(lane_key_count 代理 "$dev_wt")" != 1 ]; then
  miss "卡片 worktree「${dev_wt}」的 .lane 里「卡号」「代理」必须各恰好一行"
elif [ "$(lane_get 卡号 "$dev_wt")" != "$id" ]; then
  miss "卡片 worktree「${dev_wt}」的 .lane 属于卡「$(lane_get 卡号 "$dev_wt")」，不是 $id"
elif [ "$(git -C "$dev_wt" rev-parse --abbrev-ref HEAD 2>/dev/null)" != "$(card_field "$id" 分支)" ]; then
  miss "卡片 worktree「${dev_wt}」当前分支不是卡片分支「$(card_field "$id" 分支)」"
else
  dev_agent=$(lane_get 代理 "$dev_wt")
  agent_valid "$dev_agent" || { miss "开工记录里的代理「${dev_agent}」不是单个合法代理"; dev_agent=""; }
fi
# 开工时固化的流程 / 风险：开工后改卡片降级（标准 → 轻、高 → 低）不算数
# 只有「流程」「风险」两行都不存在的老记录才按旧规则（且不能免审）；缺一行、重复都拦下。开工记录里出现过「严」一律不自动合并
rec_flow=""; rec_risk=""; has_rec=0
if [ -n "$dev_wt" ] && [ -f "$dev_wt/.lane" ]; then
  nf=$(lane_key_count 流程 "$dev_wt"); nr=$(lane_key_count 风险 "$dev_wt")
  awk -F= '$1 == "流程" && $2 == "严"' "$dev_wt/.lane" | grep -q . && miss "开工记录的流程是「严」：永不自动合并"
  if [ "$nf" = 1 ] && [ "$nr" = 1 ]; then
    rec_flow=$(lane_get 流程 "$dev_wt"); rec_risk=$(lane_get 风险 "$dev_wt"); has_rec=1
    [ "$rec_flow" = "$flow" ] || miss "流程与开工记录不一致（开工时「${rec_flow}」，现在「${flow}」）：开工后改流程需人确认"
    [ "$rec_risk" = "$risk" ] || miss "风险与开工记录不一致（开工时「${rec_risk:-空}」，现在「${risk:-空}」）：开工后改风险需人确认"
  elif [ "$nf" != 0 ] || [ "$nr" != 0 ]; then
    miss "开工记录的「流程」「风险」残缺或重复（流程 $nf 行、风险 $nr 行），无法核对"
  fi
fi

# 审查结论必须完整、唯一：<审查代理> 🔴<n> 🟡<n> @<审查时的提交 SHA>
verdict=$(card_field "$id" 审查结论)
# 免审只认开工记录里的「流程=轻 且 风险=低」，且当前卡片也一致；没有开工记录（老 worktree）就不免审
light_skip=0
[ "$flow" = 轻 ] && [ -z "$verdict" ] && [ "$has_rec" = 1 ] && [ "$rec_flow" = 轻 ] && [ "$rec_risk" = 低 ] && [ "$risk" = 低 ] && light_skip=1
[ "$flow" = 轻 ] && [ -z "$verdict" ] && [ "$light_skip" = 0 ] && miss "流程「轻」但开工记录不是「轻 + 风险低」（或没有开工记录），不能免审"
VERDICT_RE='^(claude|codex|antigravity|gemini) 🔴([0-9]+) 🟡([0-9]+) @([0-9a-f]{7,40})$'
reviewer=""; red=""; rev_sha=""
if [ "$light_skip" = 1 ]; then
  pass "流程「轻」：免异构审查（仍要求风险低、检查全绿等其余条件）"
elif ! printf '%s\n' "$verdict" | grep -qE "$VERDICT_RE"; then
  miss "「审查结论」缺失或格式不对：「${verdict}」（应为：codex 🔴0 🟡2 @<审查的提交 SHA>）"
else
  reviewer=$(printf '%s\n' "$verdict" | sed -E "s/$VERDICT_RE/\\1/")
  red=$(printf '%s\n' "$verdict" | sed -E "s/$VERDICT_RE/\\2/")
  rev_sha=$(printf '%s\n' "$verdict" | sed -E "s/$VERDICT_RE/\\4/")
  if [ -z "$dev_agent" ]; then miss "写代码的代理未核实，无法判断是否自审"
  elif [ "$reviewer" = "$dev_agent" ]; then miss "审查代理 $reviewer 就是写代码的代理，属于自审"
  elif [ "$red" != 0 ]; then miss "审查还有 🔴 ${red} 条必须修复"
  else pass "异构审查通过：${verdict}（写代码：${dev_agent:-未核实}）"; fi
fi

# 前置卡只认真正合并过的状态（取消不算）
for d in $(card_list_field "$id" 依赖); do
  ds=$(card_field "$d" 状态)
  in_list "${ds:-无}" "已合并 已交接" || miss "前置卡 $d 状态「${ds:-找不到}」，不是已合并 / 已交接"
done

# ---------- PR 侧条件（需要 gh） ----------
pr_raw=$(card_field "$id" PR); pr="${pr_raw#\#}"
br=$(card_field "$id" 分支)
head=""; m_title=""
if ! is_uint "$pr" || [ "$pr" = 0 ]; then
  miss "卡片 PR 字段「${pr_raw}」不是单个 PR 号（如 #12）"
elif ! has_gh; then
  miss "没有可用的 gh，无法确认 CI 和改动范围，交人合并"
else
  meta=$(gh pr view "$pr" --json number,state,isDraft,additions,deletions,changedFiles,mergeStateStatus,headRefName,baseRefName,headRefOid,labels,title \
    --jq '[.number, .state, .isDraft, .additions, .deletions, .changedFiles, .mergeStateStatus, .headRefName, .baseRefName, .headRefOid, ([.labels[].name] | join(",")), .title] | map(tostring) | join("\u001f")' 2>/dev/null)
  rc=$?
  if [ "$rc" -ne 0 ] || [ -z "$meta" ]; then
    miss "查询 PR #$pr 失败（gh 返回 ${rc}）"
  else
    IFS="$US" read -r m_num m_state m_draft m_add m_del m_files m_mss m_headref m_base m_head m_labels m_title <<< "$meta"
    [ "$m_num" = "$pr" ] && pass "PR #$pr" || miss "gh 返回的 PR 号「${m_num}」与卡片 #$pr 不一致"
    [ "$m_state" = OPEN ] && pass "PR 打开中" || miss "PR 状态是「${m_state}」"
    [ "$m_draft" = false ] && pass "非草稿" || miss "草稿状态是「${m_draft}」，不是明确的 false"
    case ",$m_labels," in *",BREAKING,"*) miss "PR 带 BREAKING 标签（破坏性契约变更）";; *) pass "无 BREAKING 标签";; esac
    if [ -n "$br" ] && [ "$m_headref" = "$br" ]; then pass "PR 来源分支 = 卡片分支 $br"; else miss "PR 来源分支「${m_headref}」与卡片分支「${br}」不一致"; fi
    [ "$m_base" = "$MAIN_BRANCH" ] && pass "目标分支 $MAIN_BRANCH" || miss "PR 目标分支是「${m_base}」，不是 $MAIN_BRANCH"
    if echo "$m_head" | grep -qE '^[0-9a-f]{40}$'; then head="$m_head"; else miss "PR head 提交「${m_head}」不合法"; fi
    if [ -n "$head" ] && [ -n "$rev_sha" ]; then
      case "$head" in "$rev_sha"*) pass "审查的提交就是 PR 当前 head（${rev_sha}）";;
        *) miss "PR 当前 head $(echo "$head" | cut -c1-12) 不是审查过的提交 ${rev_sha}（审查后又有推送，需复审）";; esac
    fi
    limit=$(kv "$(cfg 自动合并上限 '行数=400 每日=5')" 行数); limit=${limit:-400}
    if is_uint "$m_add" && is_uint "$m_del"; then
      lines=$((m_add + m_del))
      [ "$lines" -le "$limit" ] && pass "改动 $lines 行（上限 ${limit}）" || miss "改动 $lines 行，超过上限 $limit"
    else miss "改动行数取值异常（增「${m_add}」删「${m_del}」）"; fi
    [ "$m_mss" = CLEAN ] && pass "与主分支同步且可合并（CLEAN）" || miss "合并状态是「${m_mss}」，不是 CLEAN（落后主分支、有冲突或检查未过）"
    if gh pr checks "$pr" >/dev/null 2>&1; then pass "检查全部通过"; else miss "检查未全部通过（失败、仍在跑或查询失败）"; fi

    # 改动文件：在本地按 head 提交算，改名的新旧两个路径都核对；文件数必须与 GitHub 一致
    if [ -n "$head" ]; then
      r_pr=$(priv_fetch "pull/$pr/head" pr); r_main=$(priv_fetch "$MAIN_BRANCH" main)
      if [ -n "$r_pr" ] && [ -n "$r_main" ] && [ "$(git rev-parse "$r_pr" 2>/dev/null)" = "$head" ]; then
        # -z：路径原样输出（含制表符、引号、反斜杠也不加引号）；改名 / 复制条目带新旧两个路径
        nsf=$(mktemp)
        git diff -z --name-status -M "$r_main...$head" > "$nsf" 2>/dev/null; nrc=$?
        hi="$(cfg 高风险路径) $(rule '!只增')"; hits=""; cnt=0
        if [ "$nrc" -eq 0 ]; then
          while IFS= read -r -d '' s; do
            cnt=$((cnt + 1))
            IFS= read -r -d '' p1 || { nrc=9; break; }
            match "$p1" "$hi" && hits="$hits $p1"
            case "$s" in R*|C*) IFS= read -r -d '' p2 || { nrc=9; break; }; match "$p2" "$hi" && hits="$hits $p2";; esac
          done < "$nsf"
        fi
        rm -f "$nsf"
        if [ "$nrc" -ne 0 ]; then miss "本地计算改动文件失败"
        elif ! is_uint "$m_files" || [ "$cnt" != "$m_files" ]; then miss "本地改动文件数 $cnt 与 GitHub 的「${m_files}」不一致，无法确认改动范围"
        elif [ -n "$hits" ]; then miss "改到高风险路径 / 只增路径：${hits# }"
        else pass "未改高风险路径 / 只增路径（$cnt 个文件）"; fi
      else
        miss "取不到 PR #$pr 的 head 提交（git fetch pull/$pr/head 失败或与 gh 不一致）"
      fi
    fi
  fi
fi

# ---------- 当日限额（锁内刷新主干再计数，按本机时区的自然日） ----------
# 有已提交但未确认完成的合并（如进入合并队列）时，暂停一切自动合并，等人确认并用 lane-done.sh 收尾（会清掉记录）
pending_file=$(merge_pending_file)
if [ -e "$pending_file" ] && { [ ! -f "$pending_file" ] || [ ! -r "$pending_file" ]; }; then
  miss "无法读取待确认记录 ${pending_file}，暂停自动合并"
elif [ -s "$pending_file" ]; then
  miss "有未确认完成的自动合并（$(tr '\n' ' ' < "$pending_file" | sed 's/ $//')），暂停自动合并；确认后对相应卡运行 lane-done.sh"
fi
per_day=$(kv "$(cfg 自动合并上限 '行数=400 每日=5')" 每日); per_day=${per_day:-5}
today_d=$(date '+%Y-%m-%d')
count_ref=""
if git remote | grep -qx "$REMOTE"; then
  r_cnt=$(priv_fetch "$MAIN_BRANCH" count) && count_ref=$(git rev-parse -q --verify "$r_cnt" 2>/dev/null)
  [ -z "$count_ref" ] && miss "刷新 $REMOTE/$MAIN_BRANCH 失败，无法确认今日已自动合并数"
else
  count_ref=$(git rev-parse -q --verify "$MAIN_BRANCH" 2>/dev/null) || miss "找不到主分支 $MAIN_BRANCH"
fi
if [ -n "$count_ref" ]; then
  log=$(git log "$count_ref" --since="$today_d 00:00" --grep='\[自动合并\]' --format=%H 2>/dev/null); lrc=$?
  if [ "$lrc" -ne 0 ]; then miss "读取今日合并记录失败"
  else
    today=$(printf '%s\n' "$log" | grep -c .)
    [ "$today" -lt "$per_day" ] && pass "今日已自动合并 $today 个（上限 ${per_day}）" || miss "今日已自动合并 $today 个，达到上限 $per_day"
  fi
fi

echo
if [ "$fails" -gt 0 ]; then
  echo "⏸  $id 有 $fails 项不满足，留在「待合并」交人合并"
  exit 1
fi
if [ "$dry" = 1 ]; then
  echo "🟡 dry-run：${id}（PR #${pr}）满足全部条件，本来会自动合并；未动手"
  exit 0
fi

gh pr merge "$pr" --squash --match-head-commit "$head" --subject "$m_title (#$pr) [自动合并]" \
  || die "合并 PR #$pr 失败（可能刚有新提交或状态变化），卡片仍为待合并"
# 确认真的合并了（开了合并队列时 gh 可能只是入队）再收尾，否则不动 worktree
post=$(gh pr view "$pr" --json state --jq .state 2>/dev/null); prc=$?
if [ "$prc" -ne 0 ] || [ "$post" != MERGED ]; then
  echo "$pr $id" >> "$pending_file" || die "PR #$pr 已提交合并但未确认完成，且写入待确认记录 $pending_file 失败；请立即人工核对，并暂停自动合并（@自动合并 off）"
  echo "⏳ 已提交合并 PR #${pr}，但状态是「${post:-查不到}」，尚未确认合并完成；不收尾。合并完成后运行 lane-done.sh $id"
  exit 4
fi
echo "✅ 已自动合并 PR #$pr"
"$(dirname "$0")/lane-done.sh" "$id" --merged --pr "$pr"
