#!/usr/bin/env bash
# 后台派卡（总控用）：按卡片的代理，在卡的 worktree 里用命令行无人值守地跑完这张卡，跑完推分支、开 PR。
# 用法：lane-run.sh <卡号> [--model <模型>] [--note <补充说明>] [--no-pr] [--dry-run]
#   代理：卡片「代理」→ .lanes「@泳道代理」；codex 用 `codex exec`（沙箱只能写本 worktree），antigravity 用 `agy -p`（@后台放行 白名单）
#   模型：--model → 卡片「模型」→ .lanes「@代理模型」→ 命令行自己的默认
#   claude 的卡不走这里：总控在桌面版开会话（人点授权）
#   --note     附在派工说明前的补充，如审查退回的必须修复项（重跑修复时用）
#   --no-pr    只在本地提交，不推分支、不开 PR
#   --dry-run  只打印将要执行的命令，不运行
# 先用 lane-new.sh 建好 worktree。总控用后台方式运行本脚本，结束时会收到通知。推送前脚本自己再跑一次 lane-check。
# 退出码：0 做完（有新提交，PR 已开或 --no-pr）· 1 代理失败或结果不合格（不推送）· 2 用法或环境错误
#         3 代理写了 BLOCKED.md（卡住，要人看）· 4 跑完但没有新提交 · 5 claude 的卡，改用桌面版会话
case "${1:-}" in -h|--help) sed -n '2,12p' "$0"; exit 0;; esac
. "$(dirname "$0")/lib.sh"

id=""; model=""; note=""; pr=1; dry=0
while [ $# -gt 0 ]; do
  case "$1" in
    --model) model="${2:-}"; [ -z "$model" ] && die "--model 要跟模型名"; shift 2;;
    --note) note="${2:-}"; [ -z "$note" ] && die "--note 要跟说明"; shift 2;;
    --no-pr) pr=0; shift;;
    --dry-run) dry=1; shift;;
    -h|--help) sed -n '2,12p' "$0"; exit 0;;
    -*) die "未知选项：$1";;
    *) [ -z "$id" ] && id="$1" || die "多余参数：$1"; shift;;
  esac
done
[ -z "$id" ] && { sed -n '2,12p' "$0"; exit 2; }
[ "$ROOT" = "$MAIN_WT" ] || die "在主目录运行（总控）"
card_exists "$id" || die "没有任务卡 $id"
wt=$(card_field "$id" worktree); br=$(card_field "$id" 分支)
[ -n "$wt" ] && [ -f "$wt/.lane" ] || die "$id 还没有 worktree：先运行 scripts/lane/lane-new.sh $id"
[ -n "$br" ] && [ "$br" != HEAD ] && [ "$br" != "$MAIN_BRANCH" ] || die "$id 的卡片分支「${br}」不对，不能在上面跑"
on_card_branch() { [ "$(git -C "$wt" symbolic-ref --short -q HEAD 2>/dev/null)" = "$br" ]; }
on_card_branch || die "$wt 当前不在卡片分支 $br 上"

agent=$(card_dev_agent "$id")
if [ "$agent" = claude ]; then
  echo "ℹ️  $id 由 claude 写：总控在桌面版开会话（工作目录 ${wt}，第一句话「开工」），人点授权"
  exit 5
fi
case "$agent" in codex|antigravity) ;; *) die "$id 的代理是 ${agent}，lane-run.sh 只支持 codex / antigravity";; esac
bin=$(agent_bin "$agent")
[ -z "$model" ] && model=$(card_model "$id" "$agent")
gitdir=$(cd "$wt" && cd "$(git rev-parse --git-common-dir)" && pwd -P) && [ -n "$gitdir" ] || die "找不到 $wt 的主仓库 .git"   # worktree 的提交要写进主仓库的 .git
logdir="$gitdir/lane-run"; log="$logdir/$id.log"
[ -e "$wt/BLOCKED.md" ] && die "$wt/BLOCKED.md 还在：先看完卡住的原因并删掉它，再重跑"
[ -n "$(git -C "$wt" status --porcelain)" ] && die "$wt 有未提交的改动：先让总控看一眼，提交或清掉再跑"

