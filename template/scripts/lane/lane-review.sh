#!/usr/bin/env bash
# 跨模型只读审查派发器：准备只读审查 worktree、组装最小审查上下文，并按指定引擎执行或输出给跨工具调度器（如 Agent HUD）。
#
# 用法：
#   lane-review.sh <PR号|分支名> [选项]
# 选项：
#   --engine <auto|codex|claude|antigravity|gemini|print>  审查引擎（默认 auto：按 @审查矩阵 选与写代码代理不同的可用 CLI；无 CLI 时退化为 print）
#   --model <模型名>                           传给 CLI 引擎的模型参数（可选）
#   --post                                     若目标是 GitHub PR 号，自动把审查结论发到 PR 评论
#   --prompt-only                              只输出纯提示词正文（便于通过 Agent HUD send_message 发给常驻审查会话或其他 Agent 转发）
# 环境变量：
#   LANE_CURRENT_AGENT   卡片和 @泳道代理 都没指定代理时，当作写代码的代理（claude / codex / antigravity / gemini）
. "$(dirname "$0")/lib.sh"

target=""; engine="auto"; model=""; post=0; prompt_only=0
usage() { sed -n '2,12p' "$0"; }

while [ $# -gt 0 ]; do
  case "$1" in
    --engine) engine="${2:-}"; [ -z "$engine" ] && { usage; exit 2; }; shift 2 ;;
    --model) model="${2:-}"; [ -z "$model" ] && { usage; exit 2; }; shift 2 ;;
    --post) post=1; shift ;;
    --prompt-only) prompt_only=1; engine="print"; shift ;;
    -h|--help) usage; exit 0 ;;
    --*) die "未知选项：$1" ;;
    *) [ -z "$target" ] && target="$1" || die "多余参数：$1"; shift ;;
  esac
done
[ -z "$target" ] && { usage; exit 2; }
case "$engine" in
  auto|codex|claude|antigravity|gemini|print) ;;
  *) die "未知 --engine「${engine}」，可选：auto | codex | claude | antigravity | gemini | print" ;;
esac

# 1. 定位或创建只读审查 worktree（若已存在则复用，避免重复创建报错）
wt=""; pr=""; br=""; id=""
if echo "$target" | grep -qE '^#?[0-9]+$'; then
  pr="${target#\#}"
  wt=$(card_wt_path "review-$pr")
else
  br="${target#"$REMOTE/"}"
  id=$(card_id_from_branch "$br")
  slug="${id:-$(echo "$br" | tr '/ ' '--' | tr -cd 'A-Za-z0-9_-')}"
  wt=$(card_wt_path "review-$slug")
fi

trap 'priv_cleanup' EXIT   # 对齐时的临时引用，任何退出路径都清掉
if [ ! -d "$wt" ]; then
  if [ "$prompt_only" = 1 ]; then
    "$(dirname "$0")/lane-new.sh" --review "$target" >/dev/null || die "创建审查 worktree 失败"
  else
    "$(dirname "$0")/lane-new.sh" --review "$target" || die "创建审查 worktree 失败"
  fi
fi

# 审查副本（新建或复用）一律对齐到审查目标的最新提交：有远端取远端（PR 用 pull/N/head），否则本地分支；与 lane-patrol.sh 一致。有本地改动则拒绝
if [ -d "$wt" ]; then
  wst=$(git -C "$wt" status --porcelain 2>/dev/null) || die "读取审查 worktree $wt 状态失败"
  [ -n "$wst" ] && die "审查 worktree $wt 有本地改动，审查副本必须干净"
  tgt=""
  if git remote | grep -qx "$REMOTE"; then
    if [ -n "$pr" ]; then ref="pull/$pr/head"; else ref="$br"; fi
    r=$(priv_fetch "$ref" review) || die "拉取审查目标 $REMOTE $ref 失败"
    tgt=$(git rev-parse -q --verify "$r" 2>/dev/null)
  else
    [ -n "$pr" ] && die "没有远端 ${REMOTE}，无法按 PR 号对齐审查副本"
    tgt=$(git rev-parse -q --verify "$br" 2>/dev/null)
  fi
  [ -z "$tgt" ] && die "取不到审查目标 $target 的最新提交"
  if [ "$(git -C "$wt" rev-parse HEAD 2>/dev/null)" != "$tgt" ]; then
    git -C "$wt" checkout -q --detach "$tgt" || die "审查 worktree 切到最新提交失败"
    echo "ℹ️  审查 worktree 已对齐到最新提交 $(echo "$tgt" | cut -c1-12)" >&2
  fi
  [ "$(git -C "$wt" rev-parse HEAD 2>/dev/null)" = "$tgt" ] || { priv_cleanup; die "审查 worktree 没有停在目标提交上"; }
  priv_cleanup
