#!/usr/bin/env bash
# 收尾（总控用）：卡片的 PR 合并后，清理 worktree / 分支 / 测试库 / 审查验收 worktree，改卡片状态，列出因此解锁的卡。
# 用法：lane-done.sh <卡号> [--merged | --cancel] [--no-commit]
#   默认用 gh 查分支对应的 PR 是否已合并，没合并就不动
#   --merged     没有 gh 时，由总控确认已合并
#   --cancel     卡片取消：清理环境，状态改为"取消"
#   --no-commit  只改卡片状态不自动提交（也可在 .lanes 配 @总控提交策略 manual）
# 有未提交改动的 worktree 一律不删。
. "$(dirname "$0")/lib.sh"

id=""; force=0; cancel=0; no_commit=0
for a in "$@"; do
  case "$a" in
    --merged) force=1;;
    --cancel) force=1; cancel=1;;
    --no-commit) no_commit=1;;
    -h|--help) sed -n '2,8p' "$0"; exit 0;;
    --*) die "未知选项：$a";;
    *) [ -z "$id" ] && id="$a" || die "多余参数：$a";;
  esac
done
[ -z "$id" ] && { sed -n '2,8p' "$0"; exit 2; }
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

pr=""; merged=0
if has_gh && [ -n "$br" ]; then
  pr=$(gh pr list --state merged --head "$br" --json number --jq '.[0].number // empty')
  [ -n "$pr" ] && merged=1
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

# 2. 开发 worktree 与分支
if [ -d "$wt" ]; then
  if [ -n "$(git -C "$wt" -c core.quotepath=off status --porcelain | grep -v -E '^\?\? (\.lane|\.claude/)$')" ]; then
    die "$wt 有未提交改动，先确认再清理"
  fi
  git worktree remove --force "$wt" && echo "✅ 删除 worktree $wt"
fi
if [ "$cancel" = 1 ] && [ -n "$br" ]; then
  echo "ℹ️  卡片取消：保留分支 ${br}（确认不要了再 git branch -D）"
elif [ -n "$br" ] && git rev-parse -q --verify "refs/heads/$br" >/dev/null; then
  git branch -D "$br" >/dev/null && echo "✅ 删除本地分支 ${br}（squash 合并后只能 -D，已确认 PR 合并）"
fi

# 3. 审查 / 验收 worktree（.lane 里 卡号=本卡）
git worktree list --porcelain | awk '/^worktree /{print substr($0,10)}' | while read -r w; do
  [ "$w" = "$MAIN_WT" ] && continue
  [ "$(lane_get 卡号 "$w")" = "$id" ] || continue
  if [ -n "$(git -C "$w" -c core.quotepath=off status --porcelain | grep -v -E '^\?\? (\.lane|\.claude/)$')" ]; then
    echo "⚠️  $w 有未提交改动，没有删除"; continue
  fi
  ln=$(lane_get 泳道 "$w")
  git worktree remove --force "$w" && echo "✅ 删除${ln:+ $ln} worktree $w"
done
git worktree prune

# 4. 测试库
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

# 5. 卡片状态
do_commit=1
[ "$no_commit" = 1 ] || [ "$OWNER_COMMIT" = manual ] && do_commit=0
commit_flag=""
[ "$do_commit" = 1 ] && commit_flag="--commit"

if [ "$merged" = 1 ]; then
  st=已合并
  if [ -f "$MAIN_WT/$HANDOFF_DIR/$id.md" ] || git cat-file -e "$BASE_REF:$HANDOFF_DIR/$id.md" 2>/dev/null; then
    st=已交接
  fi
  "$(dirname "$0")/lane-status.sh" "$id" "$st" ${pr:+"PR=#$pr"} ${ka:+"开工代理=$ka"} ${kf:+"开工流程=$kf"} ${commit_flag:+"$commit_flag"}
  [ "$st" = 已合并 ] && echo "⚠️  $HANDOFF_DIR/$id.md 不在主分支上：让原会话补交接（或在补交接 PR 合并后改为 已交接）"
  [ "$ff_ok" = 0 ] && [ "$st" = 已交接 ] && info "交接记录已在 $BASE_REF 上；请尽快 git pull --rebase 同步本地主目录"
else
  "$(dirname "$0")/lane-status.sh" "$id" 取消 ${commit_flag:+"$commit_flag"}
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
  echo "别忘了：归档这张卡的开发 / 审查 / 验收会话；git push 主目录的看板提交。"
else
  echo "别忘了：归档这张卡的开发 / 审查 / 验收会话；按你的分支策略提交并推送卡片变更。"
fi
