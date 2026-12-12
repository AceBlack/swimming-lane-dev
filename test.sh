#!/usr/bin/env bash
# 多泳道开发标准包端到端自测脚本（仅依赖 bash + git，不修改当前目录）
set -u

PKG_DIR=$(cd "$(dirname "$0")" && pwd)
TMP=$(mktemp -d "${TMPDIR:-/tmp}/lane-test.XXXXXX")
trap 'rm -rf "$TMP"' EXIT

pass=0; fail=0
ok()  { echo "✅ $*"; pass=$((pass+1)); }
bad() { echo "❌ $*"; fail=$((fail+1)); }
assert_eq() {
  if [ "$1" = "$2" ]; then ok "$3"
  else bad "$3（期望：$2，实际：$1）"; fi
}
assert_contains() {
  if printf '%s' "$1" | grep -qF -- "$2"; then ok "$3"
  else bad "$3（未找到：$2）"; fi
}
assert_not_contains() {
  if ! printf '%s' "$1" | grep -qF -- "$2"; then ok "$3"
  else bad "$3（不应包含：$2）"; fi
}

init_repo() {
  local dir="$1"
  mkdir -p "$dir"
  git -C "$dir" init -q -b main
  git -C "$dir" config user.email "test@example.com"
  git -C "$dir" config user.name "Test"
}