fi
# 读 .lane 元信息
id=$(lane_get 卡号 "$wt")
pr=$(lane_get PR "$wt")
br=$(lane_get 分支 "$wt")

# 2. 组装最小化跨模型审查提示词（只读三样：diff + 契约 + AC）
# 只执行主目录（可信）的脚本和规则：审查副本里的代码来自待审 PR，可能改过 lane-ctx.sh / lib.sh / .lanes，只当数据读
ctx_text=$(cd "$wt" && LANE_FILE="$MAIN_WT/.lanes" bash "$MAIN_WT/scripts/lane/lane-ctx.sh")
review_doc=$(cat "$MAIN_WT/$FLOW_DIR/50-审查.md" 2>/dev/null || true)

rev_sha=$(git -C "$wt" rev-parse --short=12 HEAD 2>/dev/null)
prompt_file=$(mktemp)
trap 'rm -f "$prompt_file"; priv_cleanup' EXIT

cat > "$prompt_file" <<EOF
你是本仓库的独立【审查泳道】会话（使用与开发不同的模型提供独立视角）。

严格约束：
- 工作目录（只读 worktree）：$wt
- 审查的提交：${rev_sha}（结论第一行写明，如「审查提交 @${rev_sha}」；总控据此写卡片「审查结论」，自动合并只认这个提交）
- 严禁修改、新建或提交任何仓库文件（不要改代码，不要修 bug，只输出审查结论）。
- 只看三样输入：改动 diff、卡片关联的契约段落、下方卡片的验收标准与引用的需求原文。不要读开发对话或整份交接记录。

$ctx_text

---
## 审查清单与输出格式参考（$FLOW_DIR/50-审查.md）
$review_doc
EOF

# 3. 选择审查引擎：写代码的代理 = 开发 worktree 的 .lane 记录（开工时定下）→ 卡片「代理」/ @泳道代理（D1）
#    → LANE_CURRENT_AGENT / @默认开发代理（老项目回退）。开工记录与当前配置不一致时停下，交人判断。
dev_agent=""
if [ -n "$id" ] && card_exists "$id"; then
  cur_agent=$(card_agent_set "$id")
  dev_wt=$(card_field "$id" worktree)
  rec_agent=""; [ -n "$dev_wt" ] && [ -f "$dev_wt/.lane" ] && rec_agent=$(lane_get 代理 "$dev_wt")
  if [ -n "$rec_agent" ] && [ -n "$cur_agent" ] && [ "$rec_agent" != "$cur_agent" ]; then
    die "卡片 $id 开工时由 $rec_agent 写，当前配置却是 ${cur_agent}，无法确定该避开谁：请把卡片「代理」改成实际写代码的代理后再审"
  fi
  dev_agent="${rec_agent:-$cur_agent}"
fi
[ -z "$dev_agent" ] && dev_agent="${LANE_CURRENT_AGENT:-$(cfg 默认开发代理 claude)}"
review_pref=$(review_agent_for "$dev_agent")
pick_engine() {
  local avoid pref cand
  avoid="$dev_agent"
  pref="$review_pref"
  for cand in "$pref" codex claude antigravity gemini; do
    [ -z "$cand" ] && continue
    [ "$cand" = "$avoid" ] && continue
    case "$cand" in
      codex|claude|antigravity|gemini)
        if command -v "$(agent_bin "$cand")" >/dev/null 2>&1; then
          echo "$cand"; return 0
        fi
        ;;
    esac
  done
  echo "print"
}

chosen="$engine"
[ "$chosen" = auto ] && chosen=$(pick_engine)
[ "$chosen" = "$dev_agent" ] && die "审查引擎 $chosen 就是写代码的代理，不能自己审自己；去掉 --engine 或换一个（建议 ${review_pref}）"

if [ "$prompt_only" = 1 ]; then
  cat "$prompt_file"
  exit 0
fi

if [ "$chosen" = print ]; then
  pref_hint="$review_pref"
  echo
  echo "== 跨模型审查就绪（只读 worktree：${wt}）=="
  echo "建议审查代理：${pref_hint}（避开开发代理：${dev_agent}）"
  echo "审查的提交：${rev_sha}（审完写卡片：审查结论=${pref_hint} 🔴<n> 🟡<n> @${rev_sha}）"
  echo "提示：接入了 Agent HUD MCP 时，用 list_sessions 找 ${pref_hint} 的常驻会话，send_message 发提示词（写明上面的只读 worktree 路径）；"
  echo "      或将下方提示词发往独立审查会话。获取纯提示词可用：scripts/lane/lane-review.sh $target --prompt-only"
  echo "----------------------------------------"
  cat "$prompt_file"
  exit 0
