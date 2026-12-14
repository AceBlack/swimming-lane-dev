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
grep -qxF "node_modules/" "$r1/.gitignore" && grep -qxF "/.lane" "$r1/.gitignore" && ok ".gitignore 无尾随换行时未拼坏原行" || bad ".gitignore 追加损坏"

# 测试 --upgrade：保留自定义 .lanes，更新脚本
echo "# custom-keep" >> "$r1/.lanes"
echo "# old-script" > "$r1/scripts/lane/lane-guard.sh"
out=$("$PKG_DIR/install.sh" "$r1" --upgrade 2>&1)
assert_contains "$(cat "$r1/.lanes")" "# custom-keep" "--upgrade 保留 .lanes 自定义内容"
assert_not_contains "$(cat "$r1/scripts/lane/lane-guard.sh")" "# old-script" "--upgrade 刷新 scripts/lane/"

# --upgrade：项目改过 lane-check.yml 的 runs-on 时保留那一行，其余内容照模板更新
lc="$r1/.github/workflows/lane-check.yml"
own_ro="    runs-on: \${{ vars.CI_RUNNER == 'github' && 'ubuntu-latest' || fromJSON('[\"self-hosted\",\"wy-ci\"]') }}"
OWN="$own_ro" awk '/^[[:space:]]*runs-on:/ { print ENVIRON["OWN"]; next } { print }' "$PKG_DIR/template/.github/workflows/lane-check.yml" | sed 's/timeout-minutes: 5/timeout-minutes: 9/' > "$lc.new" && mv "$lc.new" "$lc"
before=$(cat "$lc")
out=$("$PKG_DIR/install.sh" "$r1" --upgrade --dry-run 2>&1)
assert_eq "$(cat "$lc")" "$before" "--upgrade --dry-run 遇到自定义 runs-on 也不写文件"
assert_contains "$out" "[预览] 更新：.github/workflows/lane-check.yml （保留项目自定义的 runs-on）" "--upgrade --dry-run 预览注明保留 runs-on"
out=$("$PKG_DIR/install.sh" "$r1" --upgrade 2>&1)
assert_eq "$(grep -m1 'runs-on:' "$lc")" "$own_ro" "--upgrade 保留项目自定义的 lane-check runs-on"
assert_contains "$(cat "$lc")" "timeout-minutes: 5" "--upgrade 仍按模板更新 lane-check.yml 的其余内容"
assert_contains "$out" "保留项目自定义的 runs-on" "--upgrade 提示保留了 runs-on"
expect=$(OWN="$own_ro" awk '/^[[:space:]]*runs-on:/ { print ENVIRON["OWN"]; next } { print }' "$PKG_DIR/template/.github/workflows/lane-check.yml")
assert_eq "$(cat "$lc")" "$expect" "--upgrade 后 lane-check.yml 只有 runs-on 一行与模板不同"
out=$("$PKG_DIR/install.sh" "$r1" --upgrade 2>&1)
assert_not_contains "$out" "lane-check.yml" "--upgrade 再跑一次：已保留 runs-on 的文件不再报更新"
printf '%s' "$expect" > "$lc"
out=$("$PKG_DIR/install.sh" "$r1" --upgrade 2>&1)
assert_contains "$out" "更新：.github/workflows/lane-check.yml" "--upgrade 按实际字节比较：只差末尾换行也会更新"
assert_eq "$(tail -c 1 "$lc" | od -An -c | tr -d ' ')" '\n' "--upgrade 写回的 lane-check.yml 以换行结尾"
printf 'name: x\n' > "$lc"
"$PKG_DIR/install.sh" "$r1" --upgrade >/dev/null 2>&1
assert_eq "$(cat "$lc")" "$(cat "$PKG_DIR/template/.github/workflows/lane-check.yml")" "--upgrade：项目文件没有 runs-on 时整份按模板更新"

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
assert_contains "$health_out" "🟢 除卡片 / 看板 / 总控交接外无未提交改动" "lane-health 正确识别中文路径 docs/看板.md（无 quotepath 误报）"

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
# 复用已存在的审查 worktree 输出纯提示词（供 Agent HUD send_message 转发）
rev_prompt=$(cd "$repo" && bash scripts/lane/lane-review.sh feat/BE-01-user-bind --prompt-only)
assert_contains "$rev_prompt" "独立【审查泳道】" "lane-review --prompt-only 复用 worktree 并生成审查提示词"
assert_contains "$rev_prompt" "REQ-001" "lane-review 提示词包含需求原文"
rev_print=$(cd "$repo" && bash scripts/lane/lane-review.sh feat/BE-01-user-bind --engine print 2>&1)
rev_head=$(printf '%s\n' "$rev_print" | sed '/^----/,$d'); rev_body=$(printf '%s\n' "$rev_print" | sed '1,/^----/d')
assert_contains "$rev_head" "建议审查代理：" "lane-review --engine print 分隔线前给出建议审查代理"
assert_contains "$rev_head" "审查的提交：" "lane-review --engine print 分隔线前给出审查的提交"
assert_contains "$rev_head" "只读 worktree：" "lane-review --engine print 分隔线前给出只读 worktree 路径"
assert_eq "$rev_body" "$rev_prompt" "lane-review --engine print 分隔线后与 --prompt-only 正文逐字一致"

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
cat > "$fake_bin/agy" <<'EOF2'
#!/usr/bin/env bash
echo "REVIEW_BY=antigravity"
EOF2
chmod +x "$fake_bin/codex" "$fake_bin/claude" "$fake_bin/agy"

# 老项目（.lanes 没有 @泳道代理）：写代码的代理由 LANE_CURRENT_AGENT 决定
sed -i.bak '/^@泳道代理/d' "$repo/.lanes" && rm -f "$repo/.lanes.bak"
# 老版本 lane-new 建的 worktree，.lane 里没有「代理=」
sed -i.bak '/^代理=/d' "$TMP/app-BE-01/.lane" && rm -f "$TMP/app-BE-01/.lane.bak"
rev_from_claude=$(cd "$repo" && PATH="$fake_bin:$PATH" LANE_CURRENT_AGENT=claude bash scripts/lane/lane-review.sh feat/BE-01-user-bind --engine auto 2>&1)
assert_contains "$rev_from_claude" "REVIEW_BY=codex" "Claude 发起 auto 审查自动派给 Codex"

rev_from_codex=$(cd "$repo" && PATH="$fake_bin:$PATH" LANE_CURRENT_AGENT=codex bash scripts/lane/lane-review.sh feat/BE-01-user-bind --engine auto 2>&1)
assert_contains "$rev_from_codex" "REVIEW_BY=antigravity" "Codex 发起 auto 审查自动避开自身，按审查矩阵派给 Antigravity"
git -C "$repo" checkout -q -- .lanes
# 配置了 @泳道代理（后端=codex）：以卡片代理为准，LANE_CURRENT_AGENT 不再决定审查方
rev_by_card=$(cd "$repo" && PATH="$fake_bin:$PATH" LANE_CURRENT_AGENT=claude bash scripts/lane/lane-review.sh feat/BE-01-user-bind --engine auto 2>&1)
assert_contains "$rev_by_card" "REVIEW_BY=antigravity" "有 @泳道代理 时按卡片代理（codex）选审查方 antigravity"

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
assert_eq "$(lib_eval 'review_agent_for codex')" "antigravity" "审查矩阵：codex 写 → antigravity 审"
assert_eq "$(lib_eval 'review_agent_for claude')" "codex" "审查矩阵：claude 写 → codex 审"
assert_eq "$(lib_eval 'review_agent_for antigravity')" "codex" "审查矩阵：antigravity 写 → codex 审"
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
assert_contains "$new_out" "由【codex】写" "lane-new 提示由卡片代理写"
assert_contains "$new_out" "审查将交给 antigravity" "lane-new 提示审查方"
assert_contains "$new_out" "后台跑：scripts/lane/lane-run.sh" "lane-new 对 codex 的卡提示后台跑 lane-run"
assert_contains "$new_out" "feat/256-BE-workorder" "分段卡分支名"
assert_eq "$(lane_v3=$(cd "$TMP/v3app-256-BE" && awk -F= '$1=="代理"{print $2}' .lane); echo "$lane_v3")" "codex" ".lane 记录代理"
chk_out=$(cd "$TMP/v3app-256-BE" && bash scripts/lane/lane-check.sh 2>&1)
assert_contains "$chk_out" "✅ 分支名 feat/256-BE-workorder" "lane-check 认可分段卡分支名"
rev_out=$(cd "$v3" && bash scripts/lane/lane-review.sh feat/256-BE-workorder --engine print 2>&1)
assert_contains "$rev_out" "建议审查代理：antigravity（避开开发代理：codex）" "lane-review 按卡片实际代理查审查矩阵"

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
    if [ "$5" = state,headRefName,baseRefName,headRefOid ]; then printf '%s\t%s\t%s\t%s\n' "${FAKE_POST:-MERGED}" "${FAKE_HEADREF:-feat/256-BE-workorder}" "${FAKE_BASE:-main}" "${FAKE_HEAD}"; exit 0; fi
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
assert_contains "$plan" "派审 301-BE → antigravity" "巡检：待审查卡按审查矩阵派审（后端 codex 写 → antigravity 审）"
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
assert_contains "$moved" "派审 301-BE → antigravity" "派审后又有新提交：重新派审"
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