ctx=$(cd "$wt" && bash "$MAIN_WT/scripts/lane/lane-ctx.sh") || die "生成派工说明失败"
prompt="你是这张卡的开发代理，在后台无人值守运行：没有人能回答问题，也不会有人点确认。

先读完下面的派工说明，按它把「完成标志」的第 1～3 条做完（验收命令实跑通过、lane-check 通过、写好交接记录），然后在当前分支本地提交。
- 只改卡片【可改】范围内的文件，外加交接记录。不要切换分支。
- 不要 push，不要开 PR，不要回复总控：这几步由总控的脚本做（完成标志第 4、5 条跳过）。
- 做不下去（需求不清、要人定、验收命令反复失败、需要改范围外的文件）：把原因和你已经做到哪一步写进工作目录根下的 BLOCKED.md（不要提交它），然后结束。
${note:+
## 总控补充（优先处理）
$note
}
$ctx"

# @后台放行：逗号分隔，每项是一条命令前缀（可以多个词，如「git commit」「npm test」）；转成 agy 的 command(...) 规则
allow=$(cfg 后台放行 "git add, git commit, git status, git diff, git log, git show, ls, cat, head, tail, grep, pwd, mkdir, bash scripts/lane/lane-check.sh")
settings=$(printf '%s\n' "$allow" | tr ',' '\n' | awk '
  { sub(/^[ \t]+/, ""); sub(/[ \t]+$/, ""); if ($0 == "") next; gsub(/\\/, "&&"); gsub(/"/, "\\\""); r[++n] = $0 }
  END { printf "{\"permissions\":{\"allow\":["; for (i = 1; i <= n; i++) printf "%s\"command(%s)\"", (i > 1 ? "," : ""), r[i]; printf "]}}" }')

echo "== $id → ${agent}${model:+（${model}）}  worktree：$wt"
echo "   日志：$log"
if [ "$dry" = 1 ]; then
  case "$agent" in
    codex) echo "   [预览] codex exec --sandbox workspace-write --add-dir '$gitdir' -C '$wt'${model:+ -m '$model'} - < <派工说明>";;
    antigravity) echo "   [预览] (cd '$wt' && agy -p <派工说明> --mode accept-edits --add-dir '$gitdir' --settings '$settings'${model:+ --model '$model'})";;
  esac
  exit 0
fi

command -v "$bin" >/dev/null 2>&1 || die "找不到命令 ${bin}：按标准包 README 把它加进 PATH（已开着的会话要新开才看得到新 PATH）"
mkdir -p "$logdir" || die "建不了日志目录 $logdir"
# BLOCKED.md 不让 git add -A 收进去（info/exclude 对所有 worktree 生效）
grep -Fqx 'BLOCKED.md' "$gitdir/info/exclude" 2>/dev/null || { mkdir -p "$gitdir/info" && printf '\nBLOCKED.md\n' >> "$gitdir/info/exclude"; }
before=$(git -C "$wt" rev-parse HEAD)
start=$(date +%s); rc=0
case "$agent" in
  codex) printf '%s\n' "$prompt" | codex exec --sandbox workspace-write --add-dir "$gitdir" -C "$wt" ${model:+-m "$model"} - > "$log" 2>&1 || rc=$?;;
  antigravity) (cd "$wt" && agy -p "$prompt" --mode accept-edits --add-dir "$gitdir" --settings "$settings" ${model:+--model "$model"} < /dev/null) > "$log" 2>&1 || rc=$?;;
esac
secs=$(( $(date +%s) - start ))
new=$(git -C "$wt" rev-list --count "$before..HEAD" 2>/dev/null || echo 0)
echo "   用时 ${secs} 秒，新提交 $new 个，${bin} 退出码 $rc"
tail_log() { echo "   日志最后几行："; tail -15 "$log" | sed 's/^/   /'; }

if [ -e "$wt/BLOCKED.md" ]; then
  echo "⛔ $id 卡住了（$wt/BLOCKED.md）："; sed 's/^/   /' "$wt/BLOCKED.md"; exit 3
