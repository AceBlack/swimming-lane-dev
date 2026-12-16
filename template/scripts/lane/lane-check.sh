#!/usr/bin/env bash
# 泳道隔离检查：本分支（相对主分支的分叉点）+ 工作区/暂存区的改动，是否都落在泳道 / 卡片允许的范围内。
#
# 用法：
#   lane-check.sh                      读本 worktree 的 .lane（检查已提交 + 暂存 + 未暂存 + 未跟踪）
#   lane-check.sh --staged             只检查已提交 + 暂存区（pre-commit 钩子用，不被无关未跟踪文件误拦）
#   lane-check.sh --card <卡号>        泳道和【可改】从任务卡读
#   lane-check.sh <泳道> [可改路径…]   手工指定
#   lane-check.sh --ci [--lane <泳道>] CI 用：卡号从分支名取（LANE_BRANCH），取不到再用 --lane（来自 PR 标签 lane:<泳道>）
# 环境变量：LANE_BASE（对比基线）· LANE_BRANCH（CI 里的分支名）· LANE_FILE（规则文件）
# 退出码：0 通过（可有告警）· 1 有越界 · 2 用法或环境错误
. "$(dirname "$0")/lib.sh"

mode=auto lane="" card="" card_pats="" ci=0 staged=0
while [ $# -gt 0 ]; do
  case "$1" in
    --staged) staged=1; shift ;;
    --card) card="${2:-}"; [ -z "$card" ] && die "用法：--card <卡号>"; mode=card; shift 2 ;;
    --ci) ci=1; mode=ci; shift ;;
    --lane) lane="${2:-}"; [ -z "$lane" ] && die "用法：--lane <泳道>"; shift 2 ;;
    -h|--help) sed -n '2,12p' "$0"; exit 0 ;;
    --*) die "未知选项：$1" ;;
    *)
      if [ -z "$lane" ]; then lane="$1"; mode=manual; shift
      else card_pats="${card_pats:+$card_pats }$1"; shift; fi
      ;;
  esac
done

branch="${LANE_BRANCH:-$(git rev-parse --abbrev-ref HEAD)}"
# 首次接入：基线上还没有 .lanes（这次提交 / PR 就是在装标准），不做检查
# 「没有」要确认是真的没有：ls-tree 成功且输出为空；读取失败不当作首次接入
if git rev-parse -q --verify "$BASE_REF" >/dev/null; then
  bl=$(git -C "$ROOT" ls-tree --name-only "$BASE_REF" -- .lanes 2>/dev/null) || die "读取基线 $BASE_REF 的文件列表失败，不检查也不放行"
fi
if git rev-parse -q --verify "$BASE_REF" >/dev/null && [ -z "$bl" ]; then
  echo "ℹ️  $BASE_REF 上还没有 .lanes：视为接入多泳道标准的提交，跳过检查"; exit 0
fi
if ! git rev-parse -q --verify HEAD >/dev/null; then echo "ℹ️  仓库还没有提交，跳过检查"; exit 0; fi
# v1 → v3 升级豁免（只此一次）：基线 .lanes 还没有任何 @ 配置、本次要提交 / 合入的 .lanes 引入了 @ 配置、改动文件全在白名单内
# 「本次的 .lanes」按检查对象取：CI 看 HEAD，提交钩子（--staged）看暂存区，其余看工作区；任何差异查询失败都不豁免
if [ "$ci" = 1 ]; then new_lanes=$(git show HEAD:.lanes 2>/dev/null)
elif [ "$staged" = 1 ]; then new_lanes=$(git show :.lanes 2>/dev/null)
else new_lanes=$(cat "$RULES" 2>/dev/null); fi
base_lanes=""; base_read=0
git cat-file -e "$BASE_REF:.lanes" 2>/dev/null && base_lanes=$(git show "$BASE_REF:.lanes" 2>/dev/null) && base_read=1
if [ "$base_read" = 1 ] && ! printf '%s\n' "$base_lanes" | grep -q '^@' \
   && printf '%s\n' "$new_lanes" | grep -q '^@'; then
  ub=$(git merge-base HEAD "$BASE_REF" 2>/dev/null) || ub=""
  uq=1
  ufiles=$( {
    [ -n "$ub" ] && { git -c core.quotepath=off diff --no-renames --name-only "$ub" HEAD || echo "__查询失败__"; }
    if [ "$ci" = 0 ]; then
      git -c core.quotepath=off diff --cached --no-renames --name-only HEAD || echo "__查询失败__"
      if [ "$staged" = 0 ]; then
        git -c core.quotepath=off diff --no-renames --name-only HEAD || echo "__查询失败__"
        git -c core.quotepath=off ls-files --others --exclude-standard || echo "__查询失败__"
      fi
    fi
  } | awk 'NF && !seen[$0]++')
  [ -z "$ub" ] && uq=0
  printf '%s\n' "$ufiles" | grep -qx "__查询失败__" && uq=0
  printf '%s\n' "$ufiles" | grep -Fxq ".lanes" || uq=0      # .lanes 本身必须在这次改动里（精确匹配）
  uout=""
  while IFS= read -r f; do [ -z "$f" ] && continue; [ "$f" = "__查询失败__" ] && continue; match "$f" "$UPGRADE_WHITELIST" || uout="$uout $f"; done <<EOF
