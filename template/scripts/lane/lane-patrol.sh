#!/usr/bin/env bash
# 巡检（总控用，D6 / D10）：按拉动顺序（合并 → 审查 → 修复 → 验收 → 开发 → 派新卡）算出下一步，输出精简的行动清单。
# 短会话总控每次只读这份输出，不读看板全文、需求矩阵等大文件。
# 用法：lane-patrol.sh            只出计划：不改卡片、不建 worktree、不加锁、不写 FETCH_HEAD / 远端跟踪分支
#       lane-patrol.sh --apply    动手：待合并卡按 @自动合并 执行 lane-merge.sh；合并后重算名额，再对候选卡执行 lane-new.sh
# 派审、退回修复、开会话这些要经 Agent HUD 的动作由总控按清单去做，脚本只给出对象、命令和要记录的字段。
. "$(dirname "$0")/lib.sh"

apply=0
for a in "$@"; do
  case "$a" in
    --apply) apply=1;;
    -h|--help) sed -n '2,7p' "$0"; exit 0;;
    *) die "未知参数：$a";;
  esac
done
[ "$ROOT" = "$MAIN_WT" ] || die "在主目录运行（总控）"
here="$(dirname "$0")"

# --apply 同时只允许一个，避免两个巡检各占最后一个名额
lock=""
if [ "$apply" = 1 ]; then
  lock="$(git rev-parse --git-common-dir)/lane-patrol.lock"
  mkdir "$lock" 2>/dev/null || die "另一个巡检（--apply）正在运行（锁：${lock}）；确认没有在跑后可删除该目录"
fi
trap 'priv_cleanup; [ -n "$lock" ] && rmdir "$lock" 2>/dev/null' EXIT

wip=$(cfg WIP '开发=3 待审查=2 待合并=2 会话=6')
WIP_DEV=$(kv "$wip" 开发); WIP_REV=$(kv "$wip" 待审查); WIP_MRG=$(kv "$wip" 待合并); WIP_SES=$(kv "$wip" 会话)
ST_AGE_H=$(cfg 状态超时 48); PR_AGE_H=$(cfg PR超时 24)
away=$(cfg 离开模式 off); away_lanes=$(cfg 离开不派泳道 '契约 架构 需求')

regroup() {
  L_mrg=""; L_rev=""; L_fix=""; L_acc=""; L_dev=""; L_rdy=""; L_blk=""
  local c
  for c in $(cards_all); do
    case "$(card_field "$c" 状态)" in
      待合并) L_mrg="$L_mrg $c";; 待审查) L_rev="$L_rev $c";; 修复中) L_fix="$L_fix $c";;
      待验收) L_acc="$L_acc $c";; 开发中) L_dev="$L_dev $c";; 就绪) L_rdy="$L_rdy $c";; 阻塞) L_blk="$L_blk $c";;
    esac
  done
}
n_of() { set -- $1; echo $#; }
head_of() { review_target_sha "$1"; }   # 与 lane-review.sh 审查的是同一个提交（有远端取远端分支）
at_sha() { case "$1" in *@*) echo "${1##*@}";; esac; }   # "codex 🔴0 🟡1 @abc123" → abc123
starts() { [ -n "$1" ] && [ -n "$2" ] && case "$1" in "$2"*) return 0;; esac; return 1; }
regroup
# --apply 时把失败 / 待确认 / 告警写进本地巡检日志（不进 git），晨报按时间读取，人早上才看得到夜里发生了什么
plog="$(git rev-parse --git-common-dir)/lane-patrol.log"
say() {
  echo "$*"
  if [ "$apply" = 1 ]; then case "$*" in "- ❌"*|"- ⏳"*|"- ⚠️"*) printf '%s\t%s\n' "$(now_str)" "$*" >> "$plog";; esac; fi
}

echo "# 巡检 $(now_str)$( [ "$apply" = 1 ] && echo "（--apply）" || echo "（只出计划）")"
[ "$away" = on ] && echo "> 离开模式：不派 antigravity 的卡，也不派这些泳道：${away_lanes}"

