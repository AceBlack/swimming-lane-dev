#!/usr/bin/env bash
# 开工（总控用）：为一张卡准备好隔离的工作环境，然后打印派工说明。
#
# 用法：
#   lane-new.sh <卡号>                    在主目录运行：建 worktree + 分支、写 .lane 和会话权限、建测试库、卡片改为"开发中"
#   lane-new.sh <卡号> --here             在一个已有 worktree 里运行（如 Claude 应用自动建的）：改分支名、写 .lane 和权限
#   lane-new.sh --review <PR号|分支名>    建只读的审查 worktree（纯数字走 GitHub PR；否则直接检出对应 git 分支/提交）
#   lane-new.sh --accept <PR号|分支名|main> 建只读的验收 worktree（main 为批次验收）
# 选项：
#   --force      跳过"状态须为就绪""前置卡须已合并""可改范围不能和在途卡重叠"三项检查（叠加 PR 时用）
#   --no-commit  改卡片状态但不自动提交到主分支（适合分支保护攒 PR；也可在 .lanes 配 @总控提交策略 manual）
. "$(dirname "$0")/lib.sh"

force=0; here=0; no_commit=0; kind=dev; target=""
for a in "$@"; do
  case "$a" in
    --force) force=1;;
    --here) here=1;;
    --no-commit) no_commit=1;;
    --review) kind=review;;
    --accept) kind=accept;;
    -h|--help) sed -n '2,12p' "$0"; exit 0;;
    --*) die "未知选项：$a";;
    *) target="$a";;
  esac
done
[ -z "$target" ] && { sed -n '2,12p' "$0"; exit 2; }

git remote | grep -qx "$REMOTE" && git fetch -q "$REMOTE" 2>/dev/null

lane_exclude || die "写 info/exclude 失败"

# Claude Code 权限路径写法：//绝对路径；把 .lanes 的 case 通配转成 ** 形式
to_perm() { echo "$1" | sed -e 's#^\*/#**/#' -e 's#^\*\([^/*]\)#**/*\1#' -e 's#/\*$#/**#' -e 's#/\*/#/**/#g'; }

write_lane_files() {  # <worktree> <泳道> <卡号> [额外 .lane 行…]
  local wt="$1" ln="$2" id="$3" s="$wt/.claude/settings.local.json" p deny="" perm
  shift 3
  { echo "泳道=$ln"; echo "卡号=$id"; for p in "$@"; do echo "$p"; done; } > "$wt/.lane"
  mkdir -p "$wt/.claude"
  if [ -f "$s" ]; then info "$s 已存在，未覆盖；请手工核对 deny / hooks 规则"; return; fi
  if is_readonly_lane "$ln"; then
    deny='"Edit", "Write", "NotebookEdit", "Bash(git commit:*)", "Bash(git push:*)", "Bash(git merge:*)", "Bash(git rebase:*)"'
    printf '{\n  "permissions": {\n    "deny": [%s]\n  }\n}\n' "$deny" > "$s"
  else
    set -f
    for p in $(rule '!禁止') $(rule '!总控专属'); do
      # 会话权限不支持"例外"，以 .* 结尾的模式（如 .env.*）会误拦 .env.example，这类交给 lane-guard / lane-check
      case "$p" in *.\*) continue;; esac
      perm="/$wt/$(to_perm "$p")"
      deny="$deny${deny:+, }\"Edit($perm)\", \"Write($perm)\""
    done
    set +f
    deny="$deny, \"Bash(git push --force:*)\", \"Bash(git push -f:*)\""
    cat > "$s" <<EOF
{
  "permissions": {
    "deny": [$deny]
  },
  "hooks": {
    "PreToolUse": [
      {
        "matcher": "Edit|Write",
        "hooks": [
          {
            "type": "command",
            "command": "bash '$wt/scripts/lane/lane-guard.sh'"
          }
        ]
      }
    ]
  }
}
EOF
  fi
}

new_detached_wt() {  # <路径> <提交>
  [ -e "$1" ] && die "$1 已存在"
  mkdir -p "$(dirname "$1")"
  git worktree add -q --detach "$1" "$2" || die "建 worktree 失败"
}