fi
if ! on_card_branch; then
  echo "❌ 代理把 $wt 切离了卡片分支 ${br}，不推送：总控看日志处理"; tail_log; exit 1
fi
if [ "$rc" -ne 0 ]; then
  echo "❌ ${bin} 失败（退出码 ${rc}），已有 $new 个本地提交，不推送"; tail_log; exit 1
fi
# agy 后台碰到没放行的命令会整次中止，退出码却是 0
if [ "$agent" = antigravity ] && { [ ! -s "$log" ] || grep -Eq '^(jetski: )?no output produced' "$log"; }; then
  echo "❌ agy 中途停了（多半是有命令没加进 @后台放行），已有 $new 个本地提交，不推送"; tail_log; exit 1
fi
if ! git -C "$wt" merge-base --is-ancestor "$before" HEAD; then
  echo "❌ 代理改写了运行前的提交历史（如 --amend），不推送：总控检查后再处理"; tail_log; exit 1
fi
if [ "$new" = 0 ]; then
  echo "⚠️  $id 跑完没有新提交"; tail_log; exit 4
fi
fork=$(git -C "$wt" merge-base "$BASE_REF" HEAD 2>/dev/null) || fork="$before"
if git -C "$wt" log -m --format= --name-only "$fork..HEAD" | grep -Fiqx 'BLOCKED.md'; then
  echo "⛔ 分支历史里有 BLOCKED.md，不推送：总控看原因后改掉那次提交"; exit 3
fi
git -C "$wt" log --oneline "$before..HEAD" | sed 's/^/   /'
if ! git -C "$wt" diff --quiet || ! git -C "$wt" diff --cached --quiet; then
  echo "❌ 代理改了已跟踪的文件却没提交，不推送："; git -C "$wt" status --short | sed 's/^/   /'; exit 1
fi
dirty=$(git -C "$wt" status --porcelain)
[ -n "$dirty" ] && { echo "⚠️  还有未跟踪的文件（不会推送；重跑 --note 前要先清掉）："; printf '%s\n' "$dirty" | sed 's/^/   /'; }
# 代理可能用 --no-verify 绕过提交钩子：推送前在这里再查一次越界
if ! chk=$(cd "$wt" && bash "$MAIN_WT/scripts/lane/lane-check.sh" 2>&1); then
  echo "❌ lane-check 没过，不推送："; printf '%s\n' "$chk" | tail -15 | sed 's/^/   /'; exit 1
fi

if [ "$pr" = 0 ]; then echo "✅ $id 已在本地提交（--no-pr）"; exit 0; fi
git remote | grep -Fqx "$REMOTE" || { echo "✅ $id 已在本地提交（没有远端 ${REMOTE}，跳过推送和 PR）"; exit 0; }
git -C "$wt" push -u "$REMOTE" "HEAD:refs/heads/$br" >> "$log" 2>&1 || die "推送 ${br} 失败（见 ${log}）：总控处理后手动推送"
if ! has_gh; then echo "✅ $id 已推送 ${br}（没有可用的 gh，PR 请手动开）"; exit 0; fi
num=$(gh pr list --head "$br" --state open --json number --jq '.[0].number // empty' 2>/dev/null) || num=""
if [ -z "$num" ]; then
  title="${br%%/*}($(card_field "$id" 泳道)): $id $(card_field "$id" 标题)"
  body="卡片：$CARD_DIR/$id.md · 写代码：${agent}${model:+（${model}）} · 后台运行（lane-run.sh）"
  [ -f "$wt/$HANDOFF_DIR/$id.md" ] && body="$body

$(cat "$wt/$HANDOFF_DIR/$id.md")"
  gh pr create --head "$br" --base "$MAIN_BRANCH" --title "$title" --body "$body" >> "$log" 2>&1 \
    || die "开 PR 失败（见 ${log}）：分支 ${br} 已推送，总控手动开 PR"
  num=$(gh pr list --head "$br" --state open --json number --jq '.[0].number // empty' 2>/dev/null) || num=""
fi
echo "✅ $id 已推送并开 PR #${num:-?}：总控核对后 lane-status.sh $id 待审查 PR=#${num:-?}，再派审（lane-review.sh）"