echo; echo "== 13. 迁移 P0：升级豁免、卡片范围优先、需求表格行、端口告警、总控 worktree、开工须在主干、提交尾行 =="
# ---- ① 升级豁免 ----
u="$TMP/u1"; init_repo "$u"
grep -v '^@' "$PKG_DIR/template/.lanes" > "$u/.lanes"            # 模拟 v1：只有泳道行和 ! 规则
mkdir -p "$u/server" && echo x > "$u/server/a.java"
git -C "$u" add -A && git -C "$u" commit -q -m "v1 基线"
git -C "$u" worktree add -q -b chore/v3-cutover "$TMP/u1-v3" main
"$PKG_DIR/install.sh" "$TMP/u1-v3" >/dev/null 2>&1
grep '^@' "$PKG_DIR/template/.lanes" >> "$TMP/u1-v3/.lanes"
git -C "$TMP/u1-v3" add -A
ex=$(cd "$TMP/u1-v3" && LANE_BASE=main bash scripts/lane/lane-check.sh --staged 2>&1); r=$?
[ "$r" -eq 0 ] && printf '%s' "$ex" | grep -qF "视为 v1 → v3 升级接入" && ok "升级豁免：基线无 @、本次引入 @、全在白名单 → 跳过检查" || bad "升级豁免未生效（rc=${r}）"
mkdir -p "$TMP/u1-v3/.github/workflows" && echo "name: ci" > "$TMP/u1-v3/.github/workflows/ci.yml" && git -C "$TMP/u1-v3" add -A
ex=$(cd "$TMP/u1-v3" && LANE_BASE=main bash scripts/lane/lane-check.sh --staged 2>&1); r=$?
[ "$r" -ne 0 ] && printf '%s' "$ex" | grep -qF "不在升级白名单内，不豁免：.github/workflows/ci.yml" && ok "升级豁免：夹带 ci.yml 就不豁免" || bad "夹带白名单外文件仍被豁免（rc=${r}）"
git -C "$TMP/u1-v3" rm -q --cached .github/workflows/ci.yml && rm -f "$TMP/u1-v3/.github/workflows/ci.yml"
git -C "$TMP/u1-v3" show :.lanes > "$TMP/lanes.staged"; git -C "$TMP/u1-v3" show HEAD:.lanes > "$TMP/u1-v3/.lanes.base" 2>/dev/null
cp "$TMP/u1-v3/.lanes" "$TMP/lanes.work"; git -C "$TMP/u1-v3" show HEAD:.lanes > "$TMP/lanes.head"
cp "$TMP/lanes.head" "$TMP/u1-v3/.lanes"; git -C "$TMP/u1-v3" add .lanes; cp "$TMP/lanes.work" "$TMP/u1-v3/.lanes"; rm -f "$TMP/u1-v3/.lanes.base"
ex=$(cd "$TMP/u1-v3" && LANE_BASE=main bash scripts/lane/lane-check.sh --staged 2>&1)
assert_not_contains "$ex" "视为 v1 → v3 升级接入" "升级豁免按暂存区判断：只有工作区 .lanes 有 v3 配置时不豁免"
cp "$TMP/lanes.staged" "$TMP/u1-v3/.lanes"; git -C "$TMP/u1-v3" add .lanes
git -C "$TMP/u1-v3" commit -q -m "chore: 接入 v3" --no-verify
ex=$(cd "$TMP/u1-v3" && LANE_BASE=main LANE_BRANCH=chore/v3-cutover bash scripts/lane/lane-check.sh --ci --lane 总控 2>&1); r=$?
[ "$r" -eq 0 ] && printf '%s' "$ex" | grep -qF "视为 v1 → v3 升级接入" && ok "升级豁免：CI 模式同样生效" || bad "CI 模式升级豁免未生效（rc=${r}）"
git -C "$u" merge -q --ff-only chore/v3-cutover
git -C "$TMP/u1-v3" switch -q -c chore/board-x main 2>/dev/null; echo y >> "$TMP/u1-v3/server/a.java"; git -C "$TMP/u1-v3" add -A
ex=$(cd "$TMP/u1-v3" && LANE_BASE=main bash scripts/lane/lane-check.sh --staged 2>&1)
assert_not_contains "$ex" "视为 v1 → v3 升级接入" "升级接入合并后基线已有 @ 配置，豁免自动失效"
# ---- ③ 卡片范围优先 ----
(cd "$p12" && bash scripts/lane/lane-status.sh 400-BE 开发中 "可改=y/400-BE/* web/feature/*" >/dev/null)
mkdir -p "$TMP/p12-400-BE/web/feature" && echo a > "$TMP/p12-400-BE/web/feature/a.js"
c1=$(cd "$TMP/p12-400-BE" && bash scripts/lane/lane-check.sh 2>&1)
assert_contains "$c1" "超出泳道「后端」：web/feature/a.js" "未开卡片范围优先：跨泳道文件按泳道拦"
sed -i.bak 's/^@卡片范围优先 .*/@卡片范围优先 on/' "$p12/.lanes" && rm -f "$p12/.lanes.bak"; cp "$p12/.lanes" "$TMP/p12-400-BE/.lanes"
c2=$(cd "$TMP/p12-400-BE" && bash scripts/lane/lane-check.sh 2>&1)
assert_not_contains "$c2" "超出泳道「后端」：web/feature/a.js" "卡片范围优先：落在卡片【可改】内即放行（可跨泳道）"
g1=$(cd "$TMP/p12-400-BE" && printf '{"tool_input":{"file_path":"%s/web/feature/b.js"}}' "$TMP/p12-400-BE" | bash scripts/lane/lane-guard.sh 2>&1); r=$?
[ "$r" -eq 0 ] && ok "实时守卫与 lane-check 一致：卡片范围内跨泳道放行" || bad "实时守卫拦了卡片范围内的文件：$g1"
g2=$(cd "$TMP/p12-400-BE" && printf '{"tool_input":{"file_path":"%s/web/other/c.js"}}' "$TMP/p12-400-BE" | bash scripts/lane/lane-guard.sh 2>&1); r=$?
[ "$r" -ne 0 ] && ok "实时守卫：卡片范围外的跨泳道文件仍拦" || bad "实时守卫放行了卡片范围外的文件"
(cd "$p12" && bash scripts/lane/lane-status.sh 400-BE 开发中 "可改=y/400-BE/* web/feature/* .env" >/dev/null)
echo "K=V" > "$TMP/p12-400-BE/.env"
c3=$(cd "$TMP/p12-400-BE" && bash scripts/lane/lane-check.sh 2>&1)
assert_contains "$c3" "禁止改动：.env" "卡片范围优先不越过 !禁止"
rm -f "$TMP/p12-400-BE/.env" "$TMP/p12-400-BE/web/feature/a.js"
# ---- ⑤ 需求表格行 ----
printf '# 口径清单\n\n| 编号 | 口径 |\n|---|---|\n| SP-13 | 待办中心汇总各类待办 |\n' > "$p12/docs/口径清单.md"
sed -i.bak 's#^@需求文件 .*#@需求文件    docs/口径清单.md#' "$p12/.lanes" && rm -f "$p12/.lanes.bak"
(cd "$p12" && bash scripts/lane/lane-status.sh 400-BE 开发中 "需求=SP-13 XX-99" >/dev/null)
cx=$(cd "$p12" && bash scripts/lane/lane-ctx.sh 400-BE 2>&1)
assert_contains "$cx" "| SP-13 | 待办中心汇总各类待办 |" "派工说明从 @需求文件 的表格行带出口径原文"
assert_contains "$cx" "（出自 docs/口径清单.md）" "派工说明注明口径出处"
bk=$(cd "$p12" && bash scripts/lane/lane-board.sh --check 2>&1)
assert_contains "$bk" "400-BE：需求编号 XX-99 找不到原文" "看板检查：卡片引用的需求编号找不到原文时告警"
assert_not_contains "$bk" "需求编号 SP-13 找不到原文" "看板检查：表格行里的编号算找到"
# 「需求」字段写了说明文字时，只按像编号的词取原文：单独的数字不能匹配上序号相同的表格行
printf '| 1 | P-11 | 无关的待确认事项 |\n' >> "$p12/docs/口径清单.md"
(cd "$p12" && bash scripts/lane/lane-status.sh 400-BE 开发中 "需求=总控交接 2026-12-13 待办第 1 项（人定：只做去缓存） SP-13" >/dev/null)
cx=$(cd "$p12" && bash scripts/lane/lane-ctx.sh 400-BE 2>&1)
assert_contains "$cx" "| SP-13 | 待办中心汇总各类待办 |" "需求字段夹说明文字时仍带出编号的原文"
assert_not_contains "$cx" "无关的待确认事项" "需求字段里的「第 1 项」不会匹配序号为 1 的表格行"
bk=$(cd "$p12" && bash scripts/lane/lane-board.sh --check 2>&1)
assert_not_contains "$bk" "需求编号 1 找不到原文" "看板检查：说明文字里的数字不当需求编号"
assert_not_contains "$bk" "需求编号 总控交接" "看板检查：说明文字不当需求编号"
(cd "$p12" && bash scripts/lane/lane-status.sh 400-BE 开发中 "需求=REQ-012、AC-012-2 A1-B D13 57 2026-12-13「P4 A-1中 中-1" >/dev/null)
ids=$(cd "$p12" && bash -c '. scripts/lane/lib.sh; card_req_ids 400-BE | tr "\n" " "' 2>&1)
assert_eq "$ids" "REQ-012 AC-012-2 A1-B " "card_req_ids 只取带连字符和数字的编号（顿号分隔也认）"
# ---- ⑥ 纯数字卡号不报端口告警 ----
pw=$(lib_eval 'card_ports 259 2>&1 1>/dev/null')
assert_eq "$pw" "" "纯数字卡号（259）不报「卡序号 ≥100」"
assert_eq "$(lib_eval 'card_ports 256a')" "前端=16256 后端=18256" "字母后缀卡号：基数 + 卡号 + 10000 偏移"
# ---- ⑦ 总控 worktree、总控交接容忍 ----
git -C "$p12" add -A && git -C "$p12" commit -q -m "chore: 前面用例的规则与口径" --no-verify   # 只留下要测的总控交接改动
git -C "$p12" worktree add -q -b chore/board-idle "$TMP/p12-总控" main
echo "泳道=总控" > "$TMP/p12-总控/.lane"
mkdir -p "$p12/docs/交接记录/总控" && echo "夜巡" > "$p12/docs/交接记录/总控/2026-12-12.md"
hh=$(cd "$p12" && bash scripts/lane/lane-health.sh --no-fetch 2>&1)
assert_contains "$hh" "总控 worktree]（不计开发名额）" "健康检查：总控 worktree 单独列出"
assert_not_contains "$hh" "p12-总控 [chore/board-idle] 落后" "总控 worktree 不计入开发 worktree"
assert_contains "$hh" "除卡片 / 看板 / 总控交接外无未提交改动" "健康检查：容忍主目录的总控交接改动"
(cd "$p12" && bash scripts/lane/lane-health.sh --no-fetch >/dev/null 2>&1); r_full=$?
hs=$(cd "$p12" && bash scripts/lane/lane-health.sh --summary --no-fetch 2>&1); r_sum=$?
assert_contains "$hs" "# 泳道健康度" "健康摘要：保留标题"
assert_contains "$hs" "**总体：" "健康摘要：保留总体一行"
assert_not_contains "$hs" "## 主目录" "健康摘要：不列分节"
n_green=$(printf '%s\n' "$hs" | grep -c '^🟢'); assert_eq "$n_green" "0" "健康摘要：不列绿项（按行首）"
assert_eq "$r_sum" "$r_full" "健康摘要：退出码与完整版一致"
if [ "$r_full" -ne 0 ]; then printf '%s\n' "$hs" | grep -q '^🔴' && ok "健康摘要：有红项时按行列出红项" || bad "健康摘要：完整版有红项，摘要没有 🔴 开头的行"; else ok "健康摘要：完整版无红项（跳过红项断言）"; fi
hs_n=$(cd "$p12" && bash scripts/lane/lane-health.sh --no-fetch --summary 2>&1); r_n=$?
assert_eq "$r_n" "$r_sum" "健康摘要：参数顺序不影响退出码"
assert_not_contains "$hs_n" "## 主目录" "健康摘要：参数反序时仍只输出摘要"
o=$(cd "$p12" && bash scripts/lane/lane-health.sh --bogus 2>&1); r=$?
[ "$r" -ne 0 ] && printf '%s' "$o" | grep -qF "未知参数" && ok "健康检查：未知参数报错" || bad "健康检查未知参数未报错（rc=${r}）：$o"
# ---- ⑧ 开工须卡片已在主干 ----
mk12 430-BE 后端 就绪
nw=$(cd "$p12" && bash scripts/lane/lane-new.sh 430-BE 2>&1); r=$?
[ "$r" -ne 0 ] && printf '%s' "$nw" | grep -qF "还没合入主干" && [ ! -d "$TMP/p12-430-BE" ] && ok "卡片没合入主干时 lane-new 不开工" || bad "未入主干的卡开工了（rc=${r}）"
sed -i.bak 's/^@WIP .*/@WIP         开发=9 待审查=9 待合并=9 会话=9/' "$p12/.lanes" && rm -f "$p12/.lanes.bak"
ptn=$(cd "$p12" && bash scripts/lane/lane-patrol.sh 2>&1)
git -C "$p12" checkout -q -- .lanes
assert_contains "$ptn" "430-BE：卡片还没合入主干，待总控提交推送后再派" "巡检：未入主干的卡不派"
git -C "$p12" add docs/任务卡/430-BE.md && git -C "$p12" commit -q -m "chore: 430" --no-verify
nw=$(cd "$p12" && bash scripts/lane/lane-new.sh 430-BE 2>&1); r=$?
[ "$r" -eq 0 ] && [ -f "$TMP/p12-430-BE/docs/任务卡/430-BE.md" ] && ok "卡片入主干后开工，worktree 里有这张卡" || bad "入主干后仍开不了工（rc=${r}）"
git -C "$p12" worktree add -q --detach "$TMP/p12-old" "$(git -C "$p12" rev-list --max-parents=0 HEAD | head -1)"
git -C "$TMP/p12-old" switch -q -c tmp-old
mk12 431-BE 后端 就绪; git -C "$p12" add docs/任务卡/431-BE.md && git -C "$p12" commit -q -m "chore: 431" --no-verify
hr=$(cd "$TMP/p12-old" && bash "$p12/scripts/lane/lane-new.sh" 431-BE --here 2>&1); r=$?
[ "$r" -ne 0 ] && printf '%s' "$hr" | grep -qF "HEAD 里没有卡片" && [ "$(git -C "$TMP/p12-old" rev-parse --abbrev-ref HEAD)" = tmp-old ] \
  && ok "--here 接管的 worktree 的 HEAD 里没有卡：拒绝，分支不改名" || bad "--here 未核对 HEAD（rc=${r}）"