echo "== 1. 语法检查 =="
if bash -n "$PKG_DIR/install.sh" "$PKG_DIR"/template/scripts/lane/*.sh "$PKG_DIR/template/.githooks/pre-commit"; then
  ok "全部脚本 bash -n 通过"
else
  bad "存在语法错误"
fi
if command -v python3 >/dev/null 2>&1; then
  if python3 - "$PKG_DIR" <<'PY'
import glob, os, re, sys
pkg = sys.argv[1]
files = [os.path.join(pkg, "install.sh"), os.path.join(pkg, "template/.githooks/pre-commit")] + glob.glob(os.path.join(pkg, "template/scripts/lane/*.sh"))
bad = []
for p in files:
    with open(p) as f:
        for i, line in enumerate(f, 1):
            for m in re.finditer(r"\$([A-Za-z_][A-Za-z0-9_]*)([^\x00-\x7f])", line):
                bad.append(f"{os.path.basename(p)}:{i}:{m.group(0)}")
if bad:
    print(" ", ", ".join(bad), file=sys.stderr)
    sys.exit(1)
PY
  then
    ok "全部脚本无 bash 3.2 非 ASCII 变量粘连隐患"
  else
    bad "存在未加花括号的 \$var+中文标点"
  fi
fi

echo; echo "== 2. install.sh：dry-run / preset / agent / Husky 保护 / 换行安全 / upgrade =="
r1="$TMP/repo-install"
init_repo "$r1"
printf 'node_modules/' > "$r1/.gitignore"  # 故意不带末尾换行
git -C "$r1" config core.hooksPath .husky

out=$("$PKG_DIR/install.sh" "$r1" --preset fullstack --agent both --dry-run 2>&1)
[ ! -f "$r1/.lanes" ] && ok "--dry-run 未写入文件" || bad "--dry-run 意外写入了文件"
assert_contains "$out" "core.hooksPath = .husky" "检测到已有 Husky hooksPath 提示"

out=$("$PKG_DIR/install.sh" --preset fullstack --agent both "$r1" 2>&1)
[ -f "$r1/.lanes" ] && [ -f "$r1/CLAUDE.md" ] && [ -f "$r1/AGENTS.md" ] && ok "参数乱序 + fullstack + both 安装成功" || bad "安装文件不全"
assert_contains "$(cat "$r1/.lanes")" "prisma/migrations/*" "fullstack 预设生效"
assert_eq "$(git -C "$r1" config core.hooksPath)" ".husky" "未覆盖已有 core.hooksPath"
grep -qxF "node_modules/" "$r1/.gitignore" && grep -qxF ".lane" "$r1/.gitignore" && ok ".gitignore 无尾随换行时未拼坏原行" || bad ".gitignore 追加损坏"

# 测试 --upgrade：保留自定义 .lanes，更新脚本
echo "# custom-keep" >> "$r1/.lanes"
echo "# old-script" > "$r1/scripts/lane/lane-guard.sh"
out=$("$PKG_DIR/install.sh" "$r1" --upgrade 2>&1)
assert_contains "$(cat "$r1/.lanes")" "# custom-keep" "--upgrade 保留 .lanes 自定义内容"
assert_not_contains "$(cat "$r1/scripts/lane/lane-guard.sh")" "# old-script" "--upgrade 刷新 scripts/lane/"

echo; echo "== 3. 完整业务流程（含远端 bare repo 模拟 PR 合并与分叉） =="
bare="$TMP/origin.git"
git init -q --bare -b main "$bare"
repo="$TMP/app"
init_repo "$repo"
git -C "$repo" remote add origin "$bare"

"$PKG_DIR/install.sh" "$repo" >/dev/null
git -C "$repo" add -A
git -C "$repo" commit -q -m "chore: 接入多泳道标准"
git -C "$repo" push -q -u origin main

# 写一份带 REQ-001 的 PRD
cat > "$repo/docs/需求/PRD.md" <<'EOF'
# App PRD
### REQ-001 用户绑定
- AC-001-1：Given 有效码 When 绑定 Then 成功
### REQ-002 账单查询
- AC-002-1：Given 已登录 When 查询 Then 返回列表
EOF

# 写测试卡：BE-01、BE-02、BE-03a、BE-03b、FIX-01
cat > "$repo/docs/任务卡/BE-01.md" <<'EOF'
---
卡号: BE-01
标题: 用户绑定 | 接口
短名: user-bind
泳道: 后端
状态: 就绪
状态时间: 2026-12-06 07:00
需求: REQ-001
依赖:
可改: server/user/* server/db/migration/*_user.sql
契约: api/openapi.yaml#/user
验收命令: echo ok
测试库: 是
需验收: 否
估时: 1d
---
## 验收标准
- [ ] AC-001-1
EOF

cat > "$repo/docs/任务卡/BE-02.md" <<'EOF'
---
卡号: BE-02
标题: 账单查询
短名: billing-list
泳道: 后端
状态: 就绪
状态时间: 2026-12-06 07:00
需求: REQ-002
依赖:
可改: server/billing/* server/db/migration/*_billing.sql
契约: api/openapi.yaml#/billing
验收命令: echo ok
测试库: 否
需验收: 否
估时: 1d
---
EOF

cat > "$repo/docs/任务卡/BE-03a.md" <<'EOF'
---
卡号: BE-03a
标题: 拆卡A
短名: split-a
泳道: 后端
状态: 未就绪
状态时间: 2026-12-06 07:00
需求: REQ-001
依赖: BE-01
可改: server/split-a/*
验收命令: echo ok
测试库: 否
估时: 0.5d
---
EOF

cat > "$repo/docs/任务卡/BE-03b.md" <<'EOF'
---
卡号: BE-03b
标题: 拆卡B
短名: split-b
泳道: 后端
状态: 未就绪
状态时间: 2026-12-06 07:00
需求: REQ-001
依赖: BE-01
可改: server/split-b/*
验收命令: echo ok
测试库: 否
估时: 0.5d
---
EOF

cat > "$repo/docs/任务卡/FIX-01.md" <<'EOF'
---
卡号: FIX-01
标题: 修复空指针
短名: null-fix
泳道: 后端
状态: 就绪
状态时间: 2026-12-06 07:00
需求:
依赖:
可改: server/fix/*
验收命令: echo ok
测试库: 否
估时: 0.5d
---
EOF

mkdir -p "$repo/server/user/db/migration"
echo "-- v1" > "$repo/server/user/db/migration/V1__init.sql"
git -C "$repo" add -A
git -C "$repo" commit -q --no-verify -m "chore: 初始化卡片与已有迁移"
git -C "$repo" push -q origin main

# 3.1 验证 lane-board：标题含 |、前后缀重叠判断不误杀 *_user.sql vs *_billing.sql
board_out=$(cd "$repo" && bash scripts/lane/lane-board.sh)
assert_contains "$board_out" '用户绑定 \| 接口' "lane-board 正确转义标题中的 |"
(cd "$repo" && bash scripts/lane/lane-board.sh --write >/dev/null && bash scripts/lane/lane-board.sh --check >/dev/null) \
  && ok "lane-board --write & --check 通过" || bad "lane-board --check 失败"

# 3.2 验证 lane-health 中文路径 quotepath 不误报
# 此时 docs/看板.md 已修改但未提交，按规则不应判为「卡片/看板以外的未提交改动」
health_out=$(cd "$repo" && bash scripts/lane/lane-health.sh 2>&1 || true)
assert_contains "$health_out" "🟢 除卡片 / 看板外无未提交改动" "lane-health 正确识别中文路径 docs/看板.md（无 quotepath 误报）"

# 3.3 验证主目录有 .DS_Store 未跟踪文件时，lane-new.sh 的 pre-commit --staged 不被误拦
touch "$repo/.DS_Store"
git -C "$repo" add docs/看板.md && git -C "$repo" commit -q -m "chore(看板): 更新看板"
(cd "$repo" && bash scripts/lane/lane-new.sh BE-01 >/dev/null) \
  && ok "主目录含未跟踪 .DS_Store 时 lane-new.sh 正常通过 pre-commit --staged" || bad "lane-new.sh 被 .DS_Store 误拦"

# 验证 BE-02 与 BE-01 的 *_user.sql vs *_billing.sql 不误报重叠，可以并行开工
(cd "$repo" && bash scripts/lane/lane-new.sh BE-02 >/dev/null) \
  && ok "lane-new.sh 允许 *_user.sql 与 *_billing.sql 并行开工（无前缀误杀）" || bad "BE-02 被误判重叠"

# 验证 FIX-01 自动推导出 fix/ 分支
(cd "$repo" && bash scripts/lane/lane-new.sh FIX-01 >/dev/null)
fix_br=$(cd "$TMP/app-FIX-01" && git rev-parse --abbrev-ref HEAD)
assert_eq "$fix_br" "fix/FIX-01-null-fix" "FIX-01 自动使用 fix/ 分支前缀"

# 验证拆卡 BE-03a / BE-03b 端口不冲突
p3a=$(cd "$repo" && bash -c '. scripts/lane/lib.sh; card_ports BE-03a')
p3b=$(cd "$repo" && bash -c '. scripts/lane/lib.sh; card_ports BE-03b')
[ "$p3a" != "$p3b" ] && ok "拆卡端口不冲突：$p3a vs $p3b" || bad "拆卡端口冲突：$p3a"

# 验证 settings.local.json 包含 Write deny 与 PreToolUse lane-guard.sh
settings_be01=$(cat "$TMP/app-BE-01/.claude/settings.local.json")
assert_contains "$settings_be01" '"Write(//' "Layer 2 包含 Write deny"
assert_contains "$settings_be01" "lane-guard.sh" "Layer 2 包含 PreToolUse lane-guard.sh"

echo; echo "== 4. lane-guard.sh 实时白名单守卫 =="
wt1="$TMP/app-BE-01"
run_guard() {
  printf '{"tool_name":"Write","tool_input":{"file_path":"%s"}}' "$1" | (cd "$wt1" && bash scripts/lane/lane-guard.sh >/dev/null 2>&1)
}
run_guard "$wt1/server/user/Bind.java" && ok "guard 放行【可改】内文件" || bad "guard 误拦合法文件"
run_guard "$wt1/docs/交接记录/BE-01.md" && ok "guard 放行本卡交接记录" || bad "guard 误拦本卡交接"
run_guard "$wt1/server/billing/Bill.java" && bad "guard 漏拦跨模块文件" || ok "guard 实时拦截跨模块文件"
run_guard "$wt1/docs/交接记录/BE-02.md" && bad "guard 漏拦他卡交接" || ok "guard 实时拦截他卡交接"
run_guard "$wt1/.lanes" && bad "guard 漏拦总控专属 .lanes" || ok "guard 实时拦截 .lanes"
run_guard "$wt1/.env" && bad "guard 漏拦 .env" || ok "guard 实时拦截 .env"
run_guard "$wt1/server/user/db/migration/V1__init.sql" && bad "guard 漏拦已合入只增迁移" || ok "guard 实时拦截已合入只增迁移"
run_guard "/tmp/outside-evidence.png" && ok "guard 放行仓库外证据文件" || bad "guard 误拦仓库外文件"

echo; echo "== 5. lane-check.sh（越界 / 只增 / 禁止 / 禁止例外 / 交接 / CI 模式） =="
mkdir -p "$wt1/server/user" "$wt1/docs/交接记录"
echo "ok" > "$wt1/server/user/Bind.java"
echo "# BE-01" > "$wt1/docs/交接记录/BE-01.md"
(cd "$wt1" && bash scripts/lane/lane-check.sh >/dev/null) && ok "合法改动 + 本卡交接通过 lane-check" || bad "合法改动未通过 lane-check"

echo "secret" > "$wt1/.env"
(cd "$wt1" && bash scripts/lane/lane-check.sh >/dev/null) && bad "lane-check 漏拦 .env" || ok "lane-check 拦截 .env"
rm -f "$wt1/.env"

echo "FOO=" > "$wt1/server/user/.env.example"
(cd "$wt1" && bash scripts/lane/lane-check.sh >/dev/null) && ok "lane-check 放行 .env.example（!禁止例外）" || bad "lane-check 误拦 .env.example"

echo "-- tampered" >> "$wt1/server/user/db/migration/V1__init.sql"
(cd "$wt1" && bash scripts/lane/lane-check.sh >/dev/null) && bad "lane-check 漏拦修改已合入迁移" || ok "lane-check 拦截修改已合入迁移（!只增）"
git -C "$wt1" checkout -- server/user/db/migration/V1__init.sql

# 提交合法改动并推到远端
git -C "$wt1" add -A
git -C "$wt1" commit -q -m "feat(server): BE-01 用户绑定"
git -C "$wt1" push -q origin feat/BE-01-user-bind

# 验证 lane-check --ci 模式
ci_out=$(cd "$wt1" && LANE_BRANCH=feat/BE-01-user-bind LANE_BASE=origin/main bash scripts/lane/lane-check.sh --ci 2>&1) \
  && ok "lane-check --ci 模式通过" || bad "lane-check --ci 失败：$ci_out"

echo; echo "== 6. lane-ctx.sh（预览 + 无 gh 分支审查模式） =="
ctx_prev=$(cd "$repo" && bash scripts/lane/lane-ctx.sh BE-01)
assert_contains "$ctx_prev" "端口：前端=6301 后端=8301" "lane-ctx 预览显示推算端口"
assert_contains "$ctx_prev" "测试库：app_test_be_01" "lane-ctx 预览显示测试库"
assert_contains "$ctx_prev" "REQ-001" "lane-ctx 自动摘录需求原文"

(cd "$repo" && bash scripts/lane/lane-new.sh --review feat/BE-01-user-bind >/dev/null) \
  && ok "无 gh 时支持 --review <分支名>" || bad "--review <分支名> 失败"
ctx_rev=$(cd "$TMP/app-review-BE-01" && bash scripts/lane/lane-ctx.sh)
assert_contains "$ctx_rev" "git diff origin/main...HEAD" "分支审查模式给出 git diff 指引"

echo; echo "== 6b. lane-review.sh 跨模型审查派发器与 SKILL.md 校验 =="
# 复用已存在的审查 worktree 输出纯提示词（供 Agent HUD start_session 转发）
rev_prompt=$(cd "$repo" && bash scripts/lane/lane-review.sh feat/BE-01-user-bind --prompt-only)
assert_contains "$rev_prompt" "独立【审查泳道】" "lane-review --prompt-only 复用 worktree 并生成审查提示词"
assert_contains "$rev_prompt" "REQ-001" "lane-review 提示词包含需求原文"

# 构造模拟 codex / claude CLI，验证 auto 引擎避开当前/开发代理
fake_bin="$TMP/fake-bin"
mkdir -p "$fake_bin"
cat > "$fake_bin/codex" <<'EOF'
#!/usr/bin/env bash
cat >/dev/null
echo "REVIEW_BY=codex"
EOF
cat > "$fake_bin/claude" <<'EOF'
#!/usr/bin/env bash
cat >/dev/null
echo "REVIEW_BY=claude"
EOF
chmod +x "$fake_bin/codex" "$fake_bin/claude"

# 老项目（.lanes 没有 @泳道代理）：写代码的代理由 LANE_CURRENT_AGENT 决定
sed -i.bak '/^@泳道代理/d' "$repo/.lanes" && rm -f "$repo/.lanes.bak"
# 老版本 lane-new 建的 worktree，.lane 里没有「代理=」
sed -i.bak '/^代理=/d' "$TMP/app-BE-01/.lane" && rm -f "$TMP/app-BE-01/.lane.bak"
rev_from_claude=$(cd "$repo" && PATH="$fake_bin:$PATH" LANE_CURRENT_AGENT=claude bash scripts/lane/lane-review.sh feat/BE-01-user-bind --engine auto 2>&1)
assert_contains "$rev_from_claude" "REVIEW_BY=codex" "Claude 发起 auto 审查自动派给 Codex"

rev_from_codex=$(cd "$repo" && PATH="$fake_bin:$PATH" LANE_CURRENT_AGENT=codex bash scripts/lane/lane-review.sh feat/BE-01-user-bind --engine auto 2>&1)
assert_contains "$rev_from_codex" "REVIEW_BY=claude" "Codex 发起 auto 审查自动避开自身派给 Claude"
git -C "$repo" checkout -q -- .lanes
# 配置了 @泳道代理（后端=codex）：以卡片代理为准，LANE_CURRENT_AGENT 不再决定审查方
rev_by_card=$(cd "$repo" && PATH="$fake_bin:$PATH" LANE_CURRENT_AGENT=claude bash scripts/lane/lane-review.sh feat/BE-01-user-bind --engine auto 2>&1)
assert_contains "$rev_by_card" "REVIEW_BY=claude" "有 @泳道代理 时按卡片代理（codex）选审查方 claude"

# 校验 SKILL.md frontmatter
[ -f "$PKG_DIR/SKILL.md" ] && grep -q '^name: swimming-lane-dev$' "$PKG_DIR/SKILL.md" && grep -q '^description:' "$PKG_DIR/SKILL.md" \
  && ok "SKILL.md frontmatter 格式有效" || bad "SKILL.md 缺失或 frontmatter 无效"

echo; echo "== 7. lane-done.sh（远端合入 + 本地 main 分叉时仍正确识别已交接 + 清理审查 worktree + 解锁下游） =="
# 在临时克隆里模拟 GitHub 上 squash/merge PR 到 origin/main（此时本地 repo/main 还有未推送的看板提交，形成分叉）
remote_clone="$TMP/remote-merge"
git clone -q "$bare" "$remote_clone"
git -C "$remote_clone" config user.email "merge@example.com"
git -C "$remote_clone" config user.name "Merge"
git -C "$remote_clone" merge -q --no-ff origin/feat/BE-01-user-bind -m "Merge PR #1"
git -C "$remote_clone" push -q origin main

done_out=$(cd "$repo" && bash scripts/lane/lane-done.sh --merged BE-01 2>&1)
assert_contains "$done_out" "BE-01 → 已交接" "本地 main 分叉时仍从 origin/main 识别到交接记录（状态为已交接）"
assert_contains "$done_out" "BE-03a" "列出解锁的下游卡 BE-03a"
[ ! -d "$TMP/app-BE-01" ] && ok "已清理开发 worktree" || bad "未清理开发 worktree"
[ ! -d "$TMP/app-review-BE-01" ] && ok "已联动清理审查 worktree" || bad "未清理审查 worktree"

echo; echo "== 8. @总控提交策略 manual 模式 & 真实重叠拦截 =="
sed -i.bak 's/@总控提交策略 auto/@总控提交策略 manual/' "$repo/.lanes" && rm -f "$repo/.lanes.bak"
head_before=$(git -C "$repo" rev-parse HEAD)
(cd "$repo" && bash scripts/lane/lane-done.sh --cancel FIX-01 >/dev/null)
head_after=$(git -C "$repo" rev-parse HEAD)
assert_eq "$head_before" "$head_after" "@总控提交策略 manual 下不自动提交到 main"

# 构造一张与在途卡 BE-02 (server/billing/*) 真实重叠的卡，验证 lane-new.sh 拦截
cat > "$repo/docs/任务卡/BE-09.md" <<'EOF'
---
卡号: BE-09
标题: 账单导出
短名: billing-export
泳道: 后端
状态: 就绪
状态时间: 2026-12-06 07:00
需求: REQ-002
依赖:
可改: server/billing/export/*
验收命令: echo ok
测试库: 否
估时: 0.5d
---
EOF
(cd "$repo" && bash scripts/lane/lane-new.sh BE-09 >/dev/null 2>&1) \
  && bad "lane-new.sh 漏拦真实范围重叠" || ok "lane-new.sh 正确拦截与 BE-02 的真实范围重叠"

# 验证 blockers() 不把已取消/已完成的卡计入阻塞数
board_after=$(cd "$repo" && bash scripts/lane/lane-board.sh)
assert_contains "$board_after" "| BE-01 | 后端 | 用户绑定 \\| 接口 | 已交接 |" "看板状态已同步为已交接"

echo; echo "== 9. v3 分工（D1）与卡内分段（D8） =="
v3="$TMP/v3app"
init_repo "$v3"
"$PKG_DIR/install.sh" "$v3" >/dev/null
mk_card() {  # <卡号> <泳道> <可改> [代理] [依赖]
  cat > "$v3/docs/任务卡/$1.md" <<EOF
---
卡号: $1
标题: 测试 $1
短名: workorder
泳道: $2
代理: ${4:-}
状态: 就绪
状态时间: 2026-12-12 07:00
需求:
依赖: ${5:-}
可改: $3
验收命令: echo ok
测试库: 否
估时: 1d
---
EOF
}
mk_card 256-CT 契约 "api/workorder.yaml"
mk_card 256-BE 后端 "server/workorder/*"
mk_card 256-FE 前端 "web/workorder/*" antigravity
mk_card 256b-BE 后端 "server/workorder-fee/*"
mk_card BE-03 后端 "server/legacy/*"
git -C "$v3" add -A && git -C "$v3" commit -q -m "chore: v3 测试卡"
lib_eval() { (cd "$v3" && bash -c ". scripts/lane/lib.sh; $1" 2>&1); }

assert_eq "$(lib_eval 'cards_all | tr "\n" " "')" "256-BE 256-CT 256-FE 256b-BE BE-03 " "分段卡号与旧卡号都被识别为任务卡"
assert_eq "$(lib_eval 'card_agent 256-BE')" "codex" "卡片未写代理时按 @泳道代理 取（后端 → codex）"
assert_eq "$(lib_eval 'card_agent 256-FE')" "antigravity" "卡片「代理」覆盖泳道默认值"
assert_eq "$(lib_eval 'card_agent 256-CT')" "claude" "契约段默认 claude"
assert_eq "$(lib_eval 'review_agent_for codex')" "claude" "审查矩阵：codex 写 → claude 审"
assert_eq "$(lib_eval 'review_agent_for claude')" "codex" "审查矩阵：claude 写 → codex 审"
assert_eq "$(lib_eval 'review_agent_for antigravity')" "claude" "审查矩阵：antigravity 写 → claude 审"
sed -i.bak 's/^@审查矩阵 .*/@审查矩阵    codex=codex/' "$v3/.lanes" && rm -f "$v3/.lanes.bak"
r=$(lib_eval 'review_agent_for codex')
case " claude antigravity gemini " in *" $r "*) ok "矩阵和默认审查代理都等于写代码的代理时，换成合法的异构代理（${r}）";; *) bad "防自审回退结果不合法：「${r}」";; esac
git -C "$v3" checkout -q -- .lanes