$ufiles
EOF
  if [ "$uq" = 1 ] && [ -z "$uout" ]; then
    echo "ℹ️  基线 .lanes 还没有 v3 配置、本次引入了 v3 配置，且改动全在升级白名单内：视为 v1 → v3 升级接入，跳过检查"; exit 0
  fi
  [ "$uq" = 1 ] || echo "⚠️  看起来是 v1 → v3 升级接入，但改动查询失败或这次没有改 .lanes，不豁免"
  [ -n "$uout" ] && echo "⚠️  看起来是 v1 → v3 升级接入，但这些文件不在升级白名单内，不豁免：${uout# }"
fi
in_main_wt=0; [ "$ROOT" = "$MAIN_WT" ] && in_main_wt=1

if [ "$ci" = 1 ]; then
  card=$(card_id_from_branch "$branch")
  [ -n "$card" ] && ! card_exists "$card" && { echo "⚠️  分支里的卡号 $card 没有对应任务卡"; card=""; }
  [ -z "$card" ] && [ -z "$lane" ] && die "无法确定泳道：分支 $branch 不含卡号，PR 也没有 lane:<泳道> 标签"
elif [ "$mode" = auto ]; then
  lane=$(lane_get 泳道); card=$(lane_get 卡号)
  if [ -z "$lane" ]; then
    if [ "$in_main_wt" = 1 ] && [ "$branch" = "$MAIN_BRANCH" ]; then lane=总控
    else die "本 worktree 没有 .lane：由总控运行 scripts/lane/lane-new.sh <卡号> --here 接管，或手工指定泳道"; fi
  fi
fi
if [ -n "$card" ]; then
  [ -z "$lane" ] && lane=$(card_field "$card" 泳道)
  [ -z "$card_pats" ] && card_pats=$(card_field "$card" 可改)
  [ -z "$card_pats" ] && card_pats=$(lane_get 可改)
fi
lane_exists "$lane" || die "规则文件里没有泳道「${lane}」，可选：$(lanes_all | tr '\n' ' ')"

lane_pats=$(rule "$lane"); card_first=$(cfg 卡片范围优先 off)
common_pats=$(rule '!公共'); deny_pats=$(rule '!禁止'); except_pats=$(rule '!禁止例外')
addonly_pats=$(rule '!只增'); owner_pats=$(rule '!总控专属')
# 总控在主目录直推主分支：只放行基线 .lanes 的 !总控专属（不读本次改过的 .lanes，免得同一提交先扩清单再直推）
direct=0; direct_pats=""
if [ "$ci" = 0 ] && [ "$in_main_wt" = 1 ] && [ "$branch" = "$MAIN_BRANCH" ] && [ "$lane" = 总控 ]; then
  direct=1
  # 直推不经 CI，只靠这里：基线规则读不到就不放行
  [ "$base_read" = 1 ] || die "主目录直推 ${MAIN_BRANCH}：读不到基线 $BASE_REF 的 .lanes，不放行（先 git fetch，或改走 worktree + PR）"
  direct_pats=$(printf '%s\n' "$base_lanes" | awk '{ sub(/[ \t]+#.*$/, "") } $1 == "!总控专属" { $1 = ""; sub(/^[ \t]+/, ""); print; exit }')
fi

fail=0; warn=0
ok()  { echo "✅ $*"; }
bad() { echo "❌ $*"; fail=$((fail+1)); }
wrn() { echo "⚠️  $*"; warn=$((warn+1)); }

echo "== 泳道隔离检查：$lane${card:+ · $card} @ $(basename "$ROOT") =="

# 1. 位置：开发泳道不能在主目录干活
if [ "$ci" = 0 ]; then
  if [ "$in_main_wt" = 1 ]; then
    case "$lane" in 总控|审查|验收) ok "在主目录（$lane 允许）";; *) bad "在主目录里做「${lane}」：开发泳道必须用独立 worktree（lane-new.sh）";; esac
  else ok "在独立 worktree"; fi
fi

# 2. 分支命名：<类型>/<卡号>-<英文短名>
if echo "$branch" | grep -qE "^(feat|fix|docs|test|refactor|perf|build|chore|ci)/($CARD_RE)-[a-z0-9-]+$"; then ok "分支名 $branch"
elif [ "$branch" = "$MAIN_BRANCH" ]; then
  case "$lane" in 总控) ok "分支 $MAIN_BRANCH";; *) bad "在 $MAIN_BRANCH 上做「${lane}」";; esac