fresh="$TMP/fresh-install"; init_repo "$fresh"; "$PKG_DIR/install.sh" "$fresh" >/dev/null 2>&1
[ -f "$fresh/docs/需求/PRD.md" ] && ok "新项目安装仍放示例 PRD（没有被刚复制的 .lanes 误判为升级）" || bad "新项目安装漏了示例 PRD"
# ---- ④ 自动提交带上 @提交尾行 ----
p13="$TMP/p13"; init_repo "$p13"; "$PKG_DIR/install.sh" "$p13" >/dev/null 2>&1
sed -i.bak 's/^@提交尾行 .*/@提交尾行 批次: 无| 影响: docs |BREAKING: 无   # 注释/' "$p13/.lanes" && rm -f "$p13/.lanes.bak"
printf -- '---\n卡号: BE-01\n标题: 一\n短名: one\n泳道: 后端\n状态: 就绪\n状态时间: 2026-12-12 09:00\n可改: server/*\n---\n' > "$p13/docs/任务卡/BE-01.md"
git -C "$p13" add -A && git -C "$p13" commit -q -m "chore: 基线" --no-verify
(cd "$p13" && bash scripts/lane/lane-status.sh BE-01 阻塞 --commit >/dev/null 2>&1)
msg=$(git -C "$p13" log -1 --format=%B)
exp13=$(printf 'chore(看板): BE-01 → 阻塞\n\n批次: 无\n影响: docs\nBREAKING: 无')
[ "$msg" = "$exp13" ] && ok "自动提交：标题、空行、三行尾行（去掉 | 两侧前导空格）逐字一致" || bad "自动提交信息不对：$msg"
sed -i.bak 's/^@提交尾行 .*/@提交尾行/' "$p13/.lanes" && rm -f "$p13/.lanes.bak"
(cd "$p13" && bash scripts/lane/lane-status.sh BE-01 就绪 --commit >/dev/null 2>&1)
[ "$(git -C "$p13" log -1 --format=%B | sed '/^$/d' | wc -l | tr -d ' ')" = 1 ] && ok "@提交尾行 为空：只有标题" || bad "@提交尾行 为空时提交信息不对"
# 自动提交被 commit-msg 拒绝：lane-status / lane-new 都报失败，不报开工成功
hp13=$(git -C "$p13" config core.hooksPath || echo .git/hooks); mkdir -p "$p13/$hp13"
printf '#!/bin/sh\necho "commit-msg 拒绝" >&2\nexit 1\n' > "$p13/$hp13/commit-msg"; chmod +x "$p13/$hp13/commit-msg"
o=$(cd "$p13" && bash scripts/lane/lane-status.sh BE-01 阻塞 --commit 2>&1); r=$?
[ "$r" -ne 0 ] && printf '%s' "$o" | grep -qF "主目录提交失败" && ok "commit-msg 拒绝：lane-status 返回失败" || bad "commit-msg 拒绝后 lane-status 仍成功（rc=${r}）"
git -C "$p13" checkout -q HEAD -- docs/任务卡/BE-01.md
o=$(cd "$p13" && bash scripts/lane/lane-new.sh BE-01 2>&1); r=$?
[ "$r" -ne 0 ] && printf '%s' "$o" | grep -qF "worktree 已建" && ok "commit-msg 拒绝：lane-new 报失败并给出补提交命令" || bad "commit-msg 拒绝后 lane-new 仍报成功（rc=${r}）：$o"
rm -f "$p13/$hp13/commit-msg"; git -C "$p13" checkout -q HEAD -- docs/任务卡/BE-01.md
git -C "$p13" worktree remove --force "$(git -C "$p13" worktree list --porcelain | awk '/^worktree /{print substr($0,10)}' | grep -F BE-01)" 2>/dev/null
git -C "$p13" branch -D "$(git -C "$p13" branch --format='%(refname:short)' | grep BE-01)" >/dev/null 2>&1
# 主目录直推 main 只放行基线的 !总控专属
dck() { (cd "$p13" && bash scripts/lane/lane-check.sh --staged 2>&1); }
mkdir -p "$p13/docs/交接记录/总控" "$p13/docs/计划"
echo x > "$p13/docs/交接记录/总控/2026-12-12.md"; git -C "$p13" add -A
o=$(dck); [ $? -eq 0 ] && ok "主目录直推：总控交接放行" || bad "主目录直推总控交接被拦：$o"
git -C "$p13" reset -q; rm -rf "$p13/docs/交接记录/总控"
echo x > "$p13/docs/交接记录/BE-01.md"; git -C "$p13" add -A
o=$(dck); [ $? -ne 0 ] && printf '%s' "$o" | grep -qF "主目录直推 main 只能改总控专属" && ok "主目录直推：!公共 的他卡交接被拦" || bad "主目录直推放行了他卡交接：$o"
git -C "$p13" reset -q; rm -f "$p13/docs/交接记录/BE-01.md"
echo x > "$p13/docs/计划/p.md"; git -C "$p13" add -A
o=$(dck); [ $? -ne 0 ] && ok "主目录直推：总控泳道行里、但不是总控专属的文件被拦" || bad "主目录直推放行了非专属文件：$o"
git -C "$p13" reset -q; rm -rf "$p13/docs/计划"
sed -i.bak 's|^!总控专属  |!总控专属  ci/* |' "$p13/.lanes" && rm -f "$p13/.lanes.bak"; mkdir -p "$p13/ci"; echo x > "$p13/ci/a.yml"; git -C "$p13" add -A
o=$(dck); [ $? -ne 0 ] && printf '%s' "$o" | grep -qF "ci/a.yml" && ok "同一提交先扩 !总控专属 再直推：按基线拦下" || bad "同一提交扩清单后直推被放行：$o"
git -C "$p13" reset -q; git -C "$p13" checkout -q -- .lanes; rm -rf "$p13/ci"
git -C "$p13" worktree add -q -b docs/board "$TMP/p13-总控" HEAD
printf '泳道=总控\n' > "$TMP/p13-总控/.lane"
hh13=$(cd "$p13" && bash scripts/lane/lane-health.sh --no-fetch 2>&1)
assert_contains "$hh13" "总控 worktree]（不计开发名额）" "总控 worktree 不计开发名额、不报已合入未清理"
o=$(cd "$p13" && LANE_BASE="$(echo blob | git hash-object -w --stdin)" bash scripts/lane/lane-check.sh --staged 2>&1); r=$?
[ "$r" -ne 0 ] && printf '%s' "$o" | grep -qF "读取基线" && ok "读不到基线文件列表：不当作首次接入、不放行" || bad "基线读取失败仍放行（rc=${r}）：$o"
# 子目录里手跑检查：基线 .lanes 仍按仓库根目录解析，不误判为首次接入
mkdir -p "$p13/docs/计划"; echo x > "$p13/docs/计划/p.md"; git -C "$p13" add -A
o=$(cd "$p13/docs" && bash ../scripts/lane/lane-check.sh --staged 2>&1); r=$?
[ "$r" -ne 0 ] && printf '%s' "$o" | grep -qF "docs/计划/p.md" && ! printf '%s' "$o" | grep -qF "视为接入" && ok "子目录里检查：不误判首次接入，越界照拦" || bad "子目录里检查被跳过（rc=${r}）：$o"
git -C "$p13" reset -q; rm -rf "$p13/docs/计划"
# 巡检：只剩一个名额时首卡部分开工（卡片提交被拒）→ 停派；抓取主干失败 → 不派新卡
p14="$TMP/p14"; b14="$TMP/p14-origin.git"
init_repo "$p14"; git init -q --bare -b main "$b14"; git -C "$p14" remote add origin "$b14"
"$PKG_DIR/install.sh" "$p14" >/dev/null 2>&1
sed -i.bak 's/^@WIP .*/@WIP         开发=1 待审查=9 待合并=9 会话=9/' "$p14/.lanes" && rm -f "$p14/.lanes.bak"
for c in 01 02; do printf -- '---\n卡号: BE-%s\n标题: 卡\n短名: c%s\n泳道: 后端\n状态: 就绪\n状态时间: 2026-12-12 09:00\n可改: server/m%s/*\n---\n' "$c" "$c" "$c" > "$p14/docs/任务卡/BE-$c.md"; done
git -C "$p14" add -A && git -C "$p14" commit -q -m "chore: 基线" --no-verify && git -C "$p14" push -q -u origin main
hp14=$(git -C "$p14" config core.hooksPath || echo .git/hooks); mkdir -p "$p14/$hp14"
printf '#!/bin/sh\nexit 1\n' > "$p14/$hp14/commit-msg"; chmod +x "$p14/$hp14/commit-msg"
o=$(cd "$p14" && bash scripts/lane/lane-patrol.sh --apply 2>&1)
printf '%s' "$o" | grep -qF "已部分开工" && printf '%s' "$o" | grep -qF "lane-status.sh BE-01 开发中" && [ -d "$TMP/p14-BE-01" ] && [ ! -d "$TMP/p14-BE-02" ] \
  && ! printf '%s' "$o" | grep -qE "已开工 BE-02|BE-02 开工失败" && ok "巡检：首卡部分开工后停派（带补提交命令），第二张没尝试开工" || bad "部分开工后处理不对：$o"