# ---------------- 审查 / 验收 ----------------
if [ "$kind" != dev ]; then
  lane=审查; [ "$kind" = accept ] && lane=验收
  pfx=review; [ "$kind" = accept ] && pfx=accept
  if [ "$target" = main ]; then
    [ "$kind" = review ] && die "审查要指定 PR 号或分支名"
    wt=$(card_wt_path "accept-$(date +%m%d)"); new_detached_wt "$wt" "$BASE_REF"
    write_lane_files "$wt" "$lane" "" "PR=" "提交=$(git rev-parse --short "$BASE_REF")"
    echo "✅ $lane worktree：$wt"
    echo "下一步：在 $wt 打开新会话（标题「[$lane] 批次 $(git rev-parse --short "$BASE_REF")」，换一个模型），第一句话说「开工」。"
    exit 0
  elif echo "$target" | grep -qE '^#?[0-9]+$'; then
    has_gh || die "按 PR 号拉取需要已登录的 gh（无 GitHub 时可直接传分支名：lane-new.sh --$pfx <分支名>）"
    pr="${target#\#}"
    br=$(gh pr view "$pr" --json headRefName --jq .headRefName) || die "取不到 PR #$pr"
    git fetch -q "$REMOTE" "pull/$pr/head" || die "拉取 PR #$pr 失败"
    id=$(card_id_from_branch "$br")
    [ -z "$id" ] && info "分支 $br 里没有卡号，派工说明里不会附卡片"
    wt=$(card_wt_path "$pfx-$pr"); new_detached_wt "$wt" FETCH_HEAD
    extra=""; [ "$kind" = accept ] && [ -n "$id" ] && extra="端口=$(card_ports "$id")"
    write_lane_files "$wt" "$lane" "$id" "PR=$pr" "分支=$br" ${extra:+"$extra"}
    echo "✅ $lane worktree：$wt"
    echo "下一步：在 $wt 打开新会话（标题「[$lane] PR #$pr${id:+ $id}」，换一个模型），第一句话说「开工」。"
    exit 0
  else
    # 非 GitHub 仓库 / 本地分支模式
    br="${target#"$REMOTE/"}"
    ref=""
    # 有远端时先私有拉取远端分支的最新提交（远端独有的分支也能建；不写 FETCH_HEAD、不动跟踪分支）
    if git remote | grep -qx "$REMOTE" && r=$(priv_fetch "$br" newrev); then ref=$(git rev-parse -q --verify "$r"); priv_cleanup; fi
    if [ -z "$ref" ]; then
      if git rev-parse -q --verify "$target" >/dev/null 2>&1; then ref="$target"
      elif git rev-parse -q --verify "$REMOTE/$br" >/dev/null 2>&1; then ref="$REMOTE/$br"
      else die "找不到分支或提交：$target"; fi
    fi
    id=$(card_id_from_branch "$br")
    [ -z "$id" ] && info "分支 $br 里没有卡号，派工说明里不会附卡片"
    slug="${id:-$(echo "$br" | tr '/ ' '--' | tr -cd 'A-Za-z0-9_-')}"
    wt=$(card_wt_path "$pfx-$slug"); new_detached_wt "$wt" "$ref"
    extra=""; [ "$kind" = accept ] && [ -n "$id" ] && extra="端口=$(card_ports "$id")"
    write_lane_files "$wt" "$lane" "$id" "PR=" "分支=$br" ${extra:+"$extra"}
    echo "✅ $lane worktree：${wt}（分支 ${br}）"
    echo "下一步：在 $wt 打开新会话（标题「[$lane] ${id:-$br}」，换一个模型），第一句话说「开工」。"
    exit 0
  fi
fi

# ---------------- 开发泳道 ----------------
id="$target"
if ! echo "$id" | grep -qE "^($CARD_RE)$"; then
  is_seg_id "$id" && die "卡号 $id 不符合格式 ${CARD_RE}。要用「功能号-段」卡号，请把 .lanes 的 @卡号格式 改为 [A-Z]+-[0-9]+[a-z]?|[0-9]+[a-z]?-[A-Z]+"
  die "卡号 $id 不符合格式 $CARD_RE"
fi
card_exists "$id" || die "没有任务卡 $CARD_DIR/$id.md"
# 卡片必须已合入主干：worktree 从主干建，开发 PR 的 CI 也从分支里读卡片。有远端时现拉一次主干（不用可能过期的缓存）
if git remote | grep -qx "$REMOTE"; then
  r_base=$(priv_fetch "$MAIN_BRANCH" newbase) || die "拉取 $REMOTE/$MAIN_BRANCH 失败，无法确认卡片已合入主干，未开工"
  base_commit=$(git rev-parse -q --verify "$r_base"); priv_cleanup
else
  base_commit=$(git rev-parse -q --verify "$BASE_REF") || die "找不到主干 $BASE_REF"
