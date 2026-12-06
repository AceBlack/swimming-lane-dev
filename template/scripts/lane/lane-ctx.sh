#!/usr/bin/env bash
# 派工说明 / 上下文包：泳道会话开工时运行，只给这张卡需要的最少内容。
# 用法：lane-ctx.sh            读本 worktree 的 .lane
#       lane-ctx.sh <卡号>     总控预览某张卡的派工说明
. "$(dirname "$0")/lib.sh"

preview=0; br_meta=""; ports=""; db=""
if [ -n "${1:-}" ]; then
  preview=1; id="$1"; card_exists "$id" || die "没有任务卡 $CARD_DIR/$id.md"
  lane=$(card_field "$id" 泳道); pr=""
  ports=$(card_ports "$id")
  [ "$(card_field "$id" 测试库)" = 是 ] && db=$(card_db "$id")
else
  [ -f "$ROOT/.lane" ] || die "本目录没有 .lane。总控请看 $FLOW_DIR/30-总控.md；开发会话请让总控运行 lane-new.sh"
  lane=$(lane_get 泳道); id=$(lane_get 卡号); pr=$(lane_get PR); br_meta=$(lane_get 分支)
  ports=$(lane_get 端口); db=$(lane_get 测试库)
fi
doc=$(lane_doc "$lane")

# 需求段落：PRD 里以 "### REQ-xxx" 开头的小节，取到同级或更高级标题为止
req_section() {
  grep -rlE "^#+ $1([ ：:]|$)" "$MAIN_WT/$REQ_DIR" 2>/dev/null | head -1 | while read -r f; do
    awk -v id="$1" '
      !p && match($0, /^#+ /) { lv = RLENGTH - 1; s = substr($0, RLENGTH + 1); if (index(s, id) == 1 && substr(s, length(id) + 1, 1) !~ /[0-9A-Za-z-]/) { p = 1; print; next } }
      p && match($0, /^#+ /) { if (RLENGTH - 1 <= lv) exit }
      p { print }' "$f"
    echo "（出自 ${f#$MAIN_WT/}）"
  done
}
handoff() { local f="$MAIN_WT/$HANDOFF_DIR/$1.md"; if [ -f "$f" ]; then cat "$f"; else git show "$BASE_REF:$HANDOFF_DIR/$1.md" 2>/dev/null || echo "（没有找到 $HANDOFF_DIR/$1.md）"; fi; }

title=""; [ -n "$id" ] && title=$(card_field "$id" 标题)
echo "# [$lane] ${id:-} $title"
echo
echo "工作目录：$ROOT    分支：${br_meta:-$(git rev-parse --abbrev-ref HEAD)}"
[ -n "$ports" ] && echo "端口：$ports${db:+    测试库：$db}"
echo "本泳道规范：${doc}（只读与你泳道相关的这一份）"
echo

case "$lane" in
审查)
  if [ -n "$pr" ]; then
    cat <<EOF
## 你的任务：审查 PR #$pr
只看三样东西，不读实现过程、不读整份交接记录：
1. 改动：\`gh pr diff $pr\`（先看 \`gh pr diff $pr --name-only\`）
2. 契约：$(card_field "$id" 契约 2>/dev/null)
3. 验收标准：下方卡片的「验收标准」
清单与结论格式见 ${doc}。结论通过 stdin 发进 PR（不要在只读 worktree 建文件）：
\`gh pr review $pr --comment --body-file - <<'EOF' ... EOF\`
你是只读泳道：不改文件、不提交、不推送。
EOF
  else
    cat <<EOF
## 你的任务：审查分支 ${br_meta:-HEAD}
只看三样东西，不读实现过程、不读整份交接记录：
1. 改动：\`git diff $BASE_REF...HEAD --name-only\`，再 \`git diff $BASE_REF...HEAD\`
2. 契约：$(card_field "$id" 契约 2>/dev/null)
3. 验收标准：下方卡片的「验收标准」
清单与结论格式见 ${doc}。将结论按格式直接回复用户（或发到对应平台的 MR / PR 评论）。
你是只读泳道：不改文件、不提交、不推送。
EOF
  fi
  ;;
验收)
  cat <<EOF
## 你的任务：验收 ${pr:+PR #$pr}${pr:-${br_meta:-$BASE_REF}}
按卡片「验收标准」逐条走查运行中的系统，每条留证据（命令输出、页面文字、截图存到仓库外 ../$REPO_NAME-evidence/）。
发现问题：\`gh issue create --label 补漏\`（或记录给总控），正文写卡号、复现步骤、期望与实际。
结论写进 PR 评论（可用 \`--body-file -\` 管道）或验收 Issue，格式见 ${doc}。你是只读泳道：不改文件、不提交。
EOF
  ;;
*)
  cat <<EOF
## 你的边界
- 可改：$(card_field "$id" 可改)（同时受泳道「${lane}」范围限制：$(rule "$lane")）
- 公共可写：$HANDOFF_DIR/$id.md（只写本卡这一份）
- 不碰：任务卡、看板（$(rule '!总控专属')）；禁止：$(rule '!禁止')
- 卡片要改？写进 PR 描述的「卡片变更建议」，由总控处理
开工第一条回复先写**边界声明**：我是 [$lane] ${id}，只改上面「可改」的路径。
EOF
  ;;
esac

if [ -n "$id" ]; then
  echo
  echo "## 卡片 $CARD_DIR/$id.md"
  card_text "$id"
  reqs=$(card_list_field "$id" 需求)
  if [ -n "$reqs" ]; then
    echo; echo "## 引用的需求"
    for r in $reqs; do req_section "$r"; echo; done
  fi
  deps=$(card_list_field "$id" 依赖)
  if [ -n "$deps" ]; then
    echo "## 前置卡交接"
    for d in $deps; do echo "### $d"; handoff "$d"; echo; done
  fi
fi

case "$lane" in 审查|验收) exit 0;; esac
cat <<EOF
## 完成标志（全部做到才算完成）
1. 验收命令实跑通过：$(card_field "$id" 验收命令)
2. \`scripts/lane/lane-check.sh\` 通过（提交钩子会自动跑）
3. 写好 $HANDOFF_DIR/$id.md（模板 $HANDOFF_DIR/_模板.md）
4. PR 已开（标题 \`<类型>(<范围>): $id <说明>\`，描述按模板），CI 绿
5. 回复总控：「$id 已完成 #PR号」

## 止损
- 需求 / 契约里没有的规则：不自己定。\`gh issue create --label 待人定\`，写进交接记录，停在那一步
- 契约有缺口：\`gh issue create --label 补漏\`，不改契约文件（除非卡片【可改】包含）
- 上下文过半，或同一个问题修了 2 轮还不好：写交接记录，告诉用户换会话
EOF