sed -i.bak 's/^@WIP .*/@WIP         开发=9 待审查=9 待合并=9 会话=9/' "$p14/.lanes" && rm -f "$p14/.lanes.bak"
git -C "$p14" remote set-url origin "$TMP/不存在.git"
o=$(cd "$p14" && bash scripts/lane/lane-patrol.sh --apply 2>&1)
printf '%s' "$o" | grep -qF "本轮不派新卡" && [ ! -d "$TMP/p14-BE-02" ] && ok "巡检：有名额但抓取主干失败，不派新卡" || bad "抓取失败仍派卡：$o"
git -C "$p14" remote set-url origin "$b14"
# 收尾：待确认记录按假 gh 核验为 MERGED；卡片提交被拒时什么都不清理、记录保留；修好后原样重跑只清本卡记录
mkgh() { mkdir -p "$TMP/$1"; : > "$TMP/$1/log"
  printf '#!/bin/sh\necho "$*" >> "%s"\ncase "$1 $2" in\n  "repo view") exit 0;;\n  "pr list") %s;;\n  "pr view") case "$*" in *headRefOid*) %s;; *) %s;; esac;;\n  *) exit 0;;\nesac\n' "$TMP/$1/log" "$2" "$4" "$3" > "$TMP/$1/gh"; chmod +x "$TMP/$1/gh"; }
br01=$(awk -F': ' '/^分支:/{print $2}' "$p14/docs/任务卡/BE-01.md")
mkgh fake-gh14 "echo 7" "echo MERGED" "printf 'MERGED\\t$br01\\tmain\\t0000000000000000000000000000000000000000\\n'"; gh14="$TMP/fake-gh14"
pf14="$p14/.git/lane-merge-pending"; printf '7\tBE-01\n8\tBE-09\n' > "$pf14"
o=$(cd "$p14" && env PATH="$gh14:$PATH" bash scripts/lane/lane-done.sh BE-01 2>&1); r=$?
[ "$r" -ne 0 ] && printf '%s' "$o" | grep -qF "还没有清理任何东西" && [ -d "$TMP/p14-BE-01" ] && [ "$(cat "$pf14")" = "$(printf '7\tBE-01\n8\tBE-09')" ] \
  && ok "收尾：卡片提交被拒，worktree 与待确认记录都保留" || bad "收尾提交被拒时仍清理（rc=${r}）：$o"
# 提交钩子在开发副本里写了草稿：删除前复核拦下，不 --force
printf '#!/bin/sh\necho draft > "%s/server-draft.txt"\nexit 0\n' "$TMP/p14-BE-01" > "$p14/$hp14/commit-msg"
o=$(cd "$p14" && env PATH="$gh14:$PATH" bash scripts/lane/lane-done.sh BE-01 2>&1); r=$?
[ "$r" -ne 0 ] && [ -f "$TMP/p14-BE-01/server-draft.txt" ] && [ -f "$TMP/p14-BE-01/.lane" ] && grep -q "BE-01" "$pf14" \
  && ok "收尾：写卡期间开发副本出现新改动，没有删除（.lane 在、记录保留）" || bad "写卡期间的新改动被删或记录被清（rc=${r}）：$o"
rm -f "$TMP/p14-BE-01/server-draft.txt" "$p14/$hp14/commit-msg"
o=$(cd "$p14" && env PATH="$gh14:$PATH" bash scripts/lane/lane-done.sh BE-01 2>&1); r=$?
[ "$r" -eq 0 ] && [ ! -d "$TMP/p14-BE-01" ] && [ "$(cat "$pf14")" = "$(printf '8\tBE-09')" ] && git -C "$p14" show HEAD:docs/任务卡/BE-01.md | grep -q "^状态: 已合并" \
  && ok "收尾：修好后原样重跑，清理并只清本卡记录" || bad "收尾重跑不对（rc=${r}）：$o"
# 收尾的身份核对与安全删除
printf -- '---\n卡号: BE-03\n标题: 卡\n短名: c03\n泳道: 后端\n状态: 开发中\n状态时间: 2026-12-12 09:00\nworktree: %s\n可改: server/m03/*\n---\n' "$TMP/p14-x" > "$p14/docs/任务卡/BE-03.md"
git -C "$p14" add -A && git -C "$p14" commit -q -m "chore: 03" --no-verify
git -C "$p14" worktree add -q -b other "$TMP/p14-x" HEAD; printf '卡号=BE-03\n泳道=后端\n' > "$TMP/p14-x/.lane"
o=$(cd "$p14" && bash scripts/lane/lane-done.sh BE-03 --merged 2>&1); r=$?
[ "$r" -ne 0 ] && printf '%s' "$o" | grep -qF "身份对不上" && [ -d "$TMP/p14-x" ] && git -C "$p14" show HEAD:docs/任务卡/BE-03.md | grep -q "^状态: 开发中" \
  && ok "收尾：卡片没有分支（.lane 卡号正确）：不写卡、不删" || bad "卡片分支为空仍收尾（rc=${r}）：$o"
awk '{ print } /^状态: 开发中/ { print "分支: other" }' "$p14/docs/任务卡/BE-03.md" > "$TMP/be03" && mv "$TMP/be03" "$p14/docs/任务卡/BE-03.md"
git -C "$p14" commit -q -m "chore: 03 分支" --no-verify -- docs/任务卡/BE-03.md; rm -f "$TMP/p14-x/.lane"
o=$(cd "$p14" && bash scripts/lane/lane-done.sh BE-03 --merged 2>&1); r=$?
[ "$r" -ne 0 ] && printf '%s' "$o" | grep -qF "身份对不上" && [ -d "$TMP/p14-x" ] && git -C "$p14" show HEAD:docs/任务卡/BE-03.md | grep -q "^状态: 开发中" \
  && ok "收尾：分支对得上但副本没有 .lane：不写卡、不删" || bad "缺 .lane 仍收尾（rc=${r}）：$o"
o=$(cd "$p14" && bash scripts/lane/lane-new.sh BE-02 2>&1) || bad "BE-02 开工失败：$o"
echo note > "$TMP/p14-BE-02/.claude/notes.md"
o=$(cd "$p14" && bash scripts/lane/lane-done.sh BE-02 --merged 2>&1); r=$?
[ "$r" -ne 0 ] && [ -f "$TMP/p14-BE-02/.claude/notes.md" ] && git -C "$p14" show HEAD:docs/任务卡/BE-02.md | grep -q "^状态: 开发中" \
  && ok "收尾：.claude/ 下的用户草稿算改动，不写卡、不删" || bad ".claude 草稿被忽略（rc=${r}）：$o"
rm -f "$TMP/p14-BE-02/.claude/notes.md"
git -C "$p14" worktree add -q --detach "$TMP/p14-rv" HEAD; printf '卡号=BE-02\n泳道=后端\n' > "$TMP/p14-rv/.lane"
git -C "$p14" worktree lock "$TMP/p14-BE-02"
l0=$(cat "$TMP/p14-BE-02/.lane"); c0=$(cat "$TMP/p14-BE-02/.claude/settings.local.json")
o=$(cd "$p14" && bash scripts/lane/lane-done.sh BE-02 --merged 2>&1); r=$?
[ "$r" -ne 0 ] && [ "$(cat "$TMP/p14-BE-02/.lane")" = "$l0" ] && [ "$(cat "$TMP/p14-BE-02/.claude/settings.local.json")" = "$c0" ] \
  && ok "收尾：普通删除失败（worktree 锁定）时报失败，生成文件原文不变" || bad "删除失败后没恢复（rc=${r}）：$o"
git -C "$p14" worktree unlock "$TMP/p14-BE-02"
o=$(cd "$p14" && bash scripts/lane/lane-done.sh BE-02 --merged 2>&1); r=$?
[ "$r" -ne 0 ] && [ ! -d "$TMP/p14-BE-02" ] && [ -d "$TMP/p14-rv" ] && printf '%s' "$o" | grep -qF "不是唯一的审查 / 验收身份" \
  && ok "收尾：指向本卡但泳道不是审查 / 验收的 worktree 不删、报失败" || bad "非审查身份的 worktree 处理不对（rc=${r}）：$o"
printf '卡号=BE-02\n泳道=审查\n' > "$TMP/p14-rv/.lane"
o=$(cd "$p14" && bash scripts/lane/lane-done.sh BE-02 --merged 2>&1); r=$?
[ "$r" -eq 0 ] && [ ! -d "$TMP/p14-rv" ] && ok "收尾：审查 worktree 身份唯一时安全删除" || bad "审查 worktree 未删（rc=${r}）：$o"
# .claude 是被跟踪的符号链接（指向共享配置）：删除 worktree 不动链接指向的外部文件
printf -- '---\n卡号: BE-04\n标题: 卡\n短名: c04\n泳道: 后端\n状态: 就绪\n状态时间: 2026-12-12 09:00\n可改: server/m04/*\n---\n' > "$p14/docs/任务卡/BE-04.md"
git -C "$p14" add docs/任务卡/BE-04.md && git -C "$p14" commit -q -m "chore: 04" --no-verify && git -C "$p14" push -q origin main
o=$(cd "$p14" && bash scripts/lane/lane-new.sh BE-04 2>&1) || bad "BE-04 开工失败：$o"
mkdir -p "$TMP/shared-claude"; echo keep > "$TMP/shared-claude/settings.local.json"
rm -rf "$TMP/p14-BE-04/.claude"; ln -s "$TMP/shared-claude" "$TMP/p14-BE-04/.claude"
git -C "$TMP/p14-BE-04" add .claude && git -C "$TMP/p14-BE-04" commit -q -m "chore: 共享配置" --no-verify
o=$(cd "$p14" && bash scripts/lane/lane-done.sh BE-04 --merged 2>&1); r=$?
[ "$r" -eq 0 ] && [ ! -d "$TMP/p14-BE-04" ] && [ "$(cat "$TMP/shared-claude/settings.local.json" 2>/dev/null)" = keep ] \
  && ok "收尾：.claude 为跟踪的符号链接时，外部配置原样保留" || bad "外部配置被动了（rc=${r}）：$o"
