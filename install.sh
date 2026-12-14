#!/usr/bin/env bash
# 把多泳道标准装进一个仓库（新项目或已有项目都可以）。默认不覆盖已存在的文件。
# 用法：install.sh <目标仓库目录> [选项]
# 选项：
#   --preset <split|fullstack|backend>  .lanes 预设（默认 split 前后端分离）
#   --agent <claude|agents|both>        写入 CLAUDE.md / AGENTS.md / 两者（默认 claude）
#   --labels                            用 gh 在 GitHub 仓库建 待人定 / 补漏 标签（需已登录 gh）
#   --upgrade                           升级已接入仓库：更新 scripts/lane/、.githooks/、CI 与 docs/流程/，不碰 .lanes 和业务文档；lane-check.yml 的 runs-on 被项目改过时保留项目的
#   --dry-run                           预览将执行的操作，不写入任何文件
set -u
src=$(cd "$(dirname "$0")" && pwd)

dst=""; preset="split"; agent="claude"; labels=0; upgrade=0; dry=0
usage() { sed -n '2,9p' "$0"; }

while [ $# -gt 0 ]; do
  case "$1" in
    --preset) preset="${2:-}"; [ -z "$preset" ] && { usage; exit 2; }; shift 2 ;;
    --agent) agent="${2:-}"; [ -z "$agent" ] && { usage; exit 2; }; shift 2 ;;
    --labels) labels=1; shift ;;
    --upgrade) upgrade=1; shift ;;
    --dry-run) dry=1; shift ;;
    -h|--help) usage; exit 0 ;;
    --*) echo "❌ 未知选项：$1" >&2; usage; exit 2 ;;
    *) [ -z "$dst" ] && dst="$1" || { echo "❌ 多余参数：$1" >&2; exit 2; }; shift ;;
  esac
done

[ -z "$dst" ] && { usage; exit 2; }
case "$preset" in
  split) lanes_src="$src/template/.lanes" ;;
  fullstack|backend) lanes_src="$src/presets/$preset.lanes" ;;
  *) echo "❌ 未知预设「${preset}」，可选：split | fullstack | backend" >&2; exit 2 ;;
esac
case "$agent" in
  claude|agents|both) ;;
  *) echo "❌ 未知 --agent「${agent}」，可选：claude | agents | both" >&2; exit 2 ;;
esac
[ -f "$lanes_src" ] || { echo "❌ 找不到预设文件：$lanes_src" >&2; exit 2; }

dst=$(cd "$dst" 2>/dev/null && pwd) || { echo "❌ 目录不存在：$dst" >&2; exit 2; }
git -C "$dst" rev-parse --show-toplevel >/dev/null 2>&1 || { echo "❌ $dst 不是 git 仓库（先 git init）" >&2; exit 2; }
dst=$(git -C "$dst" rev-parse --show-toplevel)

copied=0; updated=0; skipped=0