fi
git cat-file -e "$base_commit:$CARD_DIR/$id.md" 2>/dev/null \
  || die "卡片 $id 还没合入主干（$CARD_DIR/$id.md 不在 $MAIN_BRANCH 上）：总控先提交并推送卡片再开工"
lane=$(card_field "$id" 泳道); short=$(card_field "$id" 短名); st=$(card_field "$id" 状态)
lane_exists "$lane" || die "卡片泳道「${lane}」不在 .lanes 里"
is_readonly_lane "$lane" && die "「${lane}」是只读泳道，用 --review / --accept"
echo "$short" | grep -qE '^[a-z0-9-]+$' || die "卡片「短名」须为小写英文加连字符，现在是「${short}」"

do_commit=1
[ "$no_commit" = 1 ] || [ "$OWNER_COMMIT" = manual ] && do_commit=0
if [ "$do_commit" = 1 ]; then
  [ "$(git -C "$MAIN_WT" rev-parse --abbrev-ref HEAD)" = "$MAIN_BRANCH" ] || die "主目录不在 $MAIN_BRANCH 上，请先切回主分支或加 --no-commit"
fi

problems=0
chk() { if [ "$force" = 1 ]; then echo "⚠️  $*（--force 放行）"; else echo "❌ $*"; problems=$((problems+1)); fi; }
in_list "$st" "就绪 修复中" || chk "卡片状态是「${st}」，要先改成「就绪」（DoR 检查见 $FLOW_DIR/20-拆分.md）"
for d in $(card_list_field "$id" 依赖); do
  ds=$(card_field "$d" 状态)
  in_list "${ds:-无}" "$DONE_STATUSES" || chk "前置卡 $d 状态「${ds:-找不到}」，未合并"
done
my=$(card_field "$id" 可改)
[ -z "$my" ] && chk "卡片没写【可改】"
for o in $(cards_all); do
  [ "$o" = "$id" ] && continue
  in_list "$(card_field "$o" 状态)" "$ACTIVE_STATUSES" || continue
  pats_overlap "$my" "$(card_field "$o" 可改)" && chk "【可改】和在途卡 $o 重叠（单写者原则）"
done
[ "$problems" -gt 0 ] && die "$problems 项不满足，未开工"

# 以下是硬错误，--force 也不放行：代理取值、端口越界 / 卡内重复 / 与在途卡冲突
hard=0
hard_err() { echo "❌ $*"; hard=$((hard+1)); }
agent=$(card_agent "$id")
word_in "$(card_tier "$id")" "$TIERS_ALLOWED" || hard_err "档位「$(card_tier "$id")」不认识，只能是：${TIERS_ALLOWED}"
word_in "$(card_flow "$id")" "$FLOWS_ALLOWED" || hard_err "流程「$(card_flow "$id")」不认识，只能是：${FLOWS_ALLOWED}"
[ "$(card_flow "$id")" = 轻 ] && [ "$(card_field "$id" 风险)" != 低 ] && hard_err "流程「轻」只允许风险为「低」的卡（现在是「$(card_field "$id" 风险)」）"
agent_valid "$agent" || hard_err "代理「${agent}」不认识，只能是：${AGENTS_ALLOWED}（区分大小写）"
myports=$(card_ports "$id" 2>/dev/null)
seen=" "
for mp in $myports; do
  v="${mp#*=}"
  { [ "$v" -ge 1 ] && [ "$v" -le 65535 ]; } 2>/dev/null || hard_err "端口 ${mp} 超出 1–65535（调 @端口基数 / @段端口基数）"
  case "$seen" in *" $v "*) hard_err "本卡前后端端口重复：${v}（调 @端口基数 / @段端口基数）";; esac
  seen="$seen$v "
done
# 端口由卡号推出；两种卡号格式混用时可能撞端口，开工前和在途卡逐个比对
for o in $(cards_all); do
  [ "$o" = "$id" ] && continue
  in_list "$(card_field "$o" 状态)" "$ACTIVE_STATUSES" || continue
  for pp in $(card_ports "$o" 2>/dev/null); do
    case "$seen" in *" ${pp#*=} "*) hard_err "端口 ${pp#*=} 和在途卡 $o 冲突（改 @端口基数 / @段端口基数，或换卡号）";; esac
  done
done
[ "$hard" -gt 0 ] && die "$hard 项硬错误（--force 不放行），未开工"

btype=$(card_field "$id" 类型)
if [ -z "$btype" ]; then
  case "$id" in FIX-*|*-FIX) btype=fix;; *) btype=$(lane_branch_type "$lane");; esac