# 删本地分支须能证明已合入：没有 gh → 留；gh 查不到 PR（空结果 / 失败）→ 留；PR 合并时的提交一致 → 删
br04=$(git -C "$p14" show HEAD:docs/任务卡/BE-04.md | awk -F': ' '/^分支:/{print $2}')
git -C "$p14" rev-parse -q --verify "refs/heads/$br04" >/dev/null && printf '%s' "$o" | grep -qF "没有可核对的已合并 PR" \
  && ok "收尾：没有 gh 时 --merged 不删本地分支" || bad "没有 gh 仍删了分支：$o"
git -C "$p14" branch -D "$br04" >/dev/null
st14() { printf -- '---\n卡号: %s\n标题: 卡\n短名: c%s\n泳道: 后端\n状态: 就绪\n状态时间: 2026-12-12 09:00\n可改: server/m%s/*\n---\n' "$1" "$2" "$2" > "$p14/docs/任务卡/$1.md"
  git -C "$p14" add "docs/任务卡/$1.md" && git -C "$p14" commit -q -m "chore: $1" --no-verify && git -C "$p14" push -q origin main
  (cd "$p14" && bash scripts/lane/lane-new.sh "$1" >/dev/null 2>&1) || bad "$1 开工失败"; }
st14 BE-06 06; br06=$(git -C "$p14" show HEAD:docs/任务卡/BE-06.md | awk -F': ' '/^分支:/{print $2}')
mkgh gh-empty "exit 0" "exit 1" "exit 1"; mkgh gh-fail "exit 1" "exit 1" "exit 1"
o=$(cd "$p14" && env PATH="$TMP/gh-empty:$PATH" bash scripts/lane/lane-done.sh BE-06 --merged 2>&1); r=$?
[ "$r" -eq 0 ] && git -C "$p14" rev-parse -q --verify "refs/heads/$br06" >/dev/null && ok "收尾：gh 查不到已合并 PR（空结果）时不删本地分支" || bad "空结果仍删分支（rc=${r}）：$o"
git -C "$p14" branch -D "$br06" >/dev/null
st14 BE-07 07; br07=$(git -C "$p14" show HEAD:docs/任务卡/BE-07.md | awk -F': ' '/^分支:/{print $2}')
o=$(cd "$p14" && env PATH="$TMP/gh-fail:$PATH" bash scripts/lane/lane-done.sh BE-07 --merged 2>&1); r=$?
[ "$r" -eq 0 ] && git -C "$p14" rev-parse -q --verify "refs/heads/$br07" >/dev/null && ok "收尾：gh 查询失败时不删本地分支" || bad "查询失败仍删分支（rc=${r}）：$o"
git -C "$p14" branch -D "$br07" >/dev/null
st14 BE-08 08; br08=$(git -C "$p14" show HEAD:docs/任务卡/BE-08.md | awk -F': ' '/^分支:/{print $2}'); s8=$(git -C "$p14" rev-parse "refs/heads/$br08")
mkgh gh-ok "echo 99" "echo MERGED" "printf 'MERGED\\t$br08\\tmain\\t$s8\\n'"
mkgh gh-open "echo 99" "echo OPEN" "printf 'OPEN\\t$br08\\tmain\\t$s8\\n'"
o=$(cd "$p14" && env PATH="$TMP/gh-open:$PATH" bash scripts/lane/lane-done.sh BE-08 --pr 12 2>&1); r=$?
[ "$r" -ne 0 ] && printf '%s' "$o" | grep -qF "不是已合并" && [ -d "$TMP/p14-BE-08" ] && git -C "$p14" rev-parse -q --verify "refs/heads/$br08" >/dev/null \
  && ok "收尾：--pr 给的 PR 还是 OPEN（同 SHA）：不收尾、不删" || bad "OPEN 的 PR 被当成已合并（rc=${r}）：$o"
# PR 归属不对（来源分支 / 目标分支）：写卡、清理之前就停，HEAD、worktree、待确认记录都不变
printf '12\tBE-08\n' >> "$pf14"
h8=$(git -C "$p14" rev-parse HEAD); pfc=$(cat "$pf14"); c8=$(cat "$p14/docs/任务卡/BE-08.md"); i8=$(git -C "$p14" diff --cached --name-only)
mkgh gh-src "echo 99" "echo MERGED" "printf 'MERGED\\tfeat/其他-卡\\tmain\\t$s8\\n'"
mkgh gh-base "echo 99" "echo MERGED" "printf 'MERGED\\t$br08\\tdev\\t$s8\\n'"
for g in gh-src gh-base; do
  o=$(cd "$p14" && env PATH="$TMP/$g:$PATH" bash scripts/lane/lane-done.sh BE-08 --pr 12 2>&1); r=$?
  [ "$r" -ne 0 ] && printf '%s' "$o" | grep -qF "不是本卡的已合并 PR" && [ "$(git -C "$p14" rev-parse HEAD)" = "$h8" ] && [ -d "$TMP/p14-BE-08" ] && [ "$(cat "$pf14")" = "$pfc" ] \
    && [ "$(cat "$p14/docs/任务卡/BE-08.md")" = "$c8" ] && [ "$(git -C "$p14" diff --cached --name-only)" = "$i8" ] \
    && ok "收尾：PR 归属不对（${g}）在写卡前停下，卡片原文、暂存区、本卡待确认记录都不变" || bad "归属不对仍收尾（${g}，rc=${r}）：$o"
done
awk '$2 != "BE-08"' "$pf14" > "$pf14.t" && mv "$pf14.t" "$pf14"
# --pr 与待确认记录冲突、--cancel --merged：都拒绝
printf '16\tBE-08\n' >> "$pf14"
o=$(cd "$p14" && env PATH="$TMP/gh-ok:$PATH" bash scripts/lane/lane-done.sh BE-08 --pr 12 2>&1); r=$?
[ "$r" -ne 0 ] && printf '%s' "$o" | grep -qF "与待确认记录里的 PR #16 不一致" && [ "$(git -C "$p14" rev-parse HEAD)" = "$h8" ] && ok "收尾：--pr 与待确认记录冲突即停" || bad "--pr 与记录冲突没停（rc=${r}）：$o"
awk '$2 != "BE-08"' "$pf14" > "$pf14.t" && mv "$pf14.t" "$pf14"
o=$(cd "$p14" && bash scripts/lane/lane-done.sh BE-08 --cancel --merged 2>&1); r=$?
[ "$r" -ne 0 ] && printf '%s' "$o" | grep -qF "不能和 --merged / --pr 一起用" && ok "收尾：--cancel 与 --merged 冲突即停" || bad "--cancel --merged 没拒绝（rc=${r}）"
o=$(cd "$p14" && bash scripts/lane/lane-done.sh BE-08 --pr 12 --pr 13 2>&1); r=$?
[ "$r" -ne 0 ] && printf '%s' "$o" | grep -qF "只能给一次" && ok "收尾：重复 --pr 拒绝" || bad "重复 --pr 没拒绝（rc=${r}）"
o=$(cd "$p14" && env PATH="$TMP/gh-ok:$PATH" bash scripts/lane/lane-done.sh BE-08 --pr 12 2>&1); r=$?
[ "$r" -eq 0 ] && ! git -C "$p14" rev-parse -q --verify "refs/heads/$br08" >/dev/null && grep -q "^pr view 12 .*headRefOid" "$TMP/gh-ok/log" && ! grep -q "^pr view 99" "$TMP/gh-ok/log" && ok "收尾：调用方给的 PR 合并时的提交与本地一致，删本地分支" || bad "一致时没删分支（rc=${r}）：$o"
# 重跑时开发 worktree 已不在：后来重建的同名分支不删
git -C "$p14" branch "$br08" HEAD && s0=$(git -C "$p14" rev-parse "refs/heads/$br08") || { s0=""; bad "重建分支 $br08 失败"; }
o=$(cd "$p14" && env PATH="$TMP/gh-ok:$PATH" bash scripts/lane/lane-done.sh BE-08 --merged --pr 12 2>&1); r=$?
[ "$r" -eq 0 ] && [ -n "$s0" ] && [ "$(git -C "$p14" rev-parse -q --verify "refs/heads/$br08")" = "$s0" ] && printf '%s' "$o" | grep -qF "本次没有核验过的开发 worktree" \
  && ok "收尾重跑：本次没有核验过的开发 worktree，同名分支原样留给人" || bad "重跑动了未核验的分支（rc=${r}）：$o"
# 写卡时提交钩子推进了开发分支：删除前发现，worktree 与分支都保留
printf -- '---\n卡号: BE-05\n标题: 卡\n短名: c05\n泳道: 后端\n状态: 就绪\n状态时间: 2026-12-12 09:00\n可改: server/m05/*\n---\n' > "$p14/docs/任务卡/BE-05.md"
git -C "$p14" add docs/任务卡/BE-05.md && git -C "$p14" commit -q -m "chore: 05" --no-verify && git -C "$p14" push -q origin main
o=$(cd "$p14" && bash scripts/lane/lane-new.sh BE-05 2>&1) || bad "BE-05 开工失败：$o"
br05=$(git -C "$p14" show HEAD:docs/任务卡/BE-05.md | awk -F': ' '/^分支:/{print $2}')
printf '#!/bin/sh\nunset GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE\ngit -C "%s" commit -q --allow-empty --no-verify -m 并发提交\nexit 0\n' "$TMP/p14-BE-05" > "$p14/$hp14/commit-msg"; chmod +x "$p14/$hp14/commit-msg"
s5=$(git -C "$p14" rev-parse "refs/heads/$br05")
o=$(cd "$p14" && bash scripts/lane/lane-done.sh BE-05 --merged 2>&1); r=$?
rm -f "$p14/$hp14/commit-msg"
s5b=$(git -C "$p14" rev-parse -q --verify "refs/heads/$br05") || s5b=""
[ "$r" -ne 0 ] && printf '%s' "$o" | grep -qF "有了新提交" && [ -d "$TMP/p14-BE-05" ] && [ -n "$s5b" ] && [ "$s5b" != "$s5" ] \
  && ok "收尾：写卡期间开发分支被推进，worktree 与分支都保留" || bad "分支被推进后仍删除（rc=${r}）：$o"