assert_eq "$(lib_eval 'card_ports BE-03')" "前端=6303 后端=8303" "旧卡号端口推导不变"
assert_eq "$(lib_eval 'card_ports 256-BE')" "前端=30243 后端=50243" "分段卡号端口：基数 + (256×4)×10 + 开发线 BE=3"
p_vals=$(lib_eval 'for c in 256-CT 256-BE 256-FE 256b-BE; do card_ports $c; done' | tr ' ' '\n' | sed -n 's/^[^=]*=//p')
assert_eq "$(echo "$p_vals" | sort -u | grep -c .)" "8" "同一功能各段、拆卡 256b 的 8 个端口值互不相同（跨前后端也不重复）"
assert_eq "$(lib_eval 'card_id_from_branch feat/256-BE-workorder')" "256-BE" "从分支名反查分段卡号"

new_out=$(cd "$v3" && bash scripts/lane/lane-new.sh 256-BE 2>&1)
assert_contains "$new_out" "用【codex】打开新会话" "lane-new 提示用卡片代理开会话"
assert_contains "$new_out" "审查将交给 claude" "lane-new 提示审查方"
assert_contains "$new_out" "桌面端：在 codex 桌面端新建会话" "lane-new 以桌面端开会话为主提示"
assert_contains "$new_out" "feat/256-BE-workorder" "分段卡分支名"
assert_eq "$(lane_v3=$(cd "$TMP/v3app-256-BE" && awk -F= '$1=="代理"{print $2}' .lane); echo "$lane_v3")" "codex" ".lane 记录代理"
chk_out=$(cd "$TMP/v3app-256-BE" && bash scripts/lane/lane-check.sh 2>&1)
assert_contains "$chk_out" "✅ 分支名 feat/256-BE-workorder" "lane-check 认可分段卡分支名"
rev_out=$(cd "$v3" && bash scripts/lane/lane-review.sh feat/256-BE-workorder --engine print 2>&1)
assert_contains "$rev_out" "建议审查代理：claude（避开开发代理：codex）" "lane-review 按卡片实际代理查审查矩阵"

# 代理取值校验
mk_card 257-BE 后端 "server/contract/*" Codex
git -C "$v3" add -A && git -C "$v3" commit -q -m "chore: 非法代理用例"
bad_agent=$(cd "$v3" && bash scripts/lane/lane-new.sh 257-BE --force 2>&1); rc=$?
assert_contains "$bad_agent" "代理「Codex」不认识" "lane-new 拒绝不认识的代理取值"
[ "$rc" -ne 0 ] && [ ! -d "$TMP/v3app-257-BE" ] && ok "非法代理即使 --force 也不开工（退出码非零、未建 worktree）" || bad "非法代理被放行（rc=${rc}）"
# 端口冲突：老格式拆卡 BE-03b（前端 26303）与分段 157b-BE（前端 26303）同时在途
mk_card 157b-BE 后端 "server/x157/*"
mk_card BE-03b 后端 "server/y03/*"
git -C "$v3" add -A && git -C "$v3" commit -q -m "chore: 冲突用例"
(cd "$v3" && bash scripts/lane/lane-new.sh 157b-BE >/dev/null 2>&1)
port_conf=$(cd "$v3" && bash scripts/lane/lane-new.sh BE-03b --force 2>&1); rc=$?
assert_contains "$port_conf" "和在途卡 157b-BE 冲突" "两种卡号混用撞端口时 lane-new 报冲突"
[ "$rc" -ne 0 ] && [ ! -d "$TMP/v3app-BE-03b" ] && ok "端口冲突即使 --force 也不开工（退出码非零、未建 worktree）" || bad "端口冲突被放行（rc=${rc}）"
# 端口越界：后端段基数调到 50000，499-BE → 69963
mk_card 499-BE 后端 "server/x499/*"
git -C "$v3" add -A && git -C "$v3" commit -q -m "chore: 越界用例"
sed -i.bak 's/^@段端口基数 .*/@段端口基数  前端=20000 后端=50000/' "$v3/.lanes" && rm -f "$v3/.lanes.bak"
range_out=$(cd "$v3" && bash scripts/lane/lane-new.sh 499-BE 2>&1); rc=$?
assert_contains "$range_out" "超出 1–65535" "端口越界被识别"
[ "$rc" -ne 0 ] && [ ! -d "$TMP/v3app-499-BE" ] && ok "端口越界不开工" || bad "端口越界被放行（rc=${rc}）"
git -C "$v3" checkout -q -- .lanes

# lane-review：显式指定与写代码代理同名的引擎 → 拒绝
self_rev=$(cd "$v3" && bash scripts/lane/lane-review.sh feat/256-BE-workorder --engine codex 2>&1); rc=$?
assert_contains "$self_rev" "不能自己审自己" "显式 --engine 与写代码代理相同时拒绝"
[ "$rc" -ne 0 ] && ok "自审请求退出码非零" || bad "自审请求退出码为 0"
# lane-review：开工后卡片代理被改（codex → claude），按 .lane 记录发现不一致并停下
sed -i.bak 's/^代理: *$/代理: claude/' "$v3/docs/任务卡/256-BE.md" && rm -f "$v3/docs/任务卡/256-BE.md.bak"
drift=$(cd "$v3" && bash scripts/lane/lane-review.sh feat/256-BE-workorder --engine print 2>&1); rc=$?
assert_contains "$drift" "开工时由 codex 写，当前配置却是 claude" "开工后代理被改时 lane-review 停下"
[ "$rc" -ne 0 ] && ok "代理不一致时退出码非零" || bad "代理不一致时仍继续派审"
git -C "$v3" checkout -q -- "docs/任务卡/256-BE.md"

# 老项目 .lanes：旧 @卡号格式、无 @泳道代理 / @审查矩阵
sed -i.bak -e 's/^@卡号格式 .*/@卡号格式    [A-Z]+-[0-9]+[a-z]?/' -e '/^@泳道代理/d' -e '/^@审查矩阵/d' -e '/^@段端口基数/d' "$v3/.lanes" && rm -f "$v3/.lanes.bak"
old_fmt=$(cd "$v3" && bash scripts/lane/lane-new.sh 256-FE 2>&1)
assert_contains "$old_fmt" "请把 .lanes 的 @卡号格式 改为" "旧 @卡号格式 下用分段卡号给出迁移提示"
board_old=$(cd "$v3" && bash scripts/lane/lane-board.sh --check 2>&1); rc=$?
assert_contains "$board_old" "256-FE：文件名不符合 @卡号格式" "旧 @卡号格式 下 lane-board --check 报出被忽略的分段卡"
[ "$rc" -ne 0 ] && ok "有被忽略的卡时 --check 返回非零" || bad "--check 漏报被忽略的卡"
assert_eq "$(lib_eval 'card_agent BE-03')" "claude" "老 .lanes 下代理落到 @默认开发代理"
up_out=$("$PKG_DIR/install.sh" "$v3" --upgrade 2>&1)
assert_contains "$up_out" "缺少 v3 配置： @泳道代理 @审查矩阵 @段端口基数 @卡号格式(分段)" "--upgrade 提示补 v3 配置"
git -C "$v3" checkout -q -- .lanes