fi
branch="$btype/$id-$short"
ports=$(card_ports "$id"); db=""
[ "$(card_field "$id" 测试库)" = 是 ] && db=$(card_db "$id")

if [ "$here" = 1 ]; then
  [ "$ROOT" = "$MAIN_WT" ] && die "--here 只能在独立 worktree 里用，不能在主目录"
  # 接管的 worktree 是基于它自己的提交，不是刚拉的主干：它的 HEAD 里必须有这张卡，否则开发 PR 的 CI 找不到卡
  git cat-file -e "HEAD:$CARD_DIR/$id.md" 2>/dev/null \
    || die "要接管的 worktree 的 HEAD 里没有卡片 $CARD_DIR/$id.md：先把主干合进来（git merge $REMOTE/${MAIN_BRANCH}）再接管"
  wt="$ROOT"
  cur=$(git rev-parse --abbrev-ref HEAD)
  [ "$cur" != "$branch" ] && { git branch -m "$branch" || die "改分支名失败"; echo "✅ 分支 $cur → $branch"; }
else
  [ "$ROOT" = "$MAIN_WT" ] || die "在主目录运行（总控）；已在 worktree 里就加 --here"
  wt=$(card_wt_path "$id")
  [ -e "$wt" ] && die "$wt 已存在（修复中的卡沿用原 worktree，不用再开工）"
  git rev-parse -q --verify "refs/heads/$branch" >/dev/null && die "分支 $branch 已存在"
  mkdir -p "$(dirname "$wt")"
  git worktree add -q -b "$branch" "$wt" "$base_commit" || die "建 worktree 失败"
  echo "✅ worktree $wt · 分支 ${branch}（基于 ${BASE_REF}）"
fi
write_lane_files "$wt" "$lane" "$id" "可改=$my" "端口=$ports" "测试库=$db" "代理=$agent" "流程=$(card_flow "$id")" "风险=$(card_field "$id" 风险)"
echo "✅ 写入 .lane 和 .claude/settings.local.json（$lane 泳道权限 + 实时守卫）"

if [ -n "$db" ]; then
  case "$(cfg 测试库命令 none)" in
    mysql) mysql -e "CREATE DATABASE IF NOT EXISTS \`$db\`" && echo "✅ 测试库 $db" || echo "⚠️  建库 $db 失败，手工建";;
    psql)  createdb "$db" 2>/dev/null && echo "✅ 测试库 $db" || echo "⚠️  建库 $db 失败或已存在";;
    *) info "测试库命令为 none，跳过建库 $db";;
  esac
fi
if [ -d "$MAIN_WT/.githooks" ] && [ -z "$(git config core.hooksPath 2>/dev/null)" ]; then
  git config core.hooksPath .githooks
fi

if [ "$do_commit" = 1 ]; then
  "$(dirname "$0")/lane-status.sh" "$id" 开发中 "分支=$branch" "worktree=$wt" --commit \
    || die "worktree 已建（${wt}），但卡片状态没能提交：按上面的提示修好后运行 scripts/lane/lane-status.sh $id 开发中 分支=$branch worktree=$wt --commit"
else
  "$(dirname "$0")/lane-status.sh" "$id" 开发中 "分支=$branch" "worktree=$wt" \
    || die "worktree 已建（${wt}），但卡片状态没能写入：修好后运行 scripts/lane/lane-status.sh $id 开发中 分支=$branch worktree=$wt"
  info "未自动提交卡片变更（总控提交策略为 manual 或指定了 --no-commit）"
fi
title=$(card_field "$id" 标题)
echo
echo "下一步：在 $wt 用【${agent}】打开新会话，模型档位【$(card_tier "$id")】，流程【$(card_flow "$id")】（审查将交给 $(review_agent_for "$agent")）"
echo "  桌面端：在 $agent 桌面端新建会话，工作目录选 ${wt}（不要让应用再另建 worktree）"
echo "  首次打开新 worktree 会弹「信任此文件夹」，需人点一次；Agent HUD start_session 只能用该客户端开过的文件夹（决策 D12）"
echo "  会话标题：[$lane] $id $title"
echo "  第一句话：开工（会话会按 CLAUDE.md / AGENTS.md 自己运行 scripts/lane/lane-ctx.sh 读派工说明）"
case "$agent" in
  claude) echo "  命令行（可选）：cd '$wt' && claude '开工'";;
  codex)  echo "  命令行（可选）：cd '$wt' && codex '开工'";;
esac