# 已合并 PR 的 headRefOid 与核验的提交对不上：worktree 删、分支留
gh15="$TMP/fake-gh15"; mkdir -p "$gh15"
mkgh fake-gh15 "echo 9" "echo MERGED" "printf 'MERGED\\t$br05\\tmain\\t0000000000000000000000000000000000000000\\n'"
o=$(cd "$p14" && env PATH="$gh15:$PATH" bash scripts/lane/lane-done.sh BE-05 2>&1); r=$?
[ "$r" -eq 0 ] && [ ! -d "$TMP/p14-BE-05" ] && [ "$(git -C "$p14" rev-parse -q --verify "refs/heads/$br05")" = "$s5b" ] && printf '%s' "$o" | grep -qF "与 PR #9 合并时的提交对不上" \
  && ok "收尾：本地分支与 PR 合并时的提交不一致，分支留给人" || bad "headRefOid 不一致仍删分支（rc=${r}）：$o"
# gh pr list 输出了号但退出非零：输出丢弃，按查不到处理（--merged 下保留分支）
st14 BE-10 10; br10=$(git -C "$p14" show HEAD:docs/任务卡/BE-10.md | awk -F': ' '/^分支:/{print $2}'); s10=$(git -C "$p14" rev-parse "refs/heads/$br10")
mkgh gh-listfail "echo 14; exit 1" "echo MERGED" "printf 'MERGED\\t$br10\\tmain\\t$s10\\n'"
o=$(cd "$p14" && env PATH="$TMP/gh-listfail:$PATH" bash scripts/lane/lane-done.sh BE-10 --merged 2>&1); r=$?
[ "$r" -eq 0 ] && git -C "$p14" rev-parse -q --verify "refs/heads/$br10" >/dev/null && ! grep -q "^pr view 14" "$TMP/gh-listfail/log" \
  && ok "收尾：pr list 失败时丢弃它的输出，不据此删分支" || bad "用了失败查询的输出（rc=${r}）：$o"
# 取消：待确认 PR 已 CLOSED → 卡片写成取消（不推断合并），分支保留
st14 BE-11 11; br11=$(git -C "$p14" show HEAD:docs/任务卡/BE-11.md | awk -F': ' '/^分支:/{print $2}')
mkgh gh-closed "echo 15" "echo CLOSED" "exit 1"; printf '15\tBE-11\n' >> "$pf14"
o=$(cd "$p14" && env PATH="$TMP/gh-closed:$PATH" bash scripts/lane/lane-done.sh BE-11 --cancel 2>&1); r=$?
[ "$r" -eq 0 ] && git -C "$p14" show HEAD:docs/任务卡/BE-11.md | grep -q "^状态: 取消" && git -C "$p14" rev-parse -q --verify "refs/heads/$br11" >/dev/null && ! grep -q "BE-11" "$pf14" \
  && ok "收尾取消：待确认 PR 已关闭，卡片写成取消、分支保留、记录清除" || bad "取消被写成合并或记录未清（rc=${r}）：$o"
o=$(cd "$p14" && bash scripts/lane/lane-done.sh BE-11 --cancel --pr 15 2>&1); r=$?
[ "$r" -ne 0 ] && printf '%s' "$o" | grep -qF "不能和 --merged / --pr 一起用" && ok "收尾：--cancel 与 --pr 冲突即停" || bad "冲突参数没拒绝（rc=${r}）"

# 带已初始化子模块的开发 worktree：git 拒绝普通删除；整棵树干净且子模块提交已推送才 --force，否则保留
sb="$TMP/p14-sub.git"; git init -q --bare -b main "$sb"; sbw="$TMP/p14-subw"; git init -q -b main "$sbw"
git -C "$sbw" commit -q --allow-empty -m s && git -C "$sbw" push -q "$sb" main
git -C "$p14" -c protocol.file.allow=always submodule add -q "$sb" proto >/dev/null 2>&1 && git -C "$p14" commit -q -m "chore: 子模块" --no-verify && git -C "$p14" push -q origin main
subinit() { git -C "$1" -c protocol.file.allow=always submodule update -q --init >/dev/null 2>&1 || bad "$1 子模块初始化失败"; }
st14 BE-12 12; subinit "$TMP/p14-BE-12"
o=$(cd "$p14" && env PATH="$TMP/gh-empty:$PATH" bash scripts/lane/lane-done.sh BE-12 --merged 2>&1); r=$?
[ "$r" -eq 0 ] && [ ! -d "$TMP/p14-BE-12" ] && ok "收尾：带子模块的干净 worktree 能删除" || bad "带子模块的干净 worktree 没删掉（rc=${r}）：$o"
st14 BE-13 13; subinit "$TMP/p14-BE-13"; echo x > "$TMP/p14-BE-13/proto/草稿.txt"
git -C "$p14" config submodule.proto.ignore all
o=$(cd "$p14" && env PATH="$TMP/gh-empty:$PATH" bash scripts/lane/lane-done.sh BE-13 --merged 2>&1); r=$?
git -C "$p14" config --unset submodule.proto.ignore
[ "$r" -ne 0 ] && [ -f "$TMP/p14-BE-13/proto/草稿.txt" ] && ok "收尾：子模块里有未跟踪文件（即使配置 ignore=all）不删除" || bad "子模块里的改动被删（rc=${r}）：$o"
st14 BE-14 14; subinit "$TMP/p14-BE-14"
git -C "$TMP/p14-BE-14/proto" commit -q --allow-empty -m 本地 && s14=$(git -C "$TMP/p14-BE-14/proto" rev-parse HEAD)
git -C "$TMP/p14-BE-14" add proto && git -C "$TMP/p14-BE-14" commit -q -m "chore: 指针" --no-verify
o=$(cd "$p14" && env PATH="$TMP/gh-empty:$PATH" bash scripts/lane/lane-done.sh BE-14 --merged 2>&1); r=$?
[ "$r" -ne 0 ] && [ "$(git -C "$TMP/p14-BE-14/proto" rev-parse HEAD 2>/dev/null)" = "$s14" ] && printf '%s' "$o" | grep -qF "子模块有没推送的提交" \
  && ok "收尾：子模块有没推送的提交时不删除" || bad "子模块未推送的提交被删（rc=${r}）：$o"
# 子模块本地分支有未推送提交、HEAD 切回已推送的 detached：不删
st14 BE-15 15; subinit "$TMP/p14-BE-15"; sm15="$TMP/p14-BE-15/proto"
git -C "$sm15" checkout -q -b 本地分支 && git -C "$sm15" commit -q --allow-empty -m 草稿 && s15=$(git -C "$sm15" rev-parse HEAD) && git -C "$sm15" checkout -q --detach origin/main
o=$(cd "$p14" && env PATH="$TMP/gh-empty:$PATH" bash scripts/lane/lane-done.sh BE-15 --merged 2>&1); r=$?
[ "$r" -ne 0 ] && printf '%s' "$o" | grep -qF "子模块有没推送的提交或未提交改动" && [ "$(git -C "$sm15" rev-parse 本地分支 2>/dev/null)" = "$s15" ] && ok "收尾：子模块本地分支有未推送提交（HEAD 已切回）不删除" || bad "子模块本地分支提交被删（rc=${r}）：$o"
# deinit 后子模块仓库仍在、里面有未推送提交：不删
st14 BE-16 16; subinit "$TMP/p14-BE-16"; git -C "$TMP/p14-BE-16/proto" branch 留存 && git -C "$TMP/p14-BE-16/proto" checkout -q 留存 && git -C "$TMP/p14-BE-16/proto" commit -q --allow-empty -m 草稿 && git -C "$TMP/p14-BE-16/proto" checkout -q --detach origin/main
s16=$(git -C "$TMP/p14-BE-16/proto" rev-parse 留存); git -C "$TMP/p14-BE-16" submodule deinit -q --all >/dev/null 2>&1 || bad "BE-16 deinit 失败"
l16=$(ls -A "$TMP/p14-BE-16/proto") && [ -z "$l16" ] || bad "BE-16 deinit 没有清空子模块工作区"
o=$(cd "$p14" && env PATH="$TMP/gh-empty:$PATH" bash scripts/lane/lane-done.sh BE-16 --merged 2>&1); r=$?
[ "$r" -ne 0 ] && printf '%s' "$o" | grep -qF "子模块有没推送的提交或未提交改动" && git --git-dir="$(git -C "$TMP/p14-BE-16" rev-parse --path-format=absolute --git-path modules)/proto" cat-file -e "$s16" && ok "收尾：deinit 后残留的子模块仓库有未推送提交，不删除" || bad "deinit 残留仓库被删（rc=${r}）：$o"
# 子模块自己配置 showUntrackedFiles=no：草稿仍被发现，不删
st14 BE-17 17; subinit "$TMP/p14-BE-17"; git -C "$TMP/p14-BE-17/proto" config status.showUntrackedFiles no; echo x > "$TMP/p14-BE-17/proto/草稿.txt"
o=$(cd "$p14" && env PATH="$TMP/gh-empty:$PATH" bash scripts/lane/lane-done.sh BE-17 --merged 2>&1); r=$?
[ "$r" -ne 0 ] && [ "$(cat "$TMP/p14-BE-17/proto/草稿.txt" 2>/dev/null)" = x ] && ok "收尾：子模块配置隐藏未跟踪文件时仍不删除" || bad "子模块配置隐藏的草稿被删（rc=${r}）：$o"
# 子模块没有任何远端跟踪分支：不删
st14 BE-18 18; subinit "$TMP/p14-BE-18"; git -C "$TMP/p14-BE-18/proto" update-ref -d refs/remotes/origin/main; git -C "$TMP/p14-BE-18/proto" update-ref -d refs/remotes/origin/HEAD 2>/dev/null
o=$(cd "$p14" && env PATH="$TMP/gh-empty:$PATH" bash scripts/lane/lane-done.sh BE-18 --merged 2>&1); r=$?
[ "$r" -ne 0 ] && printf '%s' "$o" | grep -qF "子模块有没推送的提交或未提交改动" && [ -d "$TMP/p14-BE-18/proto" ] && ok "收尾：子模块没有远端跟踪分支时不删除" || bad "无远端引用仍删除（rc=${r}）：$o"
# 子模块只有 stash（工作区已干净）：不删
st14 BE-19 19; subinit "$TMP/p14-BE-19"; sm19="$TMP/p14-BE-19/proto"
echo 草稿 > "$sm19/a.txt" && git -C "$sm19" add a.txt && git -C "$sm19" stash -q && s19=$(git -C "$sm19" rev-parse refs/stash)
o=$(cd "$p14" && env PATH="$TMP/gh-empty:$PATH" bash scripts/lane/lane-done.sh BE-19 --merged 2>&1); r=$?
[ "$r" -ne 0 ] && printf '%s' "$o" | grep -qF "子模块有没推送的提交或未提交改动" && [ "$(git -C "$sm19" rev-parse refs/stash 2>/dev/null)" = "$s19" ] \
  && ok "收尾：子模块只有 stash 时不删除" || bad "子模块 stash 被删（rc=${r}）：$o"