is_upgradeable() {
  case "$1" in
    scripts/lane/*|.githooks/pre-commit|.github/workflows/lane-check.yml|docs/流程/*) return 0 ;;
    *) return 1 ;;
  esac
}

put() {  # put <源文件> <目标相对路径>
  local from="$1" rel="$2" to="$dst/$2"
  # 已有 .lanes 的项目（v1 升级接入）自有需求 / 口径文件，不放示例 PRD
  if [ "$rel" = docs/需求/PRD.md ] && [ "${had_lanes:-0}" = 1 ] && [ ! -e "$to" ]; then
    echo "  跳过（已有 .lanes，不放示例）：$rel"; skipped=$((skipped+1)); return
  fi
  if [ -e "$to" ]; then
    if [ "$upgrade" = 1 ] && is_upgradeable "$rel"; then
      # 项目改过 lane-check.yml 的 runs-on（如自托管 runner）时保留项目的那一行，其余按模板更新
      local merged="" kept=""
      if [ "$rel" = .github/workflows/lane-check.yml ]; then
        local own tpl
        own=$(grep -m1 -E '^[[:space:]]*runs-on:' "$to" 2>/dev/null)
        tpl=$(grep -m1 -E '^[[:space:]]*runs-on:' "$from")
        if [ -n "$own" ] && [ "$own" != "$tpl" ]; then
          merged=$(OWN="$own" awk '!d && /^[[:space:]]*runs-on:/ { print ENVIRON["OWN"]; d = 1; next } { print }' "$from") \
            && [ -n "$merged" ] || { echo "❌ 生成 $rel 失败" >&2; exit 1; }
          kept=" （保留项目自定义的 runs-on）"
        fi
      fi
      if [ -n "$merged" ]; then
        printf '%s\n' "$merged" | cmp -s - "$to" 2>/dev/null && { skipped=$((skipped+1)); return; }
      elif cmp -s "$from" "$to" 2>/dev/null; then
        skipped=$((skipped+1)); return
      fi
      if [ "$dry" = 1 ]; then echo "  [预览] 更新：$rel$kept"
      elif [ -n "$merged" ]; then
        printf '%s\n' "$merged" > "$to" || { echo "❌ 写入 $rel 失败" >&2; exit 1; }
        echo "  更新：$rel$kept"
      else mkdir -p "$(dirname "$to")"; cp "$from" "$to"; echo "  更新：$rel"; fi
      updated=$((updated+1)); return
    fi
    echo "  跳过（已存在）：$rel"; skipped=$((skipped+1)); return
  fi
  if [ "$dry" = 1 ]; then echo "  [预览] 新增：$rel"
  else mkdir -p "$(dirname "$to")"; cp "$from" "$to"; echo "  新增：$rel"; fi
  copied=$((copied+1))
}

append_line_safe() {  # append_line_safe <文件> <行>
  local f="$1" line="$2"
  if [ "$dry" = 1 ]; then
    grep -qxF "$line" "$f" 2>/dev/null || echo "  [预览] 追加到 $(basename "$f")：$line"
    return
  fi
  touch "$f"
  if ! grep -qxF "$line" "$f"; then
    [ -s "$f" ] && [ -n "$(tail -c 1 "$f")" ] && printf '\n' >> "$f"
    echo "$line" >> "$f"
  fi
}

append_agent_doc() {  # append_agent_doc <相对路径>
  local rel="$1" to="$dst/$1"
  if grep -q '<!-- 多泳道:开始' "$to" 2>/dev/null; then
    echo "  $rel 已含多泳道片段，跳过"
    return
  fi
  if [ "$dry" = 1 ]; then
    echo "  [预览] $rel 追加多泳道片段"
    return
  fi
  if [ -f "$to" ] && [ -s "$to" ]; then
    [ -n "$(tail -c 1 "$to")" ] && printf '\n' >> "$to"
    printf '\n' >> "$to"
  fi
  cat "$src/template/CLAUDE.lanes.md" >> "$to"
  echo "  $rel 已追加多泳道片段"
}

echo "== $([ "$upgrade" = 1 ] && echo "升级" || echo "安装")多泳道标准到 ${dst}（preset=$preset, agent=$agent$([ "$dry" = 1 ] && echo ", dry-run")）=="

# 安装前是否已有 .lanes（v1 升级接入）：必须在复制模板之前记下，否则新项目刚复制的 .lanes 也会被当成"已有"
had_lanes=0; [ -f "$dst/.lanes" ] && had_lanes=1
# 1. 模板文件（.lanes 按预设选源；CLAUDE.lanes.md 单独追加）
while IFS= read -r f; do
  [ -z "$f" ] && continue
  if [ "$f" = ".lanes" ]; then put "$lanes_src" ".lanes"
  else put "$src/template/$f" "$f"; fi
done < <(cd "$src/template" && find . -type f ! -name 'CLAUDE.lanes.md' ! -name '.DS_Store' | sed 's#^\./##' | sort)

# 2. 标准文档 → docs/流程/
for f in "$src"/标准/*.md; do
  put "$f" "docs/流程/$(basename "$f")"
done

if [ "$dry" = 0 ]; then
  chmod +x "$dst"/scripts/lane/*.sh "$dst/.githooks/pre-commit" 2>/dev/null
fi

# 3. CLAUDE.md / AGENTS.md
case "$agent" in
  claude) append_agent_doc "CLAUDE.md" ;;
  agents) append_agent_doc "AGENTS.md" ;;
  both)   append_agent_doc "CLAUDE.md"; append_agent_doc "AGENTS.md" ;;
esac

# 4. .gitignore
for p in /.lane /.claude/settings.local.json /.claude/worktrees/; do
  append_line_safe "$dst/.gitignore" "$p"
done

# 5. 提交钩子（保护已有 Husky / lefthook / 自定义 hooksPath，不静默覆盖）
existing_hooks=$(git -C "$dst" config --local core.hooksPath 2>/dev/null || true)
if [ -z "$existing_hooks" ]; then
  if [ "$dry" = 1 ]; then echo "  [预览] 设置 git config core.hooksPath .githooks"
  else git -C "$dst" config core.hooksPath .githooks; echo "  已启用提交钩子：core.hooksPath = .githooks"; fi
elif [ "$existing_hooks" = ".githooks" ]; then
  echo "  提交钩子已指向 .githooks"
else
  echo "  ⚠️  检测到已有 core.hooksPath = ${existing_hooks}，未覆盖以免影响现有钩子。"
  echo "      请在你现有的 pre-commit 钩子中追加一行："
  echo "        bash scripts/lane/lane-check.sh --staged || exit 1"
fi

# 6. GitHub 标签
if [ "$labels" = 1 ]; then
  if [ "$dry" = 1 ]; then
    echo "  [预览] 创建 GitHub 标签：待人定、补漏"
  else
    (cd "$dst" && gh label create 待人定 --color D93F0B --description "需要人拍板" --force &&
      gh label create 补漏 --color FBCA04 --description "缺口或缺陷，待总控分诊" --force) && echo "  已建 GitHub 标签：待人定、补漏"
  fi
fi

echo "== 完成：新增 $copied · 更新 $updated · 跳过 $skipped =="
if [ "$upgrade" = 1 ] && [ -f "$dst/.lanes" ]; then
  miss=""
  grep -q '^@泳道代理' "$dst/.lanes" || miss="$miss @泳道代理"
  grep -q '^@审查矩阵' "$dst/.lanes" || miss="$miss @审查矩阵"
  grep -q '^@段端口基数' "$dst/.lanes" || miss="$miss @段端口基数"
  grep -qF '[0-9]+[a-z]?-[A-Z]+' "$dst/.lanes" || miss="$miss @卡号格式(分段)"
  if [ -n "$miss" ]; then
    echo
    echo "ℹ️  .lanes 未被升级改动，缺少 v3 配置：${miss}"
    echo "   不补也能照旧运行；要用「按泳道分代理」和「功能号-段」卡号，请参照标准包 template/.lanes 的配置段手工补上。"
  fi
fi
if [ "$upgrade" = 0 ] && [ "$dry" = 0 ]; then
cat <<EOF

下一步（按顺序）：
1. 按项目目录核对并调整 .lanes（泳道路径、@开发线、@端口基数、@测试库命令、@WIP、@总控提交策略）
2. 先提交本次接入（必须在建第一个 worktree 之前提交，lane-check 会自动放行首次接入）：
     git add -A && git commit -m "chore: 接入多泳道协同标准"
3. 启动流程：
   - 新项目：在主目录开总控会话，说「按 docs/流程/30-总控.md 第二节启动项目」（从 REQ-01 写 PRD 开始）
   - 已有项目：在主目录开总控会话，说「按 docs/流程/30-总控.md 第二节B 接入存量项目」（先补项目地图，直接按迭代建卡）
4. GitHub：把 lane · 泳道隔离 设为分支保护必过检查；未加 --labels 的话手工建「待人定」「补漏」标签
EOF
fi
