#!/usr/bin/env bash
# 泳道隔离检查：本分支（相对 main 的分叉点）+ 工作区的改动，是否都落在泳道 / 卡片允许的范围内。
# 用法：lane-check.sh <泳道> [卡片可改路径…]
#   例：lane-check.sh 后端 'server/wy-modules/wy-billing/*' 'api/billing.yaml'
# 环境变量：LANE_BASE（对比基线，默认 origin/main）· LANE_FILE（规则文件，默认 <仓库根>/.lanes）
#           LANE_BEHIND_MAX（落后基线多少个提交开始告警，默认 20）
# 退出码：0 通过（可有告警）· 1 有越界 · 2 用法或环境错误
set -u
set -f   # 路径模式按字面传递，不让 shell 展开

lane="${1:-}"; shift 2>/dev/null || true
[ -z "$lane" ] && { echo "用法：$0 <泳道> [卡片可改路径…]"; exit 2; }
card_pats="$*"

root=$(git rev-parse --show-toplevel 2>/dev/null) || { echo "不在 git 仓库里"; exit 2; }
cd "$root"
rules="${LANE_FILE:-$root/.lanes}"
[ -f "$rules" ] || { echo "找不到规则文件 $rules（参考 lanes.example）"; exit 2; }
base_ref="${LANE_BASE:-origin/main}"

# 读规则：泳道行的第一列是名字，其余是模式
rule() { awk -v k="$1" '$1==k { $1=""; sub(/^ +/, ""); print; exit }' "$rules"; }
lane_pats=$(rule "$lane")
grep -qE "^$lane[[:space:]]" "$rules" || { echo "规则文件里没有泳道「$lane」，可选：$(awk '!/^#/ && !/^!/ && NF {printf "%s ", $1}' "$rules")"; exit 2; }
common_pats=$(rule '!公共'); deny_pats=$(rule '!禁止'); addonly_pats=$(rule '!只增'); owner_pats=$(rule '!总控专属')

match() {  # match <文件> <模式列表>
  local f="$1" p
  for p in $2; do case "$f" in $p) return 0;; esac; done
  return 1
}

fail=0; warn=0
ok()  { echo "✅ $*"; }
bad() { echo "❌ $*"; fail=$((fail+1)); }
wrn() { echo "⚠️  $*"; warn=$((warn+1)); }

echo "== 泳道隔离检查：$lane @ $(basename "$root") =="

# 1. 位置：开发泳道不能在主目录（主 worktree）里干活
if [ "$(git rev-parse --git-dir)" = "$(git rev-parse --git-common-dir)" ]; then
  case "$lane" in 总控|审查|验收) ok "在主目录（$lane 允许）";;
                  *) bad "在主目录里做$lane：开发泳道必须用独立 worktree";; esac
else ok "在独立 worktree"; fi

# 2. 分支命名：<类型>/<卡号>-<短名>
br=$(git rev-parse --abbrev-ref HEAD)
if echo "$br" | grep -qE '^(feat|fix|docs|test|refactor|perf|build|chore|ci)/[0-9]+[a-z]?-[a-z0-9-]+$'; then ok "分支名 $br"
elif [ "$br" = main ]; then case "$lane" in 总控|审查|验收) ok "分支 main";; *) bad "在 main 上做$lane";; esac
else wrn "分支名 $br 不符合 <类型>/<卡号>-<短名>"; fi

# 3. 提交钩子
if [ -d .githooks ] && [ "$(git config core.hooksPath)" != ".githooks" ]; then
  wrn "未启用提交钩子：git config core.hooksPath .githooks"; fi

# 4. 与基线的距离
if git rev-parse -q --verify "$base_ref" >/dev/null; then
  behind=$(git rev-list --count "HEAD..$base_ref")
  [ "$behind" -gt "${LANE_BEHIND_MAX:-20}" ] && wrn "落后 $base_ref $behind 个提交，先 git fetch && git merge $base_ref"
  base=$(git merge-base HEAD "$base_ref")
else wrn "找不到基线 $base_ref，只检查工作区"; base=HEAD; fi

# 5. 收集改动（已提交 + 暂存 + 未暂存 + 未跟踪）
changes=$( {
  git -c core.quotepath=off diff --no-renames --name-status "$base" HEAD
  git -c core.quotepath=off diff --no-renames --name-status HEAD
  git -c core.quotepath=off ls-files --others --exclude-standard | sed 's/^/A\t/'
} | awk -F'\t' 'NF>=2 && !seen[$2]++ { print substr($1,1,1) "\t" $2 }')

n=0; out=0
while IFS="$(printf '\t')" read -r st f; do
  [ -z "${f:-}" ] && continue
  n=$((n+1))
  if match "$f" "$deny_pats"; then bad "禁止改动：$f"; out=$((out+1)); continue; fi
  if [ "$lane" != 总控 ] && match "$f" "$owner_pats"; then bad "总控专属（单写者）：$f"; out=$((out+1)); continue; fi
  if [ "$st" != A ] && match "$f" "$addonly_pats"; then bad "只增路径被改 / 删（$st）：$f"; out=$((out+1)); continue; fi
  if [ "$lane_pats" = "-" ]; then bad "只读泳道有改动：$f"; out=$((out+1)); continue; fi
  if match "$f" "$common_pats"; then continue; fi
  if ! match "$f" "$lane_pats"; then bad "超出泳道「$lane」：$f"; out=$((out+1)); continue; fi
  if [ -n "$card_pats" ] && ! match "$f" "$card_pats"; then bad "超出卡片【可改】：$f"; out=$((out+1)); fi
done <<EOF
$changes
EOF
[ "$out" -eq 0 ] && ok "改动 $n 个文件，全部在范围内"

echo "== 结果：越界 $fail · 告警 $warn =="
[ "$fail" -eq 0 ]