# detached HEAD 上的提交切走后只剩 reflog：不删
st14 BE-20 20; subinit "$TMP/p14-BE-20"; sm20="$TMP/p14-BE-20/proto"
git -C "$sm20" commit -q --allow-empty -m 草稿 && s20=$(git -C "$sm20" rev-parse HEAD) && git -C "$sm20" checkout -q --detach origin/main
o=$(cd "$p14" && env PATH="$TMP/gh-empty:$PATH" bash scripts/lane/lane-done.sh BE-20 --merged 2>&1); r=$?
[ "$r" -ne 0 ] && printf '%s' "$o" | grep -qF "子模块有没推送的提交或未提交改动" && git -C "$sm20" cat-file -e "$s20" \
  && ok "收尾：子模块提交只剩 reflog 时不删除" || bad "只在 reflog 的提交被删（rc=${r}）：$o"
# 子模块仓库还挂着别的 linked worktree：不删
st14 BE-21 21; subinit "$TMP/p14-BE-21"; git -C "$TMP/p14-BE-21/proto" worktree add -q --detach "$TMP/p14-BE-21-外部" >/dev/null 2>&1
o=$(cd "$p14" && env PATH="$TMP/gh-empty:$PATH" bash scripts/lane/lane-done.sh BE-21 --merged 2>&1); r=$?
[ "$r" -ne 0 ] && printf '%s' "$o" | grep -qF "子模块有没推送的提交或未提交改动" && git -C "$TMP/p14-BE-21-外部" rev-parse HEAD >/dev/null 2>&1 \
  && ok "收尾：子模块仓库还有别的 worktree 时不删除" || bad "共用子模块仓库被删（rc=${r}）：$o"
# deinit 后的子模块工作区能进入但列不出内容：不当成空目录
st14 BE-22 22; subinit "$TMP/p14-BE-22"; git -C "$TMP/p14-BE-22" submodule deinit -q --all >/dev/null 2>&1 || bad "BE-22 deinit 失败"
chmod 111 "$TMP/p14-BE-22/proto"
if find "$TMP/p14-BE-22/proto" -mindepth 1 -maxdepth 1 >/dev/null 2>&1; then
  chmod 755 "$TMP/p14-BE-22/proto"; echo "ℹ️  跳过：当前用户仍能列出无读权限目录（特权环境）"; pass=$((pass+1))
else
o=$(cd "$p14" && env PATH="$TMP/gh-empty:$PATH" bash scripts/lane/lane-done.sh BE-22 --merged 2>&1); r=$?
chmod 755 "$TMP/p14-BE-22/proto"
[ "$r" -ne 0 ] && printf '%s' "$o" | grep -qF "子模块有没推送的提交或未提交改动" && [ -d "$TMP/p14-BE-22/proto" ] \
  && ok "收尾：子模块工作区列不出内容时不当成空、不删除" || bad "列目录失败被当成空（rc=${r}）：$o"
fi
# deinit 后有人往子模块目录放了文件：上层 status 看不到，仍不删除
st14 BE-23 23; subinit "$TMP/p14-BE-23"; git -C "$TMP/p14-BE-23" submodule deinit -q --all >/dev/null 2>&1 || bad "BE-23 deinit 失败"
echo 草稿 > "$TMP/p14-BE-23/proto/放错.txt"
o=$(cd "$p14" && env PATH="$TMP/gh-empty:$PATH" bash scripts/lane/lane-done.sh BE-23 --merged 2>&1); r=$?
[ "$r" -ne 0 ] && [ "$(cat "$TMP/p14-BE-23/proto/放错.txt" 2>/dev/null)" = 草稿 ] && ok "收尾：deinit 后子模块目录里的文件不被强删" || bad "deinit 后目录里的文件被删（rc=${r}）：$o"
# deinit 后在原路径放了独立克隆（HEAD 对齐、另有未推送分支）：不删
st14 BE-24 24; subinit "$TMP/p14-BE-24"; git -C "$TMP/p14-BE-24" submodule deinit -q --all >/dev/null 2>&1 || bad "BE-24 deinit 失败"
rmdir "$TMP/p14-BE-24/proto" && git clone -q "$sb" "$TMP/p14-BE-24/proto" && git -C "$TMP/p14-BE-24/proto" branch 私有 && git -C "$TMP/p14-BE-24/proto" checkout -q 私有 \
  && git -C "$TMP/p14-BE-24/proto" commit -q --allow-empty -m 草稿 && s24=$(git -C "$TMP/p14-BE-24/proto" rev-parse HEAD) && git -C "$TMP/p14-BE-24/proto" checkout -q --detach origin/main || bad "BE-24 搭建失败"
o=$(cd "$p14" && env PATH="$TMP/gh-empty:$PATH" bash scripts/lane/lane-done.sh BE-24 --merged 2>&1); r=$?
[ "$r" -ne 0 ] && [ "$(git -C "$TMP/p14-BE-24/proto" rev-parse 私有 2>/dev/null)" = "$s24" ] && ok "收尾：子模块路径是外来独立克隆时不删除" || bad "独立克隆被删（rc=${r}）：$o"
# deinit 后子模块目录里只有一个名为换行的文件：不当成空
st14 BE-25 25; subinit "$TMP/p14-BE-25"; git -C "$TMP/p14-BE-25" submodule deinit -q --all >/dev/null 2>&1 || bad "BE-25 deinit 失败"
nl25="$TMP/p14-BE-25/proto/$(printf '\n_')"; nl25=${nl25%_}; echo x > "$nl25"
o=$(cd "$p14" && env PATH="$TMP/gh-empty:$PATH" bash scripts/lane/lane-done.sh BE-25 --merged 2>&1); r=$?
[ "$r" -ne 0 ] && [ -f "$nl25" ] && ok "收尾：只有换行名文件的子模块目录不当成空" || bad "换行名文件被删（rc=${r}）：$o"

echo; echo "== 15. 三代理分工：后台派卡 lane-run.sh、@代理模型、Antigravity 审查 =="
p15="$TMP/p15"; init_repo "$p15"; "$PKG_DIR/install.sh" "$p15" >/dev/null
now15=$(date '+%Y-%m-%d %H:%M')
mk15() {  # <卡号> <泳道> <可改> [额外行…]
  local id="$1" ln="$2" pa="$3"; shift 3
  { echo "---"; echo "卡号: $id"; echo "标题: 试 $id"; echo "短名: t$(echo "$id" | tr 'A-Z' 'a-z' | tr -cd 'a-z0-9')"
    echo "泳道: $ln"; echo "状态: 就绪"; echo "状态时间: $now15"; echo "需求:"; echo "可改: $pa"
    echo "验收命令: echo ok"; echo "测试库: 否"; echo "估时: 1d"; for l in "$@"; do echo "$l"; done; echo "---"; } > "$p15/docs/任务卡/$id.md"
}
mk15 500-BE 后端 "server/a/*"
mk15 501-FE 前端 "web/a/*" "模型: gemini-4-neon-xhigh"
mk15 502-CT 契约 "api/a/*"
mk15 503-FE 前端 "web/b/*"
git -C "$p15" add -A && git -C "$p15" commit -q -m "chore: 三代理用例" --no-verify
l15() { (cd "$p15" && bash -c ". scripts/lane/lib.sh; $1" 2>&1); }
assert_eq "$(l15 'card_agent 500-BE')/$(l15 'card_agent 501-FE')/$(l15 'card_agent 502-CT')" "codex/antigravity/claude" "默认分工：后端 codex、前端 antigravity、契约 claude"
assert_eq "$(l15 'review_agent_for codex')/$(l15 'review_agent_for antigravity')/$(l15 'review_agent_for claude')" "antigravity/codex/codex" "默认审查矩阵：codex→antigravity、antigravity→codex、claude→codex"
assert_eq "$(l15 'card_model 501-FE antigravity')" "gemini-4-neon-xhigh" "模型：卡片「模型」优先"
assert_eq "$(l15 'card_model 503-FE antigravity')" "gemini-4-neon-high" "模型：卡片没写按 @代理模型"
assert_eq "$(l15 'card_model 500-BE codex')" "" "模型：@代理模型 没写的代理为空（用命令行默认）"
assert_eq "$(l15 'agent_bin antigravity')/$(l15 'agent_bin codex')" "agy/codex" "antigravity 的命令行是 agy"
for c in 500-BE 501-FE 502-CT 503-FE; do (cd "$p15" && bash scripts/lane/lane-new.sh "$c" --no-commit >/dev/null 2>&1) || bad "lane-new $c 失败"; done
# 假 codex / agy：记录参数，在工作目录写一个可改范围内的文件并提交；FAKE_BLOCK 写 BLOCKED.md，FAKE_NOOP 什么都不做
fb15="$TMP/fake-bin15"; mkdir -p "$fb15"; FAKE15_LOG="$TMP/fake15.log"; export FAKE15_LOG
cat > "$fb15/codex" <<'EOF'
#!/usr/bin/env bash
echo "codex $*" >> "$FAKE15_LOG"; d=.; while [ $# -gt 0 ]; do [ "$1" = -C ] && d="$2"; shift; done; cat > "$d/.prompt"
cd "$d" && mv .prompt .prompt-seen && echo .prompt-seen >> "$(git rev-parse --git-common-dir)/info/exclude"
[ -n "${FAKE_NOOP:-}" ] && exit 0
[ -n "${FAKE_BLOCK:-}" ] && { echo "需求不清" > BLOCKED.md; exit 0; }
[ -n "${FAKE_SWITCH:-}" ] && git checkout -q -b 别的分支
[ -n "${FAKE_AMEND:-}" ] && git commit -q --amend -m "改写" --no-verify --allow-empty
mkdir -p server/a && echo $$ >> server/a/x.txt && git add server/a/x.txt && git commit -q -m "feat: 假 codex" --no-verify
[ -n "${FAKE_BADPATH:-}" ] && { mkdir -p web/z && echo y > web/z/y.txt && git add web/z/y.txt && git commit -q -m "feat: 越界" --no-verify; }
[ -n "${FAKE_COMMITBLOCK:-}" ] && { echo 卡住 > BLOCKED.md && git add -f BLOCKED.md && git commit -q -m "wip" --no-verify && git rm -q BLOCKED.md && git commit -q -m "rm" --no-verify; }
[ -n "${FAKE_FAIL:-}" ] && exit 7
exit 0
EOF
cat > "$fb15/agy" <<'EOF'
#!/usr/bin/env bash
a=agy; skip=0; for x in "$@"; do if [ "$skip" = 1 ]; then a="$a <提示词>"; skip=0; continue; fi; [ "$x" = -p ] && skip=1; a="$a $x"; done; echo "$a" >> "$FAKE15_LOG"
case " $* " in *" --mode plan "*)
  [ -n "${FAKE_DENY:-}" ] && { echo "jetski: no output produced — a tool required the \"command\" permission"; exit 0; }
  printf '%s' "$2" > "$FAKE15_LOG.prompt"; echo "REVIEW_BY=antigravity"; exit 0;; esac