# ---------- 1. 合并 ----------
echo; echo "## 1. 合并（待合并 $(n_of "$L_mrg")，@自动合并 $(cfg 自动合并 off)）"
a_merged=0; a_canmerge=0
for c in $L_mrg; do
  if [ "$apply" = 1 ]; then out=$("$here/lane-merge.sh" "$c" 2>&1); rc=$?
  else out=$("$here/lane-merge.sh" "$c" --dry-run 2>&1); rc=$?; fi
  why=$(printf '%s\n' "$out" | grep -m1 -E '^(❌|ℹ️)' | sed -E 's/^(❌|ℹ️) *//')
  case "$rc" in
    0) if printf '%s\n' "$out" | grep -q '^✅ 已自动合并 PR #'; then echo "- ✅ $c 已自动合并"; a_merged=$((a_merged+1))
       else echo "- 🟡 $c 满足自动合并条件（dry-run，未动手）"; a_canmerge=$((a_canmerge+1)); fi;;
    1) echo "- ⏸ $c 交人合并：${why:-条件不满足}";;
    4) say "- ⏳ $c 已提交合并但未确认完成：确认后运行 lane-done.sh $c";;
    *) say "- ❌ $c 自动合并出错：$(printf '%s\n' "$out" | tail -1)";;
  esac
done
[ -z "$L_mrg" ] && echo "- 无"
pf=$(merge_pending_file); [ -s "$pf" ] && say "- ⚠️ 有未确认完成的自动合并（$(tr '\n' ' ' < "$pf" | sed 's/ $//')），自动合并已暂停"
[ "$apply" = 1 ] && [ "$a_merged" -gt 0 ] && regroup   # 合并腾出了名额，后面按最新状态算

# ---------- 2. 审查 ----------
echo; echo "## 2. 审查（待审查 $(n_of "$L_rev")）"
a_review=0
for c in $L_rev; do
  h=$(head_of "$c"); h12=$(echo "$h" | cut -c1-12)
  v=$(card_field "$c" 审查结论); vsha=$(at_sha "$v")
  dev_a=$(card_dev_agent "$c"); rv=$(review_agent_for "$dev_a")
  if [ "$(card_flow "$c")" = 轻 ] && [ -z "$v" ]; then
    kr=$(kickoff_rec "$c")   # 与合并共用的开工记录校验
    if [ "$kr" = "$(printf '轻\t低')" ] && [ "$(card_field "$c" 风险)" = 低 ]; then
      nx=待合并; [ "$(card_field "$c" 需验收)" = 是 ] && nx=待验收
      echo "- 免审 ${c}：流程「轻」且风险低，核对 lane-check 与 CI 后 lane-status.sh $c $nx"; continue
    fi
    echo "- ⚠️ $c 标了流程「轻」，但开工记录不是「轻 + 风险低」（或卡片风险不是低）：按标准流程派审"
  fi
  if [ -n "$v" ] && starts "$h" "$vsha"; then echo "- $c 已有对当前提交的审查结论「${v}」：按结论改状态（有 🔴 → 修复中，否则 → 待验收 / 待合并）"; continue; fi
  d=$(card_field "$c" 审查派发); dsha=$(at_sha "$d")
  if starts "$h" "$dsha"; then echo "- $c 审查进行中（${d}），等结论，不重复派"; continue; fi
  [ -n "$v" ] && note="（旧结论针对 ${vsha}，审后有新提交，需重新审）" || note=""
  [ -z "$h" ] && { echo "- ⚠️ $c 取不到审查目标（分支「$(card_field "$c" 分支)」在远端 / 本地都找不到），无法派审"; continue; }
  echo "- 派审 $c → ${rv}${note}：lane-review.sh $(card_field "$c" 分支) --engine print，分隔线后的提示词经 Agent HUD send_message 发给 ${rv} 的常驻会话（写明只读 worktree 路径）；派出后按 lane-review 输出的「审查的提交」记录 lane-status.sh $c 待审查 \"审查派发=$rv @<审查的提交>\"（当前应为 @${h12}）"
  a_review=$((a_review+1))