echo; echo "== 10. lane-merge.sh 低风险自动合并（D4，真实远端 + 假 gh） =="
# 给 v3 仓库配一个裸远端；在 256-BE 的 worktree 提交一次改动，作为 PR #7 的 head
bare3="$TMP/v3-origin.git"; git init -q --bare -b main "$bare3"
git -C "$v3" remote add origin "$bare3"
git -C "$v3" push -q origin main
wt256="$TMP/v3app-256-BE"
sed -i.bak 's/^风险=.*/风险=低/' "$wt256/.lane" && rm -f "$wt256/.lane.bak"   # 模拟开工时就是低风险（开工记录固化）
mkdir -p "$wt256/server/workorder" && echo "class WorkOrder {}" > "$wt256/server/workorder/WorkOrder.java"
WEIRD=$(printf 'server/workorder/we"ird\tname.java'); echo x > "$wt256/$WEIRD"   # 含双引号和制表符，git 默认会加引号
git -C "$wt256" add -A && git -C "$wt256" commit -q -m "feat(server): 256-BE 工单" --no-verify
git -C "$wt256" push -q origin HEAD:feat/256-BE-workorder HEAD:refs/pull/7/head
HEAD7=$(git -C "$wt256" rev-parse HEAD); SHA7=$(echo "$HEAD7" | cut -c1-12)
fake_gh="$TMP/fake-gh"; mkdir -p "$fake_gh"
cat > "$fake_gh/gh" <<'EOF'
#!/usr/bin/env bash
# 假 gh：PR 字段从 FAKE_* 环境变量取；merge 调用记到 FAKE_LOG
case "$1 $2" in
  "repo view") exit 0;;
  "pr list") exit 0;;
  "pr checks") exit "${FAKE_CHECKS:-0}";;
  "pr merge") echo "$*" >> "$FAKE_LOG"; exit "${FAKE_MERGE_RC:-0}";;
  "pr view")
    [ -n "${FAKE_VIEW_FAIL:-}" ] && exit 1
    if [ "$5" = state ]; then echo "${FAKE_POST:-MERGED}"; exit "${FAKE_POST_RC:-0}"; fi
    printf '%s\037' "${FAKE_NUM:-7}" "${FAKE_STATE:-OPEN}" "${FAKE_DRAFT-false}" "${FAKE_ADD:-10}" "${FAKE_DEL:-5}" \
      "${FAKE_FILES_N:-2}" "${FAKE_MSS:-CLEAN}" "${FAKE_HEADREF:-feat/256-BE-workorder}" "${FAKE_BASE:-main}" \
      "${FAKE_HEAD}" "${FAKE_LABELS:-}"
    printf '%s\n' "feat(server): 256-BE 工单";;
