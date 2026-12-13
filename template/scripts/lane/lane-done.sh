#!/usr/bin/env bash
# 收尾（总控用）：卡片的 PR 合并后，清理 worktree / 分支 / 测试库 / 审查验收 worktree，改卡片状态，列出因此解锁的卡。
# 用法：lane-done.sh <卡号> [--merged | --cancel] [--pr <号>] [--no-commit]
#   默认用 gh 查分支对应的 PR 是否已合并，没合并就不动
#   --merged     没有 gh 时，由总控确认已合并
#   --cancel     卡片取消：清理环境，状态改为"取消"
#   --pr <号>    调用方已核验合并的确切 PR（如 lane-merge.sh）；删本地分支前用它核对合并时的提交
#   --no-commit  只改卡片状态不自动提交（也可在 .lanes 配 @总控提交策略 manual）
#   本地分支只有在能证明「本次核验的提交 == 该 PR 合并时的提交」时才删，否则留给人
# 有未提交改动的 worktree 一律不删。
. "$(dirname "$0")/lib.sh"

id=""; force=0; cancel=0; no_commit=0; arg_pr=""; br_sha=""; f_merged=0
while [ $# -gt 0 ]; do
  a="$1"; shift
  case "$a" in
    --merged) force=1; f_merged=1;;
    --cancel) force=1; cancel=1;;
    --pr) [ -z "$arg_pr" ] || die "--pr 只能给一次"
          arg_pr="${1:-}"; shift || true; [[ "$arg_pr" =~ ^[1-9][0-9]*$ ]] || die "--pr 要跟一个 PR 号";;
    --no-commit) no_commit=1;;
    -h|--help) sed -n '2,11p' "$0"; exit 0;;
    --*) die "未知选项：$a";;
    *) [ -z "$id" ] && id="$a" || die "多余参数：$a";;
  esac
done
[ -z "$id" ] && { sed -n '2,11p' "$0"; exit 2; }
[ "$cancel" = 1 ] && { [ "$f_merged" = 1 ] || [ -n "$arg_pr" ]; } && die "--cancel 不能和 --merged / --pr 一起用"
[ "$ROOT" = "$MAIN_WT" ] || die "在主目录运行（总控）"
card_exists "$id" || die "没有任务卡 $id"
git remote | grep -qx "$REMOTE" && git fetch -q --prune "$REMOTE" 2>/dev/null

# 这张卡有自动合并待确认记录时，必须按记录里的确切 PR 核验，不能凭分支名判断（同一分支可能合过别的 PR）
pf=$(merge_pending_file); ppr=""
if [ -e "$pf" ]; then
  { [ -f "$pf" ] && [ -r "$pf" ]; } || die "无法读取待确认记录 ${pf}，不收尾"
  ppr=$(awk -v c="$id" '$2 == c { p = $1 } END { print p }' "$pf")
fi
if [ -n "$ppr" ]; then
  has_gh || die "$id 有待确认的自动合并 PR #${ppr}，没有 gh 无法核验，不收尾"
  pst=$(gh pr view "$ppr" --json state --jq .state 2>/dev/null) || die "查询待确认 PR #$ppr 失败，不收尾"
  if [ "$cancel" = 1 ]; then
    [ "$pst" = CLOSED ] || die "待确认 PR #$ppr 状态是「${pst}」，要先关闭（或撤出合并队列）才能取消；记录和工作区都保留"
  else
    [ "$pst" = MERGED ] || die "待确认 PR #$ppr 状态是「${pst}」，还没确认合并；记录和工作区都保留"
  fi
fi

br=$(card_field "$id" 分支); wt=$(card_field "$id" worktree)
[ -z "$wt" ] && wt=$(card_wt_path "$id")
# 清理前先取开工记录里的实际代理 / 流程，写回卡片，成本统计按实际值分组（不受日后改默认配置影响）
ka=""; kf=""
if [ -f "$wt/.lane" ]; then ka=$(lane_get 代理 "$wt"); kf=$(lane_get 流程 "$wt"); fi