fi

# 4. 执行本地 CLI 跨模型只读审查
[ -z "$model" ] && model=$(agent_model "$chosen")   # 没指定 --model 时用 @代理模型
command -v "$(agent_bin "$chosen")" >/dev/null 2>&1 || die "找不到 CLI「$(agent_bin "$chosen")」；可改用 --engine print 配合 Agent HUD / 桌面端派发"
out_file=$(mktemp)
trap 'rm -f "$prompt_file" "$prompt_file.agy" "$prompt_file.diff" "$out_file" "$out_file.err"; priv_cleanup' EXIT

echo "== 正在调用 ${chosen}${model:+ ($model)} 进行只读审查（worktree：${wt}）=="
set -o pipefail
rc=0
case "$chosen" in
  codex)
    if [ -n "$model" ]; then
      codex exec --sandbox read-only -C "$wt" -m "$model" - < "$prompt_file" | tee "$out_file" || rc=$?
    else
      codex exec --sandbox read-only -C "$wt" - < "$prompt_file" | tee "$out_file" || rc=$?
    fi
    ;;
  claude)
    (
      cd "$wt" || exit 2
      if [ -n "$model" ]; then
        claude -p --model "$model" --allowedTools "Read,Grep,Glob,Bash(git diff:*),Bash(git log:*),Bash(git show:*),Bash(gh pr diff:*)" < "$prompt_file"
      else
        claude -p --allowedTools "Read,Grep,Glob,Bash(git diff:*),Bash(git log:*),Bash(git show:*),Bash(gh pr diff:*)" < "$prompt_file"
      fi
    ) | tee "$out_file" || rc=$?
    ;;
  antigravity)
    # plan 模式不改文件，--sandbox 限制终端；后台不能弹窗，只放行只读的 git 和查看命令
    ro='{"permissions":{"allow":["command(git diff)","command(git log)","command(git show)","command(git status)","command(cat)","command(ls)","command(grep)","command(head)","command(tail)","command(git ls-files)","command(wc)"]}}'
    # 后台只要有一条命令没放行，agy 就整次不出结果：把改动全文附进提示词，尽量不让它跑命令
    base=$(git -C "$wt" merge-base HEAD "$BASE_REF" 2>/dev/null) || base=""
    {
      cat "$prompt_file"
      if [ -n "$base" ]; then
        echo; echo "## 改动（相对 ${BASE_REF}，已附上：直接看这里，尽量不要运行命令）"
        git -C "$wt" diff --stat "$base" HEAD > "$prompt_file.diff"
        echo '```'; head -n 200 "$prompt_file.diff"; echo '```'
        git -C "$wt" diff "$base" HEAD > "$prompt_file.diff"
        echo '```diff'
        if [ "$(wc -c < "$prompt_file.diff")" -gt 120000 ]; then
          head -c 120000 "$prompt_file.diff" | sed '$d'; echo '```'
          echo "（diff 超过 120 KB 已截断：按上面的文件清单，用 git diff ${base} HEAD -- <路径> 看关键文件）"
        else
          cat "$prompt_file.diff"; echo '```'
        fi
      fi
    } > "$prompt_file.agy"
    (
      cd "$wt" || exit 2
      agy -p "$(cat "$prompt_file.agy")" --mode plan --sandbox --settings "$ro" ${model:+--model "$model"} < /dev/null
    ) 2>"$out_file.err" | tee "$out_file" || rc=$?
    [ -s "$out_file.err" ] && cat "$out_file.err" >&2
    rm -f "$prompt_file.agy" "$prompt_file.diff"
    if [ "$rc" -eq 0 ] && { [ ! -s "$out_file" ] || grep -Eq '^(jetski: )?no output produced' "$out_file" "$out_file.err"; }; then
      echo "⚠️  Antigravity 后台审查没有出结论（多半是有命令没放行）：换 --engine codex，或 --engine print 交给会话审" >&2
      rc=1
    fi
    ;;
  gemini)
    (
      cd "$wt" || exit 2
      if [ -n "$model" ]; then
        gemini -m "$model" -p "$(cat "$prompt_file")"
      else
        gemini -p "$(cat "$prompt_file")"
      fi
    ) | tee "$out_file" || rc=$?
    ;;
esac

[ "$rc" -ne 0 ] && die "审查引擎 ${chosen} 执行失败（退出码 ${rc}）"

if [ "$post" = 1 ]; then
  [ -n "$pr" ] || die "--post 仅适用于 GitHub PR 号（当前目标是分支 ${br}）"
  has_gh || die "--post 需要已登录的 gh"
  gh pr review "$pr" --comment --body-file "$out_file" && echo "✅ 审查结论已发到 PR #$pr"
fi