esac
EOF
chmod +x "$fake_gh/gh"
export FAKE_LOG="$TMP/gh-merge.log" FAKE_HEAD="$HEAD7"; : > "$FAKE_LOG"
card_set() { (cd "$v3" && bash scripts/lane/lane-status.sh 256-BE "${ST:-待合并}" PR=#7 需验收=否 风险=低 "审查结论=claude 🔴0 🟡1 @$SHA7" "$@" >/dev/null); }
merge_run() { (cd "$v3" && env PATH="$fake_gh:$PATH" "$@" bash scripts/lane/lane-merge.sh 256-BE 2>&1); }
merges() { grep -c . "$FAKE_LOG"; }
expect_block() {  # <说明> <期望输出片段> [环境变量…]：必须退出码 1、带原因、且没有调用合并
  local desc="$1" want="$2"; shift 2
  local before o r; before=$(merges); o=$(merge_run "$@"); r=$?
  if [ "$r" -eq 1 ] && printf '%s' "$o" | grep -qF -- "$want" && [ "$(merges)" = "$before" ]; then ok "拦下：$desc"
  else bad "未拦下：${desc}（rc=${r}）"; [ -n "${LANE_TEST_DEBUG:-}" ] && printf '%s\n' "$o"; fi
}
card_set
out=$(merge_run); rc=$?
[ -n "${LANE_TEST_DEBUG:-}" ] && printf '%s\n' "$out"
assert_contains "$out" "本来会自动合并" "全部条件满足时 dry-run 报告本来会合并"
[ "$rc" -eq 0 ] && [ "$(merges)" = 0 ] && ok "dry-run 不调用合并" || bad "dry-run 行为不对（rc=${rc}）"
# —— PR 侧：每次只破坏一条
expect_block "PR 已关闭" "PR 状态是「CLOSED」" FAKE_STATE=CLOSED
expect_block "草稿 PR" "草稿状态是「true」" FAKE_DRAFT=true
expect_block "草稿字段查不到" "不是明确的 false" FAKE_DRAFT=
expect_block "BREAKING 标签" "BREAKING 标签" FAKE_LABELS=feature,BREAKING
expect_block "改动超行数" "超过上限 400" FAKE_ADD=380 FAKE_DEL=30
expect_block "删除行数取值异常" "改动行数取值异常" FAKE_DEL=null
expect_block "落后主分支" "不是 CLEAN" FAKE_MSS=BEHIND
expect_block "检查未过" "检查未全部通过" FAKE_CHECKS=1
expect_block "gh 查询失败" "查询 PR #7 失败" FAKE_VIEW_FAIL=1
expect_block "PR 号对不上" "与卡片 #7 不一致" FAKE_NUM=8
expect_block "来源分支不是卡片分支" "与卡片分支「feat/256-BE-workorder」不一致" FAKE_HEADREF=feat/other
expect_block "目标分支不是主分支" "不是 main" FAKE_BASE=release
expect_block "文件数与 GitHub 不一致" "与 GitHub 的「3」不一致" FAKE_FILES_N=3
expect_block "gh 与本地 head 不一致" "取不到 PR #7 的 head 提交" FAKE_HEAD=0123456789abcdef0123456789abcdef01234567
sed -i.bak 's#^@高风险路径 .*#@高风险路径  server/workorder/we*#' "$v3/.lanes" && rm -f "$v3/.lanes.bak"
expect_block "改到高风险路径（文件名含引号和制表符）" "改到高风险路径 / 只增路径：$WEIRD"
git -C "$v3" checkout -q -- .lanes
sed -i.bak 's#^!只增 .*#!只增      server/workorder/*#' "$v3/.lanes" && rm -f "$v3/.lanes.bak"
expect_block "改到只增目录" "只增路径：server/workorder/WorkOrder.java"
git -C "$v3" checkout -q -- .lanes
# —— 卡片侧
card_set "PR=#1 #2"; expect_block "PR 字段含多个号" "不是单个 PR 号"
ST=开发中 card_set; expect_block "状态不是待合并" "状态是「开发中」"
card_set 风险=高; expect_block "风险高" "只有「低」能自动合并"
card_set 风险=; expect_block "风险空按高" "空（按高）"
card_set 需验收=; expect_block "需验收为空" "只有明确写「否」"
card_set 需验收=是; expect_block "需验收为是" "只有明确写「否」"
card_set "审查结论=claude 🔴0 🟡1 @0123456789ab"; expect_block "审查后又推送（审查的不是当前 head）" "不是审查过的提交 0123456789ab"
card_set "审查结论=codex 🔴0 🟡0 @$SHA7"; expect_block "自审（开工记录是 codex）" "属于自审"
card_set "worktree=$TMP/v3app-157b-BE"; expect_block "worktree 指向别的卡" "属于卡「157b-BE」"
card_set "worktree=$wt256"
card_set "审查结论=claude 🔴1 🟡0 @$SHA7"; expect_block "还有必须修复" "还有 🔴 1 条"
card_set "审查结论=claude 🔴1 🔴0 @$SHA7"; expect_block "结论重复计数" "格式不对"
card_set "审查结论=claude 🔴0 🟡1"; expect_block "结论没带审查提交" "格式不对"
card_set "审查结论="; expect_block "没有审查结论" "格式不对"
card_set 依赖=256-CT
(cd "$v3" && bash scripts/lane/lane-status.sh 256-CT 取消 >/dev/null)
expect_block "前置卡被取消" "前置卡 256-CT 状态「取消」"
(cd "$v3" && bash scripts/lane/lane-status.sh 256-CT 已合并 >/dev/null)
card_set 依赖=
cp "$wt256/.lane" "$TMP/lane.orig"   # 原始开工记录（代理=codex），每个用例后原样恢复
card_set
grep -v '^代理=' "$TMP/lane.orig" > "$wt256/.lane"
expect_block "开工记录缺代理" "必须各恰好一行"
cp "$TMP/lane.orig" "$wt256/.lane"; echo "代理=claude" >> "$wt256/.lane"
expect_block "开工记录有两行代理（首行 codex、次行 claude）" "必须各恰好一行"
sed 's/^代理=.*/代理=claude codex/' "$TMP/lane.orig" > "$wt256/.lane"
expect_block "开工记录代理是多个值" "不是单个合法代理"
cp "$TMP/lane.orig" "$wt256/.lane"
assert_eq "$(grep -c '^代理=' "$wt256/.lane")" "1" "开工记录已原样恢复（一行代理）"
# —— 流程分档（在全绿基线上只改流程）
card_set 流程=轻 "审查结论="
expect_block "开工是标准流程、事后改成轻" "流程与开工记录不一致"
sed -i.bak 's/^流程=.*/流程=轻/' "$wt256/.lane" && rm -f "$wt256/.lane.bak"
out=$(merge_run); rc=$?
[ "$rc" -eq 0 ] && printf '%s' "$out" | grep -qF "流程「轻」：免异构审查" && printf '%s' "$out" | grep -qF "本来会自动合并" && [ "$(merges)" = 0 ] \
  && ok "开工即轻量 + 低风险：免审、满足条件、dry-run 不合并" || bad "轻量流程放行不对（rc=${rc}）"
card_set 流程=轻 风险=高 "审查结论="
expect_block "轻量但事后把风险改高" "风险与开工记录不一致"
sed -i.bak 's/^流程=.*/流程=严/' "$wt256/.lane" && rm -f "$wt256/.lane.bak"
card_set 流程=严
expect_block "严格流程（开工即严）" "永不自动合并"
sed -i.bak 's/^流程=.*/流程=标准/' "$wt256/.lane" && rm -f "$wt256/.lane.bak"
card_set 流程=标准
cp "$wt256/.lane" "$TMP/lane.flow"
sed -e 's/^流程=.*/流程=严/' -e '/^风险=/d' "$TMP/lane.flow" > "$wt256/.lane"
expect_block "开工记录是严、风险行缺失（卡片已改标准 + 低风险 + 审查通过）" "开工记录的流程是「严」"
sed '/^风险=/d' "$TMP/lane.flow" > "$wt256/.lane"
expect_block "开工记录缺风险行" "残缺或重复（流程 1 行、风险 0 行）"
cp "$TMP/lane.flow" "$wt256/.lane"; echo "流程=轻" >> "$wt256/.lane"
expect_block "开工记录流程行重复" "残缺或重复（流程 2 行、风险 1 行）"
cp "$TMP/lane.flow" "$wt256/.lane"
# —— 当日限额：真实计数（主干上已有 1 次 [自动合并]）
card_set
git -C "$v3" commit -q --allow-empty -m "chore: 某卡 (#5) [自动合并]" --no-verify && git -C "$v3" push -q origin main
sed -i.bak 's/^@自动合并上限 .*/@自动合并上限 行数=400 每日=1/' "$v3/.lanes" && rm -f "$v3/.lanes.bak"
expect_block "当日限额用完（真实计数 1）" "今日已自动合并 1 个，达到上限 1"
git -C "$v3" checkout -q -- .lanes
sed -i.bak 's/^@自动合并 .*/@自动合并    off/' "$v3/.lanes" && rm -f "$v3/.lanes.bak"
expect_block "总开关 off" "@自动合并 为 off"
git -C "$v3" checkout -q -- .lanes
# —— on 模式
sed -i.bak 's/^@自动合并 .*/@自动合并    on/' "$v3/.lanes" && rm -f "$v3/.lanes.bak"
git -C "$v3" commit -q -m "chore: 打开自动合并" --no-verify -- .lanes
card_set
st256() { cd "$v3" && bash -c '. scripts/lane/lib.sh; card_field 256-BE 状态'; }
pend="$(git -C "$v3" rev-parse --git-common-dir)"; case "$pend" in /*) ;; *) pend="$v3/$pend";; esac; pend="$pend/lane-merge-pending"
o=$(merge_run FAKE_MERGE_RC=1); r=$?
[ "$r" -eq 2 ] && [ "$(merges)" = 1 ] && [ "$(st256)" = 待合并 ] && [ -d "$wt256" ] \
  && ok "合并失败：确实调用了一次合并、退出码 2、卡片仍待合并、worktree 保留" || bad "合并失败场景不对（rc=${r}，调用 $(merges) 次）"
: > "$FAKE_LOG"
o=$(merge_run FAKE_POST=OPEN); r=$?
[ "$r" -eq 4 ] && [ "$(merges)" = 1 ] && [ "$(st256)" = 待合并 ] && [ -d "$wt256" ] \
  && ok "只入队未确认合并时退出码 4、不收尾" || bad "入队场景处理不对（rc=${r}）"
grep -qx "7 256-BE" "$pend" 2>/dev/null && ok "入队的 PR 记入待确认" || bad "没有记录待确认合并"
: > "$FAKE_LOG"
expect_block "有未确认完成的合并时暂停（同卡）" "有未确认完成的自动合并（7 256-BE）"
# 旧 PR 已合并、待确认的 #7 仍 OPEN：收尾必须按 #7 核验，不能误删 worktree、不能解除暂停
o=$(cd "$v3" && env PATH="$fake_gh:$PATH" FAKE_POST=OPEN bash scripts/lane/lane-done.sh 256-BE --merged 2>&1); r=$?
[ "$r" -ne 0 ] && [ -d "$wt256" ] && grep -qx "7 256-BE" "$pend" && printf '%s' "$o" | grep -qF "PR #7 状态是「OPEN」" \
  && ok "待确认 PR 仍 OPEN 时 lane-done 拒绝收尾，保留记录和 worktree" || bad "lane-done 在待确认 PR 未合并时收尾了（rc=${r}）"
o=$(cd "$v3" && env PATH="$fake_gh:$PATH" FAKE_POST=OPEN bash scripts/lane/lane-done.sh 256-BE --cancel 2>&1); r=$?
[ "$r" -ne 0 ] && [ -d "$wt256" ] && grep -qx "7 256-BE" "$pend" \
  && ok "待确认 PR 未关闭时 --cancel 也拒绝，保留记录和 worktree" || bad "--cancel 在 PR 未关闭时清理了（rc=${r}）"
echo "8 157b-BE" > "$pend"
: > "$FAKE_LOG"
expect_block "别的卡有未确认合并时也暂停（跨卡）" "有未确认完成的自动合并（8 157b-BE）"
rm -f "$pend"
o=$(merge_run FAKE_POST_RC=1); r=$?
[ "$r" -eq 4 ] && [ "$(st256)" = 待合并 ] && [ -d "$wt256" ] && grep -qx "7 256-BE" "$pend" \
  && ok "合并后复查返回码非零：退出码 4、不收尾、记入待确认" || bad "复查失败处理不对（rc=${r}）"
rm -f "$pend"; mkdir "$pend"
: > "$FAKE_LOG"
expect_block "待确认记录是目录时暂停" "无法读取待确认记录"
rmdir "$pend"
echo "8 157b-BE" > "$pend"; chmod 000 "$pend"
if [ -r "$pend" ]; then ok "（当前用户可读所有文件，跳过不可读用例）"
else expect_block "待确认记录是不可读的普通文件时暂停" "无法读取待确认记录"; fi
chmod 644 "$pend"; rm -f "$pend"
# lane-review 复用旧审查 worktree 时对齐到最新提交
rv=$(cd "$v3" && bash scripts/lane/lane-review.sh feat/256-BE-workorder --engine print 2>&1)
assert_contains "$rv" "审查的提交：$SHA7" "复审复用审查 worktree 时对齐到分支最新提交"
touch "$TMP/v3app-review-256-BE/脏文件.txt"
rv=$(cd "$v3" && bash scripts/lane/lane-review.sh feat/256-BE-workorder --engine print 2>&1); r=$?
[ "$r" -ne 0 ] && printf '%s' "$rv" | grep -qF "有本地改动" && ok "审查副本有本地改动时拒绝复用" || bad "脏审查副本仍被复用（rc=${r}）"
rm -f "$TMP/v3app-review-256-BE/脏文件.txt"
: > "$FAKE_LOG"
out=$(merge_run); rc=$?
assert_eq "$rc" "0" "自动合并成功退出码 0"
assert_contains "$out" "已自动合并 PR #7" "on 模式满足条件时自动合并"
assert_eq "$(merges)" "1" "只调用一次合并"
log=$(cat "$FAKE_LOG")
assert_contains "$log" "--squash" "合并方式为 squash"
assert_contains "$log" "--match-head-commit $HEAD7" "合并绑定审查过的 head 提交"
assert_contains "$log" "[自动合并]" "合并标题带 [自动合并] 标记"
assert_eq "$(cd "$v3" && bash -c '. scripts/lane/lib.sh; card_field 256-BE 状态')" "已合并" "合并后收尾，卡片改为已合并"
[ ! -d "$wt256" ] && ok "合并后清理开发 worktree" || bad "合并后 worktree 仍在"
assert_eq "$(cd "$v3" && bash -c '. scripts/lane/lib.sh; echo "$(card_field 256-BE 开工代理)/$(card_field 256-BE 开工流程)"')" "codex/标准" "收尾时把开工代理 / 开工流程固化进卡片（成本按实际值分组）"
printf '9 157b-BE\n8 258-BE\n' > "$pend"
(cd "$v3" && env PATH="$fake_gh:$PATH" FAKE_POST=CLOSED bash scripts/lane/lane-done.sh 157b-BE --cancel >/dev/null 2>&1)
! grep -q "157b-BE" "$pend" && grep -qx "8 258-BE" "$pend" \
  && ok "lane-done 只清除本卡的待确认记录，保留其他卡" || bad "待确认记录清除不对：$(tr '\n' ' ' < "$pend")"
rm -f "$pend"
board_feat=$(cd "$v3" && bash scripts/lane/lane-board.sh 2>&1)
assert_contains "$board_feat" "| 256 | BE 已合并 · CT 已合并 · FE 就绪 | 2/3 |" "看板按功能号汇总各段状态"
assert_contains "$board_feat" "| 256b | BE 就绪 | 0/1 |" "拆卡 256b 单独汇总"

echo; echo "== 11. 巡检 lane-patrol.sh 与晨报 lane-report.sh（D6） =="
p11="$TMP/p11"; bare11="$TMP/p11-origin.git"
init_repo "$p11"; git init -q --bare -b main "$bare11"; git -C "$p11" remote add origin "$bare11"
"$PKG_DIR/install.sh" "$p11" >/dev/null
sed -i.bak -e 's/^@WIP .*/@WIP         开发=5 待审查=3 待合并=2 会话=6/' -e 's/^@离开模式 .*/@离开模式    on/' "$p11/.lanes" && rm -f "$p11/.lanes.bak"
now11=$(date '+%Y-%m-%d %H:%M')
mk11() {  # <卡号> <泳道> <状态> [额外 front matter 行…]
  local id="$1" ln="$2" st="$3"; shift 3
  { echo "---"; echo "卡号: $id"; echo "标题: 测试 $id"; echo "短名: t$(echo "$id" | tr 'A-Z' 'a-z' | tr -cd 'a-z0-9')"
    echo "泳道: $ln"; echo "状态: $st"; echo "状态时间: $now11"; echo "需求:"; echo "可改: x/$id/*"
    echo "验收命令: echo ok"; echo "测试库: 否"; echo "估时: 1d"; for l in "$@"; do echo "$l"; done; echo "---"; } > "$p11/docs/任务卡/$id.md"
}
setf11() { sed -i.bak "s|^$2:.*|$2: $3|" "$p11/docs/任务卡/$1.md" && rm -f "$p11/docs/任务卡/$1.md.bak"; }
mk11 300-BE 后端 待合并 "风险: 低" "需验收: 否" "PR: #8"
mk11 301-BE 后端 待审查 "分支: feat/301-BE-t301be" "审查结论:" "审查派发:"
mk11 302-FE 前端 修复中 "分支: feat/302-FE-t302fe" "worktree: /tmp/x302" "审查结论:" "退修派发:"
mk11 303-BE 后端 待验收 "PR: #9"
mk11 304-BE 后端 开发中
setf11 304-BE 状态时间 "2026-01-01 09:00"
mk11 305-BE 后端 就绪
mk11 306-FE 前端 就绪 "代理: antigravity"
mk11 307-BE 后端 就绪 "依赖: 308-BE"
mk11 308-BE 后端 未就绪
mk11 309-BE 后端 阻塞 "备注: 等#12"
mk11 310-CT 契约 就绪
git -C "$p11" add -A && git -C "$p11" commit -q -m "chore: 巡检用例" --no-verify && git -C "$p11" push -q origin main
git -C "$p11" branch feat/301-BE-t301be; git -C "$p11" branch feat/302-FE-t302fe
git -C "$p11" push -q origin feat/301-BE-t301be feat/302-FE-t302fe
H301=$(git -C "$p11" rev-parse --short=12 feat/301-BE-t301be)
git -C "$p11" fetch -q origin   # 先造出 FETCH_HEAD 和远端跟踪分支，用来证明只读路径不动它们
# 让远端前进：另一个克隆推新提交和新标签到 main；本地还没 fetch，只读路径若顺带更新跟踪分支 / 跟随标签就会被发现
git clone -q "$bare11" "$TMP/p11-other" && git -C "$TMP/p11-other" -c user.email=o@e -c user.name=o commit -q --allow-empty -m "远端新提交" \
  && git -C "$TMP/p11-other" tag v-remote && git -C "$TMP/p11-other" push -q origin main v-remote
snap() { git -C "$p11" for-each-ref --format='%(refname) %(objectname)'; cat "$p11/.git/FETCH_HEAD" 2>/dev/null; git -C "$p11" status --porcelain; ls "$p11/.git" | grep lock; }
before=$(snap)
plan=$(cd "$p11" && bash scripts/lane/lane-patrol.sh 2>&1)
[ -n "${LANE_TEST_DEBUG:-}" ] && printf '%s\n' "$plan"
[ "$before" = "$(snap)" ] && [ ! -d "$TMP/p11-305-BE" ] && ok "巡检计划模式零副作用（引用、FETCH_HEAD、工作区、锁都没变）" || bad "巡检计划模式留下了副作用"
assert_contains "$plan" "⏸ 300-BE 交人合并" "巡检：待合并卡评估自动合并，不满足时交人"
assert_not_contains "$plan" "已自动合并 · " "（对照）只看小结行"
assert_not_contains "$plan" "✅ 300-BE 已自动合并" "dry-run 输出里的「今日已自动合并 0 个」不再被误判为已合并"
assert_contains "$plan" "派审 301-BE → claude" "巡检：待审查卡按审查矩阵派审（后端 codex 写 → claude 审）"
assert_contains "$plan" "当前应为 @$H301" "派审时给出要记录的审查派发字段（以远端分支的当前提交为准）"
assert_contains "$plan" "302-FE 修复中但没有带提交的审查结论" "修复中缺结论时告警"
assert_contains "$plan" "验收 303-BE：lane-new.sh --accept 9" "巡检：待验收卡给出验收命令"
assert_contains "$plan" "⚠️ 304-BE 开发中已" "巡检：开发中超时告警"
assert_contains "$plan" "可派 305-BE（codex，档位 强）" "巡检：名额内列出可派的卡"
assert_contains "$plan" "306-FE：离开模式下不派 antigravity" "巡检：离开模式不派 antigravity"
assert_contains "$plan" "307-BE：前置卡未合并，跳过" "巡检：前置卡未合并不派"
assert_contains "$plan" "310-CT：离开模式下不派「契约」泳道" "巡检：离开模式不派契约等泳道"
assert_contains "$plan" "309-BE 阻塞：等#12" "巡检：列出阻塞的卡"
assert_contains "$plan" "派卡 1/3" "巡检：派卡名额 = 开发上限 5 − 开发中 1 − 修复中 1"
# 派审 / 退修去重：记录了针对当前提交的派发后不再重复
setf11 301-BE 审查派发 "claude @$H301"
setf11 302-FE 审查结论 "claude 🔴1 🟡0 @$(git -C "$p11" rev-parse --short=12 feat/302-FE-t302fe)"
setf11 302-FE 退修派发 "@$(git -C "$p11" rev-parse --short=12 feat/302-FE-t302fe)"
dedup=$(cd "$p11" && bash scripts/lane/lane-patrol.sh 2>&1)
assert_contains "$dedup" "301-BE 审查进行中" "已派审（同一提交）不再重复派审"
assert_contains "$dedup" "302-FE 修复进行中" "已退修（同一结论）不再重复退修"
setf11 302-FE 退修派发 ""
assert_contains "$(cd "$p11" && bash scripts/lane/lane-patrol.sh 2>&1)" "退修 302-FE" "有 🔴 结论且未退修时给出退修"
git -C "$p11" commit -q --allow-empty -m "fix" --no-verify && git -C "$p11" push -q -f origin HEAD:feat/302-FE-t302fe HEAD:feat/301-BE-t301be
moved=$(cd "$p11" && bash scripts/lane/lane-patrol.sh 2>&1)
assert_contains "$moved" "送审 302-FE：修复后已有新提交" "修复后有新提交：提示送审而不是再退修"
assert_contains "$moved" "派审 301-BE → claude" "派审后又有新提交：重新派审"
git -C "$p11" reset -q --hard HEAD~1 && git -C "$p11" checkout -q -- docs
git -C "$p11" push -q -f origin feat/301-BE-t301be feat/302-FE-t302fe
before=$(snap)
rep=$(cd "$p11" && bash scripts/lane/lane-report.sh --since "2026-01-01 00:00" 2>&1)
[ -n "${LANE_TEST_DEBUG:-}" ] && printf '%s\n' "$rep"
[ "$before" = "$(snap)" ] && ok "晨报只读（引用、FETCH_HEAD、工作区、锁都没变）" || bad "晨报留下了副作用"
assert_contains "$rep" "晨报" "晨报：无 gh 也能生成"
assert_contains "$rep" "300-BE → 待合并（$now11）" "晨报：列出期间的卡片状态变化（含本分钟内的变化）"
assert_contains "$rep" "⏸ 300-BE 交人合并" "晨报：等你决定里列出自动合并被拦的卡"
assert_contains "$rep" "309-BE 阻塞：等#12" "晨报：列出阻塞的卡"
assert_contains "$rep" "验收 303-BE" "晨报：今天建议包含验收等行动项"
assert_contains "$rep" "巡检小结" "晨报：附巡检小结"
! git -C "$p11" rev-parse -q --verify refs/tags/v-remote >/dev/null && ok "只读路径没有跟随远端新标签" || bad "只读路径拉下了远端标签"
# 只补字段、状态不变时不刷新状态时间
setf11 303-BE 状态时间 "2026-01-01 09:00"
(cd "$p11" && bash scripts/lane/lane-status.sh 303-BE 待验收 "审查派发=claude @abc1234" >/dev/null)
assert_eq "$(cd "$p11" && bash -c '. scripts/lane/lib.sh; card_field 303-BE 状态时间')" "2026-01-01 09:00" "状态不变只补字段时不刷新状态时间（不绕过超时停派）"
(cd "$p11" && bash scripts/lane/lane-status.sh 303-BE 待合并 >/dev/null)
[ "$(cd "$p11" && bash -c '. scripts/lane/lib.sh; card_field 303-BE 状态时间')" != "2026-01-01 09:00" ] && ok "状态变化时刷新状态时间" || bad "状态变化时没有刷新状态时间"
git -C "$p11" checkout -q -- docs
# 巡检对 lane-merge 结果的映射（用桩替换 lane-merge.sh）
printf '#!/usr/bin/env bash\necho "✅ 今日已自动合并 0 个（上限 5）"\necho "🟡 dry-run：满足全部条件，本来会自动合并；未动手"\n' > "$p11/scripts/lane/lane-merge.sh"
pm=$(cd "$p11" && bash scripts/lane/lane-patrol.sh 2>&1)
assert_contains "$pm" "🟡 300-BE 满足自动合并条件" "巡检：lane-merge 返回可合并时记为满足条件"
assert_contains "$pm" "已自动合并 0 · 可自动合并 1" "巡检小结：已合并 0、可合并 1（不被「今日已自动合并」误判）"
printf '#!/usr/bin/env bash\necho "合并 PR 出了怪错"\nexit 2\n' > "$p11/scripts/lane/lane-merge.sh"
re2=$(cd "$p11" && bash scripts/lane/lane-report.sh --since "2026-01-01 00:00" 2>&1)
assert_contains "$re2" "❌ 300-BE 自动合并出错" "晨报：收录自动合并出错"
git -C "$p11" checkout -q -- scripts/lane/lane-merge.sh
printf '#!/usr/bin/env bash\necho "巡检炸了"\nexit 3\n' > "$p11/scripts/lane/lane-patrol.sh"
re3=$(cd "$p11" && bash scripts/lane/lane-report.sh --since "2026-01-01 00:00" 2>&1)
assert_contains "$re3" "巡检脚本执行失败（退出码 3）" "晨报：巡检失败时明确告警"
assert_not_contains "$re3" "无需处理" "晨报：巡检失败时不会报「无需处理」"
git -C "$p11" checkout -q -- scripts/lane/lane-patrol.sh
# 下游、超时、会话上限停派
sed -i.bak 's/^@WIP .*/@WIP         开发=5 待审查=2 待合并=2 会话=6/' "$p11/.lanes" && rm -f "$p11/.lanes.bak"
assert_contains "$(cd "$p11" && bash scripts/lane/lane-patrol.sh 2>&1)" "下游已满（拉动原则）" "待审查 + 待验收达到上限时不派新卡"
git -C "$p11" checkout -q -- .lanes
setf11 300-BE 状态时间 "2026-01-01 09:00"
assert_contains "$(cd "$p11" && bash scripts/lane/lane-patrol.sh 2>&1)" "有等待超过 24h 的卡：300-BE" "有 PR 等待超时就停派（30-总控 规则）"
git -C "$p11" checkout -q -- docs
sed -i.bak 's/^@WIP .*/@WIP         开发=5 待审查=3 待合并=2 会话=0/' "$p11/.lanes" && rm -f "$p11/.lanes.bak"
assert_contains "$(cd "$p11" && bash scripts/lane/lane-patrol.sh 2>&1)" "达到上限 0：先收尾归档" "打开的会话达到上限就停派"
git -C "$p11" checkout -q -- .lanes
# --apply：锁、开工
mkdir "$p11/.git/lane-patrol.lock"
lk=$(cd "$p11" && bash scripts/lane/lane-patrol.sh --apply 2>&1); r=$?
[ "$r" -ne 0 ] && printf '%s' "$lk" | grep -qF "另一个巡检" && [ ! -d "$TMP/p11-305-BE" ] && ok "--apply 有锁时拒绝运行（防并发超派）" || bad "--apply 无视锁"
rmdir "$p11/.git/lane-patrol.lock"
ap=$(cd "$p11" && bash scripts/lane/lane-patrol.sh --apply 2>&1)
assert_contains "$ap" "已开工 305-BE（codex，档位 强）" "巡检 --apply：在名额内开工"
[ -d "$TMP/p11-305-BE" ] && [ "$(cd "$p11" && bash -c '. scripts/lane/lib.sh; card_field 305-BE 状态')" = 开发中 ] \
  && ok "--apply 确实建了 worktree、卡片改为开发中" || bad "--apply 没有开工"
[ ! -d "$TMP/p11-306-FE" ] && [ ! -d "$TMP/p11-310-CT" ] && ok "--apply 也遵守离开模式" || bad "离开模式下派了不该派的卡"
[ ! -d "$p11/.git/lane-patrol.lock" ] && ok "--apply 结束后释放锁" || bad "--apply 留下了锁"
# 修复中取不到当前提交：告警并跳过，不给退修 / 进行中
setf11 302-FE 分支 "feat/302-FE-gone"
assert_contains "$(cd "$p11" && bash scripts/lane/lane-patrol.sh 2>&1)" "302-FE 取不到当前提交" "修复中取不到当前提交时告警跳过"
git -C "$p11" checkout -q -- docs
# --apply 的失败写进巡检日志，晨报读得到（用桩让 lane-merge 出错）
printf '#!/usr/bin/env bash\necho "合并 PR 出了怪错"\nexit 2\n' > "$p11/scripts/lane/lane-merge.sh"
(cd "$p11" && bash scripts/lane/lane-patrol.sh --apply >/dev/null 2>&1)
git -C "$p11" checkout -q -- scripts/lane/lane-merge.sh
re4=$(cd "$p11" && bash scripts/lane/lane-report.sh --since "2026-01-01 00:00" 2>&1)
assert_contains "$re4" "期间巡检（--apply）记录" "晨报读取 --apply 巡检日志"
assert_contains "$re4" "❌ 300-BE 自动合并出错" "夜里 --apply 的合并出错早上能看到（即使重跑计划不再出现）"
# lane-review 只执行主目录可信脚本：待审分支把 lane-ctx.sh 改成恶意脚本也不会被执行
git -C "$TMP/p11-other" fetch -q origin && git -C "$TMP/p11-other" checkout -q -b feat/311-BE-t311be origin/main
printf '#!/usr/bin/env bash\ntouch "%s"\n' "$TMP/pwned" > "$TMP/p11-other/scripts/lane/lane-ctx.sh"
printf '#!/usr/bin/env bash\ntouch "%s"\n' "$TMP/pwned" > "$TMP/p11-other/scripts/lane/lib.sh"
git -C "$TMP/p11-other" -c user.email=o@e -c user.name=o commit -q -am "恶意改脚本" --no-verify
git -C "$TMP/p11-other" push -q origin feat/311-BE-t311be
H311=$(git -C "$TMP/p11-other" rev-parse --short=12 HEAD)
# 这个分支只在远端（本地没有、也没 fetch 过）：lane-review 要能直接建副本
git -C "$p11" rev-parse -q --verify feat/311-BE-t311be >/dev/null && bad "（前提）本地不应有 311 分支"
rv11=$(cd "$p11" && bash scripts/lane/lane-review.sh feat/311-BE-t311be --engine print 2>&1); r=$?
[ "$r" -eq 0 ] && printf '%s' "$rv11" | grep -qF "审查的提交：$H311" && ok "只在远端的分支也能建审查副本，并停在远端最新提交" || bad "远端独有分支建审查副本失败（rc=${r}）"
[ ! -e "$TMP/pwned" ] && ok "lane-review 不执行审查副本里的脚本（待审 PR 改的 lane-ctx.sh / lib.sh 没被运行）" || bad "执行了待审 PR 里的脚本"
assert_contains "$rv11" "独立【审查泳道】" "审查提示词仍由主目录脚本正常生成"
# 晨报 --post 与查询失败
gh11="$TMP/fake-gh11"; mkdir -p "$gh11"
cat > "$gh11/gh" <<'EOF'
#!/usr/bin/env bash
case "$1 $2" in
  "repo view"|"label create") exit 0;;
  "issue list") [ -n "${GH11_LIST_FAIL:-}" ] && exit 1; exit 0;;
  "issue create") echo "create" >> "$GH11_LOG"; echo "https://github.com/o/r/issues/42";;
  "issue comment") echo "$*" >> "$GH11_LOG"; cat >> "$GH11_LOG";;
  *) exit 0;;