# 合并推断只在非取消时做；取消卡不看分支上的历史合并
pr=""; merged=0
if [ "$cancel" = 0 ]; then
  [ -n "$arg_pr" ] && [ -n "$ppr" ] && [ "$arg_pr" != "$ppr" ] && die "--pr #$arg_pr 与待确认记录里的 PR #$ppr 不一致，不收尾"
  if [ -n "$arg_pr" ]; then
    has_gh || die "--pr 需要 gh 核验 PR #$arg_pr 已合并，不收尾"
    ast=$(gh pr view "$arg_pr" --json state --jq .state 2>/dev/null) || die "查询 PR #$arg_pr 失败，不收尾"
    [ "$ast" = MERGED ] || die "PR #$arg_pr 状态是「${ast}」，不是已合并，不收尾"
    pr="$arg_pr"; merged=1
  elif [ -n "$ppr" ]; then pr="$ppr"; merged=1   # 待确认记录里的 PR，上面已核验为 MERGED
  elif has_gh && [ -n "$br" ]; then
    if lp=$(gh pr list --state merged --head "$br" --json number --jq '.[0].number // empty' 2>/dev/null) \
       && [[ "$lp" =~ ^[1-9][0-9]*$ ]]; then pr="$lp"; merged=1; fi   # 查询失败或不是单个号的输出一律丢弃
  fi
  # 写卡、清理之前核对选中 PR 的归属：已合并、来源是卡片分支、目标是主分支；不符或查不到就停。合并时的提交留到删分支时比对
  pr_oid=""
  if [ -n "$pr" ]; then
    pi=$(gh pr view "$pr" --json state,headRefName,baseRefName,headRefOid --jq '[.state,.headRefName,.baseRefName,.headRefOid] | @tsv' 2>/dev/null) \
      || die "查询 PR #$pr 的归属失败，不收尾"
    IFS="$(printf '\t')" read -r p_st p_head p_base pr_oid <<PIEOF
$pi
PIEOF
    [ "$p_st" = MERGED ] && [ -n "$br" ] && [ "$p_head" = "$br" ] && [ "$p_base" = "$MAIN_BRANCH" ] \
      || die "PR #$pr 不是本卡的已合并 PR（期望 已合并 / ${br:-（卡片无分支）} → ${MAIN_BRANCH}，实际：${p_st:-?} / ${p_head:-?} → ${p_base:-?}），不收尾"
  fi
fi
if [ "$merged" = 0 ] && [ "$force" = 0 ]; then
  die "找不到分支 $br 已合并的 PR（没有 gh 或尚未合并）；确认已合并用 --merged，卡片取消用 --cancel"
fi
[ "$cancel" = 0 ] && [ "$force" = 1 ] && merged=1

# 1. 主目录跟上主分支（拿到刚合并的交接记录）
ff_ok=1
if [ "$(git rev-parse --abbrev-ref HEAD)" = "$MAIN_BRANCH" ] && [ "$BASE_REF" != "$MAIN_BRANCH" ]; then
  if git merge -q --ff-only "$BASE_REF" 2>/dev/null; then
    echo "✅ 主目录已快进到 $BASE_REF"
  else
    ff_ok=0
    echo "⚠️  主目录无法快进到 ${BASE_REF}（本地主分支与远端分叉，稍后请 git pull --rebase）"
  fi
fi