done
[ -z "$L_rev" ] && echo "- 无"

# ---------- 3. 修复 ----------
echo; echo "## 3. 修复（修复中 $(n_of "$L_fix")）"
for c in $L_fix; do
  h=$(head_of "$c"); v=$(card_field "$c" 审查结论); vsha=$(at_sha "$v"); fsha=$(at_sha "$(card_field "$c" 退修派发)")
  if [ -z "$h" ]; then echo "- ⚠️ $c 取不到当前提交（分支「$(card_field "$c" 分支)」在远端 / 本地都找不到），跳过"
  elif [ -z "$vsha" ]; then echo "- ⚠️ $c 修复中但没有带提交的审查结论：查看原因"
  elif [ -n "$h" ] && ! starts "$h" "$vsha"; then echo "- 送审 ${c}：修复后已有新提交，开发会话确认修完后 lane-status.sh $c 待审查，重新派审"
  elif [ "$fsha" = "$vsha" ]; then echo "- $c 修复进行中（已退回 $(card_dev_agent "$c")），等开发会话"
  else echo "- 退修 ${c}：把审查结论经 Agent HUD 发给 $(card_dev_agent "$c") 会话（$(card_field "$c" worktree)）；发出后记录 lane-status.sh $c 修复中 \"退修派发=@$vsha\""; fi
done
[ -z "$L_fix" ] && echo "- 无"

# ---------- 4. 验收 ----------
echo; echo "## 4. 验收（待验收 $(n_of "$L_acc")）"
for c in $L_acc; do
  t=$(card_field "$c" PR | tr -d '# '); [ -z "$t" ] && t=$(card_field "$c" 分支)
  echo "- 验收 ${c}：lane-new.sh --accept $t 后开验收会话"
done
[ -z "$L_acc" ] && echo "- 无"

# ---------- 5. 开发 ----------
echo; echo "## 5. 开发（开发中 $(n_of "$L_dev")）"
for c in $L_dev; do
  t=$(card_field "$c" 状态时间); h=""; [ -n "$t" ] && h=$(hours_since "$t")
  if [ -n "$h" ] && [ "$h" -ge "$ST_AGE_H" ]; then echo "- ⚠️ $c 开发中已 ${h}h，超过 ${ST_AGE_H}h：查看会话是否卡住"
  else echo "- ${c}（$(card_agent "$c")，${h:-?}h）"; fi
done
[ -z "$L_dev" ] && echo "- 无"

# ---------- 6. 派新卡 ----------
dev_n=$(( $(n_of "$L_dev") + $(n_of "$L_fix") )); rev_n=$(( $(n_of "$L_rev") + $(n_of "$L_acc") )); mrg_n=$(n_of "$L_mrg")
ses_n=$(( $(git worktree list --porcelain | grep -c '^worktree ') - 1 ))
echo; echo "## 6. 派新卡（开发 $dev_n/$WIP_DEV · 待审查 $rev_n/$WIP_REV · 待合并 $mrg_n/$WIP_MRG · 会话 $ses_n/${WIP_SES}）"
stale=""
for c in $L_rev $L_acc $L_mrg; do
  t=$(card_field "$c" 状态时间); h=""; [ -n "$t" ] && h=$(hours_since "$t")
  [ -n "$h" ] && [ "$h" -ge "$PR_AGE_H" ] && stale="$stale $c(${h}h)"
done
slots=0; a_dispatch=0
# 候选卡必须已在主干：有远端时只读拉一次主干（私有引用），拉不到就本轮不派新卡
patrol_base="$BASE_REF"; base_ok=1
if git remote | grep -qx "$REMOTE"; then
  if r_pb=$(priv_fetch "$MAIN_BRANCH" pbase); then patrol_base=$(git rev-parse -q --verify "$r_pb")
  else base_ok=0; fi