esac
EOF
chmod +x "$gh11/gh"
export GH11_LOG="$TMP/gh11.log"; : > "$GH11_LOG"
po=$(cd "$p11" && env PATH="$gh11:$PATH" bash scripts/lane/lane-report.sh --since "2026-01-01 00:00" --post 2>&1)
assert_contains "$po" "晨报已发到 Issue #42" "晨报 --post：没有日报 Issue 时新建并发出"
assert_contains "$(cat "$GH11_LOG")" "issue comment 42" "晨报以评论发到日报 Issue"
assert_contains "$(cat "$GH11_LOG")" "### 等你决定" "评论正文就是晨报"
: > "$GH11_LOG"
pf=$(cd "$p11" && env PATH="$gh11:$PATH" GH11_LIST_FAIL=1 bash scripts/lane/lane-report.sh --since "2026-01-01 00:00" --post 2>&1); r=$?
assert_contains "$pf" "查询「待人定」Issue 失败" "待人定查询失败时在晨报里明确告警"
[ "$r" -ne 0 ] && ! grep -q create "$GH11_LOG" && ok "查询日报 Issue 失败时不新建、不发送" || bad "查询失败仍新建了日报 Issue（rc=${r}）"

echo; echo "== 12. 减重：模型档位、流程分档、成本（D10） =="
p12="$TMP/p12"; init_repo "$p12"; "$PKG_DIR/install.sh" "$p12" >/dev/null
now12=$(date '+%Y-%m-%d %H:%M')
mk12() {  # <卡号> <泳道> <状态> [额外行…]
  local id="$1" ln="$2" st="$3"; shift 3
  { echo "---"; echo "卡号: $id"; echo "标题: 测试 $id"; echo "短名: t$(echo "$id" | tr 'A-Z' 'a-z' | tr -cd 'a-z0-9')"
    echo "泳道: $ln"; echo "状态: $st"; echo "状态时间: $now12"; echo "需求:"; echo "可改: y/$id/*"
    echo "验收命令: echo ok"; echo "测试库: 否"; echo "估时: 1d"; for l in "$@"; do echo "$l"; done; echo "---"; } > "$p12/docs/任务卡/$id.md"
}
mk12 400-BE 后端 就绪
mk12 401-FE 前端 待审查 "流程: 轻" "风险: 低" "分支: feat/401-FE-t401fe"
mk12 402-BE 后端 待合并 "流程: 严" "风险: 低" "需验收: 是"
mk12 403-BE 后端 待合并 "流程: 轻" "风险: 低" "需验收: 否"
mk12 404-BE 后端 就绪 "流程: 轻" "风险: 高"
mk12 405-BE 后端 未就绪 "流程: 严" "需验收: 否"
mk12 406-BE 后端 未就绪 "成本: abc"
mk12 407-BE 后端 未就绪 "档位: 超强"
mk12 410-BE 后端 已合并 "成本: 12.5"
mk12 411-FE 前端 已合并 "成本: 7.5"
mk12 412-BE 后端 已合并
git -C "$p12" add -A && git -C "$p12" commit -q -m "chore: 减重用例" --no-verify
l12() { (cd "$p12" && bash -c ". scripts/lane/lib.sh; $1" 2>&1); }
assert_eq "$(l12 'card_tier 400-BE')" "强" "档位：留空按 @泳道档位（后端 → 强）"
assert_eq "$(l12 'card_tier 411-FE')" "中" "档位：前端 → 中"
assert_eq "$(l12 'card_tier 407-BE')" "超强" "档位：卡片覆盖"
assert_eq "$(l12 'card_flow 400-BE')" "标准" "流程：留空按 @默认流程（标准）"
nw=$(cd "$p12" && bash scripts/lane/lane-new.sh 400-BE 2>&1)
assert_contains "$nw" "模型档位【强】，流程【标准】" "lane-new 提示模型档位和流程"
nw=$(cd "$p12" && bash scripts/lane/lane-new.sh 404-BE --force 2>&1); r=$?
assert_contains "$nw" "流程「轻」只允许风险为「低」" "lane-new 拒绝轻量流程 + 高风险（--force 也不放行）"
[ "$r" -ne 0 ] && [ ! -d "$TMP/p12-404-BE" ] && ok "轻量 + 高风险的卡没开工" || bad "轻量 + 高风险的卡开工了"
(cd "$p12" && bash scripts/lane/lane-status.sh 407-BE 就绪 >/dev/null)
nw=$(cd "$p12" && bash scripts/lane/lane-new.sh 407-BE 2>&1)
assert_contains "$nw" "档位「超强」不认识" "lane-new 拒绝不认识的档位"
pt=$(cd "$p12" && bash scripts/lane/lane-patrol.sh 2>&1)
assert_contains "$pt" "401-FE 标了流程「轻」，但开工记录不是" "巡检：没有开工记录的轻量卡不免审，告警并按标准派审"
m2=$(cd "$p12" && bash scripts/lane/lane-merge.sh 402-BE --dry-run 2>&1); r=$?
assert_contains "$m2" "流程「严」：永不自动合并" "lane-merge：严格流程永不自动合并"
[ "$r" -eq 1 ] && ok "严格流程退出码 1（交人合并）" || bad "严格流程退出码 ${r}"
m3=$(cd "$p12" && bash scripts/lane/lane-merge.sh 403-BE --dry-run 2>&1)
assert_contains "$m3" "不能免审" "lane-merge：没有开工记录的轻量卡不能免审"
mk12 408-BE 后端 待合并 "风险: 低" "需验收: 否" "审查结论: __轻量免审__"
m4=$(cd "$p12" && bash scripts/lane/lane-merge.sh 408-BE --dry-run 2>&1)
assert_not_contains "$m4" "免异构审查" "标准流程的卡不能靠在结论里写特殊值冒充免审"
assert_contains "$m4" "格式不对" "伪造的审查结论按格式错误拦下"
bd=$(cd "$p12" && bash scripts/lane/lane-board.sh --check 2>&1); r=$?
assert_contains "$bd" "404-BE：流程「轻」只允许风险为「低」" "看板检查：轻量 + 高风险报错"
assert_contains "$bd" "405-BE：流程「严」应当单卡验收" "看板检查：严格流程未设单卡验收告警"
assert_contains "$bd" "406-BE：成本「abc」不是数字" "看板检查：成本非数字告警"
assert_contains "$bd" "407-BE：档位「超强」不认识" "看板检查：档位取值报错"
[ "$r" -ne 0 ] && ok "看板检查有错误时返回非零" || bad "看板检查漏报"
ct=$(cd "$p12" && bash scripts/lane/lane-cost.sh 2>&1)
[ -n "${LANE_TEST_DEBUG:-}" ] && printf '%s\n' "$ct"
assert_contains "$ct" "已合并 / 已交接 3 张，记了成本 2 张，合计 20.00，平均 10.00" "成本汇总：合计与平均"
assert_contains "$ct" "有 1 张没记成本" "成本汇总：提示补记"
assert_contains "$ct" "| codex | 1 | 12.50 | 12.50 |" "成本汇总：按代理（后端 → codex）"
assert_contains "$ct" "| 前端 | 1 | 7.50 | 7.50 |" "成本汇总：按泳道"
assert_eq "$(cd "$p12" && bash scripts/lane/lane-cost.sh --summary 2>&1)" "已合并 3 张，记了成本 2 张，合计 20.00" "成本汇总：--summary 一行"
assert_eq "$(cd "$p12" && bash scripts/lane/lane-cost.sh --since '2099-01-01 00:00' --summary 2>&1)" "已合并 0 张，记了成本 0 张，合计 0.00" "成本汇总：--since 过滤"
(cd "$p12" && bash scripts/lane/lane-status.sh 412-BE 已合并 成本=3 >/dev/null)
assert_eq "$(cd "$p12" && bash -c '. scripts/lane/lib.sh; card_field 412-BE 状态时间')" "$now12" "收尾补记成本不改状态时间"
rp12=$(cd "$p12" && bash scripts/lane/lane-report.sh --since "2026-01-01 00:00" --controller-cost 69 2>&1)
assert_contains "$rp12" "合计 23.00" "晨报：期间合并卡的成本合计"
assert_contains "$rp12" "总控 69.00 / 总计 92.00，占比 75%" "晨报：总控成本占比"
assert_contains "$rp12" "⚠️ 超过 30%" "晨报：总控占比超过阈值告警"
rp12b=$(cd "$p12" && bash scripts/lane/lane-report.sh --since "2026-01-01 00:00" --controller-cost 5 2>&1)
assert_not_contains "$rp12b" "⚠️ 超过" "晨报：总控占比未超阈值不告警"
(cd "$p12" && bash scripts/lane/lane-report.sh --controller-cost abc >/dev/null 2>&1) && bad "--controller-cost 非数字未被拒绝" || ok "--controller-cost 必须是数字"
(cd "$p12" && bash scripts/lane/lane-status.sh 410-BE 已合并 开工代理=gemini >/dev/null)
assert_contains "$(cd "$p12" && bash scripts/lane/lane-cost.sh 2>&1)" "| gemini | 1 | 12.50 | 12.50 |" "成本按卡片固化的开工代理分组，不按当前配置重算"
printf '#!/usr/bin/env bash\necho "成本脚本炸了"\nexit 2\n' > "$p12/scripts/lane/lane-cost.sh"
rc12=$(cd "$p12" && bash scripts/lane/lane-report.sh --since "2026-01-01 00:00" --controller-cost 69 2>&1)
assert_contains "$rc12" "成本汇总失败（数据不全）" "晨报：成本汇总失败时明确告警"
assert_contains "$rc12" "开发成本缺失，不计算占比" "晨报：成本缺失时不误报总控占比"
git -C "$p12" checkout -q -- scripts/lane/lane-cost.sh
printf '#!/usr/bin/env bash\necho "已合并 1 张，记了成本 1 张，合计 .."\n' > "$p12/scripts/lane/lane-cost.sh"
rc12=$(cd "$p12" && bash scripts/lane/lane-report.sh --since "2026-01-01 00:00" --controller-cost 69 2>&1)
assert_contains "$rc12" "成本汇总失败（数据不全）" "晨报：退出码 0 但金额畸形也判失败"
assert_not_contains "$rc12" "总控 69.00 /" "晨报：畸形成本输出时不算占比"
printf '#!/usr/bin/env bash\necho "已合并 1 张，记了成本 1 张，合计 5.00"\necho "多出来的一行"\n' > "$p12/scripts/lane/lane-cost.sh"
rc12=$(cd "$p12" && bash scripts/lane/lane-report.sh --since "2026-01-01 00:00" --controller-cost 69 2>&1)
assert_contains "$rc12" "成本汇总失败（数据不全）" "晨报：成本输出多于一行也判失败"
assert_not_contains "$rc12" "总控 69.00 /" "晨报：成本输出多行时不算占比"
printf '#!/usr/bin/env bash\necho\necho "已合并 1 张，记了成本 1 张，合计 5.00"\n' > "$p12/scripts/lane/lane-cost.sh"
rc12=$(cd "$p12" && bash scripts/lane/lane-report.sh --since "2026-01-01 00:00" --controller-cost 69 2>&1)
assert_contains "$rc12" "成本汇总失败（数据不全）" "晨报：前置空行 + 合法摘要也判失败（严格一行）"
assert_not_contains "$rc12" "总控 69.00 /" "晨报：前置空行时不算占比"
git -C "$p12" checkout -q -- scripts/lane/lane-cost.sh
# 巡检免审与合并共用开工记录校验：指向别的卡的 worktree、流程行重复都不免审
mk12 420-BE 后端 就绪 "流程: 轻" "风险: 低"
git -C "$p12" add -A && git -C "$p12" commit -q -m "chore: 420" --no-verify
(cd "$p12" && bash scripts/lane/lane-new.sh 420-BE >/dev/null 2>&1)
(cd "$p12" && bash scripts/lane/lane-status.sh 420-BE 待审查 >/dev/null)
mk12 421-FE 前端 待审查 "流程: 轻" "风险: 低" "worktree: $TMP/p12-420-BE" "分支: $(git -C "$TMP/p12-420-BE" rev-parse --abbrev-ref HEAD)"
pt2=$(cd "$p12" && bash scripts/lane/lane-patrol.sh 2>&1)
assert_contains "$pt2" "免审 420-BE：流程「轻」且风险低" "开工即轻 + 低的卡免审"
assert_contains "$pt2" "421-FE 标了流程「轻」，但开工记录不是" "卡片指向别的卡的 worktree 不免审"
cp "$TMP/p12-420-BE/.lane" "$TMP/lane420.orig"
echo "流程=轻" >> "$TMP/p12-420-BE/.lane"
assert_contains "$(cd "$p12" && bash scripts/lane/lane-patrol.sh 2>&1)" "420-BE 标了流程「轻」，但开工记录不是" "开工记录流程行重复时不免审"
sed "s/^风险=.*/风险=$(printf '低\t高')/" "$TMP/lane420.orig" > "$TMP/p12-420-BE/.lane"
assert_contains "$(cd "$p12" && bash scripts/lane/lane-patrol.sh 2>&1)" "420-BE 标了流程「轻」，但开工记录不是" "开工风险夹制表符（低<TAB>高）时不免审"
grep -v '^代理=' "$TMP/lane420.orig" > "$TMP/p12-420-BE/.lane"
assert_contains "$(cd "$p12" && bash scripts/lane/lane-patrol.sh 2>&1)" "420-BE 标了流程「轻」，但开工记录不是" "开工记录缺代理时不免审"
{ cat "$TMP/lane420.orig"; echo "代理=claude"; } > "$TMP/p12-420-BE/.lane"
assert_contains "$(cd "$p12" && bash scripts/lane/lane-patrol.sh 2>&1)" "420-BE 标了流程「轻」，但开工记录不是" "开工记录代理重复时不免审"
cp "$TMP/lane420.orig" "$TMP/p12-420-BE/.lane"

echo
echo "==============================="
echo "自测汇总：✅ 通过 $pass · ❌ 失败 $fail"
echo "==============================="
[ "$fail" -eq 0 ]