# 开工时生成的 .lane、.claude/settings.local.json 由 info/exclude 忽略（lane_exclude），不算改动，普通 remove 会一并删掉；不挪动任何文件
lane_exclude || die "写 info/exclude 失败"
# wt_dirty <目录>：有任何未提交改动（含未跟踪文件、子模块里的改动）返回 0；git status 失败也算脏（不删）
wt_dirty() {
  local s; s=$(git -C "$1" -c core.quotepath=off status --porcelain -uall --ignore-submodules=none) || return 0
  [ -n "$s" ]
}
# wt_has_sub <目录>：worktree 里有已初始化的子模块（其仓库在 .git/worktrees/<名>/modules，删 worktree 会一并删掉）
wt_has_sub() {
  local m; m=$(git -C "$1" rev-parse --path-format=absolute --git-path modules 2>/dev/null) && [ -d "$m" ]
}
# sub_risky <目录>：删 worktree 会连带删掉的子模块内容里有任何可能丢的东西返回 0（不删）；任何一步读不到也返回 0
#   ① 从主树起逐层看索引里的子模块路径（gitlink）：
#      已检出（有 .git）→ 它的仓库必须在本 worktree 的 modules 目录里（独立克隆等外来仓库即停），
#        仓库引用要安全（③），工作区显式 status -uall --ignore-submodules=none 为空，再往里一层；
#      未检出 → 目录不存在或为空（deinit 后放进去的文件上层 status 看不到）
#   ② modules 下实际存在的每个仓库（含 deinit 后残留、未检出的）都按 ③ 查；一个都认不出就停
#   ③ 仓库安全：HEAD、本地分支、标签、reflog 的提交都在远端跟踪分支上；没有 stash；没有挂别的 linked worktree
dir_empty() { local o; [ -d "$1" ] && o=$(find "$1" -mindepth 1 -maxdepth 1 -print -quit) && [ -z "$o" ]; }   # 列不出来不算空
repo_ok() {
  local c
  c=$(git --git-dir="$1" rev-list -n1 HEAD --branches --tags --reflog --not --remotes 2>/dev/null) && [ -z "$c" ] || return 1
  git --git-dir="$1" rev-parse -q --verify refs/stash >/dev/null && return 1
  if [ -e "$1/worktrees" ]; then dir_empty "$1/worktrees" || return 1; fi
  return 0
}
# walk_links <工作区> <modules 目录>：①，全部安全返回 0
walk_links() {
  local tf e p g c t
  tf=$(mktemp) || return 1
  git -C "$1" ls-files -z --stage > "$tf" || { rm -f "$tf"; return 1; }
  while IFS= read -r -d '' e; do
    case "$e" in 160000\ *) ;; *) continue;; esac
    p="$1/${e#*$'\t'}"
    if [ -e "$p/.git" ]; then
      g=$(git -C "$p" rev-parse --absolute-git-dir) && g=$(cd "$g" && pwd -P) || { rm -f "$tf"; return 1; }
      case "$g" in "$2"/*) ;; *) rm -f "$tf"; return 1;; esac
      t=$(git -C "$p" rev-parse --show-toplevel) && t=$(cd "$t" && pwd -P) && [ "$t" = "$(cd "$p" && pwd -P)" ] || { rm -f "$tf"; return 1; }
      repo_ok "$g" || { rm -f "$tf"; return 1; }
      c=$(git -C "$p" -c core.quotepath=off status --porcelain -uall --ignore-submodules=none) && [ -z "$c" ] || { rm -f "$tf"; return 1; }
      walk_links "$p" "$2" || { rm -f "$tf"; return 1; }
    elif [ -e "$p" ] || [ -L "$p" ]; then
      dir_empty "$p" || { rm -f "$tf"; return 1; }
    fi
  done < "$tf"
  rm -f "$tf"
}
sub_risky() {
  local m tf d n=0
  m=$(git -C "$1" rev-parse --path-format=absolute --git-path modules) && m=$(cd "$m" && pwd -P) || return 0
  walk_links "$1" "$m" || return 0
  tf=$(mktemp) || return 0
  find "$m" -type f -name HEAD -print0 > "$tf" || { rm -f "$tf"; return 0; }
  while IFS= read -r -d '' d; do
    d=${d%/HEAD}; [ -d "$d/objects" ] || continue          # 跳过 logs/HEAD 这类非仓库目录
    n=$((n+1))
    repo_ok "$d" || { rm -f "$tf"; return 0; }
  done < "$tf"
  rm -f "$tf"
  [ "$n" -gt 0 ] || return 0
  return 1
}
# wt_is <目录> dev|ro：核对身份，任何一项读不到或对不上都返回 1（不删）
#   dev：当前分支 == 卡片「分支」（非空），.lane 恰好一行 卡号=本卡
#   ro ：.lane 恰好一行 卡号=本卡、恰好一行 泳道=审查 / 验收
wt_is() {
  local w="$1" b
  [ "$(lane_key_count 卡号 "$w")" = 1 ] && [ "$(lane_get 卡号 "$w")" = "$id" ] || return 1
  if [ "$2" = dev ]; then
    [ -n "$br" ] && b=$(git -C "$w" rev-parse --abbrev-ref HEAD 2>/dev/null) && [ "$b" = "$br" ]
  else
    [ "$(lane_key_count 泳道 "$w")" = 1 ] || return 1
    case "$(lane_get 泳道 "$w")" in 审查|验收) return 0;; *) return 1;; esac
  fi
}
# safe_remove <目录>：复核脏状态后删除；失败原样保留
#   没有子模块：普通 git worktree remove（不 --force）
#   有已初始化的子模块：git 一律拒绝普通删除，只能 --force（会连子模块的改动一起删）。
#   所以先确认主树干净、每个会被删的子模块仓库都没有可能丢的东西（sub_risky），再 --force。
#   核对与 --force 之间仍有极短窗口（普通 remove 同样有）；lane-done 在 PR 合并、开发会话结束后才运行
safe_remove() {
  wt_dirty "$1" && { echo "⚠️  $1 有未提交改动（或读不到状态），没有删除"; return 1; }
  if wt_has_sub "$1"; then
    sub_risky "$1" && { echo "⚠️  $1 的子模块有没推送的提交或未提交改动（或读不到），没有删除"; return 1; }
    wt_dirty "$1" && { echo "⚠️  $1 核对期间出现未提交改动，没有删除"; return 1; }   # 递归核对可能较久，强删前再看一次主树
    git worktree remove --force "$1" || { echo "⚠️  删除 $1 失败（看上面 git 的提示），已原样保留"; return 1; }
  else
    git worktree remove "$1" || { echo "⚠️  删除 $1 失败（看上面 git 的提示），已原样保留"; return 1; }
  fi
}
# 开发 worktree：身份对不上、有未提交改动就先停（在写卡片之前）
if [ -d "$wt" ]; then
  wt_is "$wt" dev || die "$wt 的身份对不上（卡片「分支」为空、当前分支不是 ${br:-（空）}、或 .lane 卡号不是唯一的 ${id}），不收尾"
  # 固定核验时的提交：写卡、提交钩子期间分支若被推进，删除前能发现
  br_sha=$(git -C "$wt" rev-parse -q --verify HEAD) || die "读不到 $wt 的当前提交，不收尾"
  wt_dirty "$wt" && die "$wt 有未提交改动（或读不到状态），先确认再清理"
fi

# 2. 先写卡片状态，再清理：写卡或提交失败时什么都还没删，原样重跑即可
do_commit=1
[ "$no_commit" = 1 ] || [ "$OWNER_COMMIT" = manual ] && do_commit=0
commit_flag=""
[ "$do_commit" = 1 ] && commit_flag="--commit"

if [ "$merged" = 1 ]; then
  st=已合并
  if [ -f "$MAIN_WT/$HANDOFF_DIR/$id.md" ] || git cat-file -e "$BASE_REF:$HANDOFF_DIR/$id.md" 2>/dev/null; then
    st=已交接
  fi
  "$(dirname "$0")/lane-status.sh" "$id" "$st" ${pr:+"PR=#$pr"} ${ka:+"开工代理=$ka"} ${kf:+"开工流程=$kf"} ${commit_flag:+"$commit_flag"} \
    || die "卡片状态没能更新或提交，还没有清理任何东西（待确认记录也保留）：修好后用相同参数重跑 lane-done.sh $id"
  [ "$st" = 已合并 ] && echo "⚠️  $HANDOFF_DIR/$id.md 不在主分支上：让原会话补交接（或在补交接 PR 合并后改为 已交接）"
  [ "$ff_ok" = 0 ] && [ "$st" = 已交接 ] && info "交接记录已在 $BASE_REF 上；请尽快 git pull --rebase 同步本地主目录"
else
  "$(dirname "$0")/lane-status.sh" "$id" 取消 ${commit_flag:+"$commit_flag"} \
    || die "卡片状态没能更新或提交，还没有清理任何东西：修好后用相同参数重跑 lane-done.sh $id --cancel"
fi

# 3. 开发 worktree 与分支：删除前复核（写卡、提交钩子期间可能又有改动），不用 --force 吞掉新改动
if [ -d "$wt" ]; then
  wt_is "$wt" dev || die "$wt 的身份在写卡片期间变了，没有删除；卡片状态已更新，确认后重跑"
  now_sha=$(git -C "$wt" rev-parse -q --verify HEAD) || now_sha=""
  [ -n "${br_sha:-}" ] && [ "$now_sha" = "$br_sha" ] || die "$wt 的分支在写卡片期间有了新提交（或读不到），没有删除；卡片状态已更新，确认后重跑"
  safe_remove "$wt" || die "开发 worktree 没有删除；卡片状态已更新，确认后重跑 lane-done.sh $id"
  echo "✅ 删除 worktree $wt"
fi
if [ "$cancel" = 1 ] && [ -n "$br" ]; then
  echo "ℹ️  卡片取消：保留分支 ${br}（确认不要了再 git branch -D）"
elif [ -n "$br" ] && git rev-parse -q --verify "refs/heads/$br" >/dev/null; then
  # 只删本次核验过的开发 worktree 所在的那个提交；分支已被移动或本次没有开发 worktree，就留给人
  keep=""
  [ -z "${br_sha:-}" ] && keep="本次没有核验过的开发 worktree"
  if [ -z "$keep" ]; then
    if [ -z "$pr" ] || ! has_gh; then keep="没有可核对的已合并 PR（无 gh 或查不到 PR 号），无法证明本地提交已合入"
    else
      # 归属（已合并、来源分支、目标主分支）已在写卡前核对；这里只比对合并时的提交
      [ -n "${pr_oid:-}" ] && [ "$pr_oid" = "$br_sha" ] || keep="与 PR #$pr 合并时的提交对不上（PR：${pr_oid:-未知}，本地：${br_sha}）"
    fi
  fi
  if [ -z "$keep" ] && git update-ref -d "refs/heads/$br" "$br_sha" 2>/dev/null; then
    echo "✅ 删除本地分支 ${br}（已确认 PR 合并）"
  else
    echo "ℹ️  本地分支 $br 没有删除（${keep:-分支已不是本次核验过的提交}）；确认后手动 git branch -D"
  fi
fi

# 4. 审查 / 验收 worktree（.lane 里 卡号=本卡）
wl=$(git worktree list --porcelain) || die "读取 worktree 列表失败，审查 / 验收 worktree 没有清理"
ro_left=""
while IFS= read -r w; do
  { [ -z "$w" ] || [ "$w" = "$MAIN_WT" ]; } && continue
  [ "$(lane_get 卡号 "$w")" = "$id" ] || continue
  if ! wt_is "$w" ro; then echo "⚠️  $w 的 .lane 指向本卡，但不是唯一的审查 / 验收身份，没有删除"; ro_left="$ro_left $w"; continue; fi
  ln=$(lane_get 泳道 "$w")
  if safe_remove "$w"; then echo "✅ 删除 $ln worktree $w"; else ro_left="$ro_left $w"; fi
done <<WTEOF
$(printf '%s\n' "$wl" | awk '/^worktree /{print substr($0,10)}')
WTEOF
git worktree prune
[ -z "$ro_left" ] || die "这些 worktree 没有删除：${ro_left# }；卡片状态已更新，确认后重跑 lane-done.sh $id"

# 5. 测试库
db=$(card_db "$id")
if [ "$(card_field "$id" 测试库)" = 是 ]; then
  if ! echo "$db" | grep -qE '^[a-z0-9_]+$'; then
    echo "⚠️  测试库名「${db}」含非法字符，跳过自动删库"
  else
    case "$(cfg 测试库命令 none)" in
      mysql) mysql -e "DROP DATABASE IF EXISTS \`$db\`" && echo "✅ 删除测试库 $db";;
      psql)  dropdb --if-exists "$db" && echo "✅ 删除测试库 $db";;
    esac
  fi
fi

# 清掉这张卡的自动合并待确认记录（人确认后收尾即解除暂停）
if [ -s "$pf" ] && awk -v c="$id" '$2 == c' "$pf" | grep -q .; then
  awk -v c="$id" '$2 != c' "$pf" > "$pf.tmp" && mv "$pf.tmp" "$pf" && echo "✅ 已清除 $id 的自动合并待确认记录"
fi

# 6. 解锁的卡
echo
echo "因 $id 完成而前置条件已满足的卡（做完 DoR 检查后改为就绪）："
k=0
for o in $(cards_all); do
  [ "$(card_field "$o" 状态)" = 未就绪 ] || continue
  deps=$(card_list_field "$o" 依赖); case " $(echo $deps) " in *" $id "*) ;; *) continue;; esac
  okk=1; for d in $deps; do in_list "$(card_field "$d" 状态)" "$DONE_STATUSES" || okk=0; done
  [ "$okk" = 1 ] && { echo "- $o $(card_field "$o" 标题)  → scripts/lane/lane-status.sh $o 就绪${commit_flag:+ $commit_flag}"; k=$((k+1)); }
done
[ "$k" -eq 0 ] && echo "- 无"
echo
if [ "$do_commit" = 1 ]; then
  echo "别忘了：先从 Agent HUD 记下这张卡各会话的金额（lane-status.sh $id <当前状态> 成本=<合计> --commit），再归档开发 / 审查 / 验收会话；git push 主目录的提交。"
else
  echo "别忘了：归档这张卡的开发 / 审查 / 验收会话；按你的分支策略提交并推送卡片变更。"
fi