elif [ "$lane" = 总控 ] && echo "$branch" | grep -qE "^chore/board-[a-z0-9-]+$"; then
  ok "总控看板分支 $branch"
elif [ "$branch" = HEAD ]; then
  case "$lane" in 审查|验收) ok "detached（$lane 只读）";; *) wrn "detached HEAD";; esac
else wrn "分支名 $branch 不符合 <类型>/<卡号>-<英文短名>"; fi

# 3. 提交钩子
if [ "$ci" = 0 ] && [ -d "$ROOT/.githooks" ] && [ -z "$(git config core.hooksPath 2>/dev/null)" ]; then
  wrn "未启用提交钩子：git config core.hooksPath .githooks"; fi

# 4. 与基线的距离
if git rev-parse -q --verify "$BASE_REF" >/dev/null; then
  behind=$(git rev-list --count "HEAD..$BASE_REF")
  [ "$behind" -gt "$(cfg 落后告警 20)" ] && wrn "落后 $BASE_REF $behind 个提交：git fetch && git merge $BASE_REF"
  base=$(git merge-base HEAD "$BASE_REF")
else wrn "找不到基线 ${BASE_REF}，只检查工作区"; base=HEAD; fi
# 只读泳道的 worktree 停在被审 PR 的提交上，已提交的内容不算它的改动，只查工作区
is_readonly_lane "$lane" && base=HEAD

# 5. 收集改动
QF="$(printf 'X\t__查询失败__')"
changes=$( {
  git -c core.quotepath=off diff --no-renames --name-status "$base" HEAD || echo "$QF"
  if [ "$ci" = 0 ]; then
    git -c core.quotepath=off diff --cached --no-renames --name-status HEAD || echo "$QF"
    if [ "$staged" = 0 ]; then
      git -c core.quotepath=off diff --no-renames --name-status HEAD || echo "$QF"
      { git -c core.quotepath=off ls-files --others --exclude-standard || echo "__查询失败__"; } | sed 's/^/A	/'
    fi
  fi
} | awk -F'\t' 'NF >= 2 && !seen[$2]++ { print substr($1, 1, 1) "\t" $2 }')

n=0; out=0
while IFS="$(printf '\t')" read -r st f; do
  [ -z "${f:-}" ] && continue
  if [ "$f" = "__查询失败__" ]; then bad "读取改动列表失败，无法检查"; out=$((out+1)); continue; fi
  n=$((n+1))
  if match "$f" "$deny_pats" && ! match "$f" "$except_pats"; then bad "禁止改动：$f"; out=$((out+1)); continue; fi
  if [ "$direct" = 1 ]; then
    if [ "$st" != A ] && match "$f" "$addonly_pats"; then bad "只增路径被改 / 删（${st}）：$f"; out=$((out+1)); continue; fi
    match "$f" "$direct_pats" || { bad "主目录直推 $MAIN_BRANCH 只能改总控专属（基线 .lanes 的 !总控专属），其他改动走 worktree + PR：$f"; out=$((out+1)); }
    continue
  fi
  if [ "$lane" != 总控 ] && match "$f" "$owner_pats"; then bad "总控专属（单写者，改动建议写进 PR 描述）：$f"; out=$((out+1)); continue; fi
  if [ "$st" != A ] && match "$f" "$addonly_pats"; then bad "只增路径被改 / 删（${st}）：$f"; out=$((out+1)); continue; fi
  if [ "$lane_pats" = "-" ]; then bad "只读泳道有改动：$f"; out=$((out+1)); continue; fi
  if match "$f" "$common_pats"; then
    case "$f" in
      "$HANDOFF_DIR"/*) if [ -n "$card" ] && [ "$lane" != 总控 ] && [ "$(basename "$f")" != "$card.md" ]; then
                          bad "交接记录只能写本卡的 $HANDOFF_DIR/$card.md：$f"; out=$((out+1)); fi;;
    esac
    continue
  fi
  # @卡片范围优先 on：落在卡片【可改】内即通过（v1 语义，可跨泳道）；上面的禁止 / 专属 / 只增 / 只读 / 交接归属已先判
  if [ "$card_first" = on ] && [ -n "$card_pats" ] && match "$f" "$card_pats"; then continue; fi
  if ! match "$f" "$lane_pats"; then bad "超出泳道「${lane}」：$f"; out=$((out+1)); continue; fi
  if [ -n "$card_pats" ] && ! match "$f" "$card_pats"; then bad "超出卡片【可改】：$f"; out=$((out+1)); fi
done <<EOF
$changes
EOF
[ "$out" -eq 0 ] && ok "改动 $n 个文件，全部在范围内"

echo "== 结果：越界 $fail · 告警 $warn =="
[ "$fail" -eq 0 ]