fi
if [ "$base_ok" = 0 ]; then
  echo "- ⚠️ 拉取 ${REMOTE}/${MAIN_BRANCH} 失败：无法确认卡片是否已入主干，本轮不派新卡"
elif [ "$rev_n" -ge "$WIP_REV" ] || [ "$mrg_n" -ge "$WIP_MRG" ]; then
  echo "- 下游已满（拉动原则）：先清审查 / 合并，不派新卡"
elif [ -n "$stale" ]; then
  echo "- 有等待超过 ${PR_AGE_H}h 的卡：${stale# }，先清它们，不派新卡"
elif [ "$ses_n" -ge "$WIP_SES" ]; then
  echo "- 打开的 worktree / 会话已 $ses_n 个，达到上限 ${WIP_SES}：先收尾归档，不派新卡"
else
  slots=$((WIP_DEV - dev_n)); [ $((WIP_SES - ses_n)) -lt "$slots" ] && slots=$((WIP_SES - ses_n))
  [ "$slots" -lt 0 ] && slots=0
  [ "$slots" = 0 ] && echo "- 开发名额已满"
  for c in $L_rdy; do
    [ "$a_dispatch" -ge "$slots" ] && break
    ok_dep=1
    for d in $(card_list_field "$c" 依赖); do in_list "$(card_field "$d" 状态)" "已合并 已交接" || { ok_dep=0; break; }; done
    [ "$ok_dep" = 0 ] && { echo "- ${c}：前置卡未合并，跳过"; continue; }
    if ! git cat-file -e "$patrol_base:$CARD_DIR/$c.md" 2>/dev/null; then echo "- ${c}：卡片还没合入主干，待总控提交推送后再派"; continue; fi
    ag=$(card_agent "$c"); ln=$(card_field "$c" 泳道)
    if [ "$away" = on ] && [ "$ag" = antigravity ]; then echo "- ${c}：离开模式下不派 antigravity，留到人在时"; continue; fi
    if [ "$away" = on ] && in_list "$ln" "$away_lanes"; then echo "- ${c}：离开模式下不派「${ln}」泳道的卡，留到人在时"; continue; fi
    if [ "$apply" = 1 ]; then
      if o=$("$here/lane-new.sh" "$c" 2>&1); then echo "- ✅ 已开工 ${c}（${ag}，档位 $(card_tier "$c")）：有该卡的现成会话就复用，否则经 Agent HUD 在 $(card_field "$c" worktree) 开会话，第一句「开工」"
      else
        say "- ❌ $c 开工失败：$(printf '%s\n' "$o" | grep -m1 '❌' | sed 's/^❌ *//')"
        # 已建 worktree 只是卡片没提交：它已占名额，本轮停止派卡，留给人补提交
        if [ -d "$(card_wt_path "$c")" ]; then
          say "- ⚠️  $c 已部分开工，本轮不再派卡：$(printf '%s\n' "$o" | grep -m1 'worktree 已建' | sed 's/^❌ *//')"; break
        fi
        continue
      fi
    else echo "- 可派 ${c}（${ag}，档位 $(card_tier "$c")）：lane-new.sh $c"; fi
    a_dispatch=$((a_dispatch+1))
  done
  [ -z "$L_rdy" ] && echo "- 没有就绪的卡"
fi

# ---------- 7. 等人 ----------
echo; echo "## 7. 等人"
for c in $L_blk; do echo "- $c 阻塞：$(card_field "$c" 备注)"; done
[ -z "$L_blk" ] && echo "- 没有阻塞的卡"

echo
echo "巡检小结：已自动合并 $a_merged · 可自动合并 $a_canmerge · 派审 $a_review · 修复 $(n_of "$L_fix") · 验收 $(n_of "$L_acc") · 派卡 $a_dispatch/$slots · 阻塞 $(n_of "$L_blk")"