[ -n "${FAKE_BLOCK:-}" ] && { echo "要人定" > BLOCKED.md; exit 0; }
mkdir -p web/a && echo $$ >> web/a/x.txt && git add web/a/x.txt && git commit -q -m "feat: 假 agy" --no-verify
if [ -n "${FAKE_NOOUT:-}" ]; then echo 'jetski: no output produced — a tool required the "command" permission'; else echo "已完成并提交"; fi
exit 0
EOF
chmod +x "$fb15/codex" "$fb15/agy"
run15() { : > "$FAKE15_LOG"; (cd "$p15" && env PATH="$fb15:$PATH" "${@:2}" bash scripts/lane/lane-run.sh $1 2>&1); }
o=$(run15 "502-CT"); r=$?
[ "$r" = 5 ] && printf '%s' "$o" | grep -qF "总控在桌面版开会话" && ok "lane-run：claude 的卡退出码 5，提示用桌面版会话" || bad "claude 的卡处理不对（rc=${r}）：$o"
o=$(run15 "501-FE --dry-run"); r=$?
[ "$r" = 0 ] && printf '%s' "$o" | grep -qF -- "--model 'gemini-4-neon-xhigh'" && printf '%s' "$o" | grep -qF '"command(git add)","command(git commit)"' && [ ! -s "$FAKE15_LOG" ] \
  && ok "lane-run --dry-run：带卡片模型和 @后台放行，不真跑" || bad "dry-run 不对（rc=${r}）：$o"
o=$(run15 "500-BE"); r=$?
[ "$r" = 0 ] && printf '%s' "$o" | grep -qF "新提交 1 个" && printf '%s' "$o" | grep -qF "没有远端" && grep -q -- "--sandbox workspace-write" "$FAKE15_LOG" \
  && ok "lane-run：codex 在沙箱里做完提交，没有远端时只本地提交" || bad "codex 后台派卡失败（rc=${r}）：$o"
grep -q -- "--add-dir $(cd "$p15/.git" && pwd -P)" "$FAKE15_LOG" && ok "lane-run：把主仓库 .git 加进 codex 可写目录（worktree 才能提交）" || bad "codex 没拿到 .git 可写目录：$(cat "$FAKE15_LOG")"
o=$(run15 "501-FE --model gemini-4-neon-low"); r=$?
[ "$r" = 0 ] && grep -q -- "--mode accept-edits" "$FAKE15_LOG" && grep -q -- "--model gemini-4-neon-low" "$FAKE15_LOG" \
  && ok "lane-run：antigravity 用 accept-edits，--model 覆盖卡片模型" || bad "antigravity 后台派卡不对（rc=${r}）：$o"
o=$(run15 "503-FE" FAKE_BLOCK=1); r=$?
[ "$r" = 3 ] && printf '%s' "$o" | grep -qF "要人定" && ok "lane-run：代理写了 BLOCKED.md 退出码 3 并给出原因" || bad "BLOCKED 处理不对（rc=${r}）：$o"
o=$(run15 "503-FE"); r=$?
[ "$r" = 2 ] && printf '%s' "$o" | grep -qF "BLOCKED.md 还在" && ok "lane-run：BLOCKED.md 没处理不重跑" || bad "BLOCKED.md 残留时仍重跑（rc=${r}）：$o"
rm -f "$TMP/p15-503-FE/BLOCKED.md"
o=$(run15 "500-BE --note 修掉空指针"); r=$?
[ "$r" = 0 ] && grep -q "修掉空指针" "$TMP/p15-500-BE/.prompt-seen" 2>/dev/null && ok "lane-run --note：补充说明进了派工提示" || bad "--note 没进提示（rc=${r}）：$o"
o=$(run15 "500-BE" FAKE_NOOP=1); r=$?
[ "$r" = 4 ] && printf '%s' "$o" | grep -qF "没有新提交" && ok "lane-run：跑完没有新提交退出码 4" || bad "无提交处理不对（rc=${r}）：$o"
o=$(run15 "500-BE" FAKE_FAIL=1); r=$?
[ "$r" = 1 ] && printf '%s' "$o" | grep -qF "已有 1 个本地提交，不推送" && ok "lane-run：代理失败但已有提交时退出码 1、不推送" || bad "代理失败处理不对（rc=${r}）：$o"
b15=$(l15 'card_field 500-BE 分支'); h15=$(git -C "$TMP/p15-500-BE" rev-parse HEAD)
o=$(run15 "500-BE" FAKE_SWITCH=1); r=$?
[ "$r" = 1 ] && printf '%s' "$o" | grep -qF "切离了卡片分支" && ok "lane-run：代理切走分支时不推送" || bad "切分支没拦（rc=${r}）：$o"
git -C "$TMP/p15-500-BE" checkout -q "$b15" && git -C "$TMP/p15-500-BE" branch -q -D 别的分支
o=$(run15 "500-BE" FAKE_COMMITBLOCK=1); r=$?
[ "$r" = 3 ] && printf '%s' "$o" | grep -qF "分支历史里有 BLOCKED.md" && ok "lane-run：BLOCKED.md 进了提交历史时不推送" || bad "提交了 BLOCKED.md 没拦（rc=${r}）：$o"
o=$(run15 "500-BE"); r=$?
[ "$r" = 3 ] && ok "lane-run：上一轮提交过 BLOCKED.md，重跑时也拦下" || bad "重跑漏检历史里的 BLOCKED.md（rc=${r}）：$o"
git -C "$TMP/p15-500-BE" reset -q --hard "$h15"
o=$(run15 "500-BE" FAKE_AMEND=1); r=$?
[ "$r" = 1 ] && printf '%s' "$o" | grep -qF "改写了运行前的提交历史" && ok "lane-run：代理 --amend 改写已有提交时不推送" || bad "--amend 没拦（rc=${r}）：$o"
git -C "$TMP/p15-500-BE" reset -q --hard "$h15"
o=$(run15 "500-BE" FAKE_BADPATH=1); r=$?
[ "$r" = 1 ] && printf '%s' "$o" | grep -qF "lane-check 没过" && ok "lane-run：代理绕过钩子越界提交时，推送前的 lane-check 拦下" || bad "越界提交没拦（rc=${r}）：$o"
git -C "$TMP/p15-500-BE" reset -q --hard "$h15"
o=$(run15 "501-FE" FAKE_NOOUT=1); r=$?
[ "$r" = 1 ] && printf '%s' "$o" | grep -qF "agy 中途停了" && ok "lane-run：agy 命令被拒中止（退出码 0）时不推送半成品" || bad "agy 中止没拦（rc=${r}）：$o"
git -C "$TMP/p15-501-FE" reset -q --hard HEAD~1
# 有远端 + gh：推分支、开 PR
git init -q --bare "$TMP/p15-remote.git" && git -C "$p15" remote add origin "$TMP/p15-remote.git" && git -C "$p15" push -q origin main
cat > "$fb15/gh" <<'EOF'
#!/usr/bin/env bash
echo "gh $*" >> "$FAKE15_LOG"
case "$1 $2" in "repo view") exit 0;; "pr list") [ -f "$FAKE15_LOG.pr" ] && echo 42; exit 0;; "pr create") : > "$FAKE15_LOG.pr"; exit 0;; esac
EOF
chmod +x "$fb15/gh"
o=$(run15 "501-FE"); r=$?
b501=$(l15 'card_field 501-FE 分支')
[ "$r" = 0 ] && printf '%s' "$o" | grep -qF "已推送并开 PR #42" && git -C "$TMP/p15-remote.git" rev-parse -q --verify "refs/heads/$b501" >/dev/null && grep -q "pr create --head $b501 --base main" "$FAKE15_LOG" \
  && ok "lane-run：有远端时推分支并用 gh 开 PR" || bad "推送开 PR 不对（rc=${r}）：$o $(cat "$FAKE15_LOG")"
# 审查：codex 写的后端卡默认交给 antigravity，用 plan 模式只读审
git -C "$TMP/p15-500-BE" push -q origin "HEAD:refs/heads/$b15"
: > "$FAKE15_LOG"
o=$(cd "$p15" && env PATH="$fb15:$PATH" bash scripts/lane/lane-review.sh "$(l15 'card_field 500-BE 分支')" --engine auto 2>&1)
assert_contains "$o" "REVIEW_BY=antigravity" "lane-review：codex 写的卡自动派给 antigravity 审"
grep -q -- "--mode plan --sandbox" "$FAKE15_LOG" && ok "lane-review：antigravity 审查用 plan 模式加沙箱" || bad "antigravity 审查不是只读：$(cat "$FAKE15_LOG")"
grep -q -- "--model gemini-4-neon-high" "$FAKE15_LOG" && ! grep -q 'command(find)' "$FAKE15_LOG" && ok "lane-review：没指定 --model 时用 @代理模型，只读白名单不含 find" || bad "审查模型或白名单不对：$(cat "$FAKE15_LOG")"
grep -q "改动（相对" "$FAKE15_LOG.prompt" && grep -q "server/a/x.txt" "$FAKE15_LOG.prompt" && ok "lane-review：antigravity 提示词里附了改动全文" || bad "antigravity 提示词没附改动全文"
o=$(cd "$p15" && env PATH="$fb15:$PATH" FAKE_DENY=1 bash scripts/lane/lane-review.sh "$(l15 'card_field 500-BE 分支')" --engine auto 2>&1); r=$?
[ "$r" -ne 0 ] && printf '%s' "$o" | grep -qF "没有出结论" && ok "lane-review：antigravity 命令被拒没出结论时报失败，不当成审查通过" || bad "agy 没出结论却没报错（rc=${r}）：$o"

echo
echo "==============================="
echo "自测汇总：✅ 通过 $pass · ❌ 失败 $fail"
echo "==============================="
[ "$fail" -eq 0 ]
