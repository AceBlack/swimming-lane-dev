# Swimming Lane Dev · 多泳道协同开发标准 & 跨工具 AI Skill

> **一个人 + 多个异构 AI 编程会话（Antigravity / Claude Code / Codex / Gemini）** 并行开发同一个仓库的完整工程标准、隔离工具链与全局 Skill。
>
> 仓库本身既是 **独立可安装的 AI Skill**（含 `SKILL.md`），又是 **可一键植入任意新老项目的标准模板包**（`install.sh`）：规则落地成文档，边界由三层权限与 CI 强制执行，审查由异构模型独立完成。

---

## 核心功能

### 1. 全生命周期覆盖（需求 → 发布运维）
- 覆盖 **需求 PRD（G0）→ 架构与契约冻结（G1）→ 拆卡与总控调度 → 多泳道并行开发（G2）→ 异构模型审查（G3）→ 单卡/批次验收 → 发布与运维（G4）** 全流程。
- 按角色拆分 9 份规范文档（`标准/00~80.md`），配合 `lane-ctx.sh` 最小上下文包，每个会话只读与自己相关的那一份，避免上下文膨胀与 token 浪费。

### 默认轻装（决策 D13）
- 核心默认开：一卡一 worktree、越界拦截（pre-commit 为主、CI 保险、实时守卫）、异构审查、卡片唯一事实源、低风险自动合并（先 dry-run）。
- 可选（不是必做步骤）：看板文件、巡检 / 晨报、分段卡号、独立测试库；`@WIP` 和端口推导保留默认值（见 `标准/00-总览.md`）；无人值守暂缓（D12）。
- 总控是开发指挥（D14）：主动拆卡、分配代理和模型，让 Claude / Codex / Antigravity 多线并行（Codex / Antigravity 用 `lane-run.sh` 后台跑，Claude 开桌面版会话），跑完自动派审、自动退回修复；每次回复给现状加一个推荐的下一步，人只在批准方案、合并、待人定、异常时做决定（开场提示词见 `标准/30-总控.md` 第八节）。
- 后台跑要用到 `codex` 和 `agy` 命令：macOS 上它们分别在 `ChatGPT.app/Contents/Resources/codex-cli/bin/codex` 和 `Gemini.app/Contents/Helpers/agy`，链到 PATH 上的目录即可（如 `ln -s <路径> ~/.local/bin/`，并把 `~/.local/bin` 加进 `~/.zprofile` 的 PATH）。

### 2. 三层泳道隔离防线（不靠自觉，靠脚本与钩子）
- **① 契约与卡片边界**：一卡一文件（`docs/任务卡/<卡号>.md`），front matter 是看板、依赖图、关键路径与范围检查的唯一数据源；双向通配重叠校验防止并行卡互相覆盖。
- **② 实时会话守卫（Layer 2）**：`lane-new.sh` 自动写入 `.claude/settings.local.json`，禁用 `Edit` / `Write` 碰敏感文件与总控专属文件，并通过 `PreToolUse` 钩子 `lane-guard.sh` 在写文件当下实时校验卡片【可改】白名单与 `!只增` 迁移保护。
- **③ 提交钩子 + CI 兜底（Layer 3）**：`.githooks/pre-commit`（`--staged` 模式，不被 `.DS_Store` 等未跟踪文件误拦）与 `.github/workflows/lane-check.yml` 强制拦截越界改动、敏感密钥与已合入迁移修改。

### 3. 跨模型只读审查编排 & 大节点自动提示
- **核心原则：绝不用写代码的同一个模型审自己的代码**（如 Claude 写 → Codex/Antigravity/Gemini 审；Antigravity 写 → Codex/Claude 审）。
- **`lane-review.sh` 三通道自动衔接**：
  - **Agent HUD MCP 跨客户端派发**：`list_sessions` 找可达的常驻异构会话（Codex / Claude / Antigravity / DeepSeek / Kimi），`send_message` 发审查提示词（写明只读 worktree 的绝对路径）并回收结论；新 worktree 一般不在 HUD 可开会话的文件夹里，所以不靠 `start_session` 新开（决策 D12）。
  - **本机异构 CLI 一键执行**：`lane-review.sh <PR|分支> --engine auto [--post]` 自动避开当前开发代理调用异构 CLI（`codex` / `agy` / `claude` / `gemini`）。
  - **人工会话兜底**：`--engine print` 输出只读 worktree 路径与最小审查提示词。
- **大节点审查**：G2 单卡送审按 `@自动派发`（默认 G2）直接派异构审查；`@自动审查提示`（默认 G0 G1 G4）在 PRD 定稿、架构/契约冻结、批次发布前，或同一问题连修 2 轮未果时，Skill 自动提示是否立即指派异构模型独立审查。

### 4. 一键接入、多技术栈预设与安全升级
- **多技术栈预设**：内置 `split`（前后端分离）、`fullstack`（Next.js / Nuxt / Prisma 全栈单仓）、`backend`（Go / Python / Rust / Java 服务与 CLI）三套 `.lanes` 预设。
- **新项目 & 存量项目双路径**：保护已有 Husky / lefthook `core.hooksPath` 不静默覆盖；支持 `@总控提交策略 auto|manual` 适配 GitHub 分支保护；支持无 `gh` / 非 GitHub 仓库直接按分支名审查与验收。
- **可重复升级**：`install.sh <仓库> --upgrade` 仅刷新 `scripts/lane/`、`.githooks/pre-commit`、CI 与 `docs/流程/`，不覆盖 `.lanes`、`CLAUDE.md`、看板与业务卡片；项目改过 `lane-check.yml` 的 `runs-on`（如自托管 runner）时保留项目的那一行。
- **零冲突资源推导**：端口号（含 `BE-03a`/`BE-03b` 拆卡偏移）、测试库名、worktree 路径均由卡号自动推导，不撞端口、不撞库。

---

## 安装方法

### 方式一：安装为全局 AI Skill（推荐，Antigravity / Claude Code / Codex 通用）

克隆仓库到本地并软链到对应工具的全局 `skills` 目录（后续 `git pull` 即自动更新 Skill 与标准包）：

```bash
# 1. 克隆标准包仓库
git clone https://github.com/AceBlack/swimming-lane-dev.git ~/AIStudio/SwimmingLaneDev

# 2. 注册为 Antigravity / Codex 全局 Skill
mkdir -p ~/.agents/skills
ln -sfn ~/AIStudio/SwimmingLaneDev ~/.agents/skills/swimming-lane-dev

# 3. （可选）同时注册为 Claude Code 全局 Skill
mkdir -p ~/.claude/skills
ln -sfn ~/AIStudio/SwimmingLaneDev ~/.claude/skills/swimming-lane-dev
```

新开一个 Antigravity / Claude Code / Codex 会话后即可直接自然语言调用：
- **接入新/老项目**：「帮当前项目接入多泳道开发标准」（Skill 会自动探测技术栈、选预设、运行 `install.sh`、初始化 `.lanes` 与项目地图）
- **升级已有项目**：「升级当前仓库的多泳道脚本和流程文档」
- **总控派卡**：「看一下泳道健康度，按拉动顺序派下一张卡」（或用第八节的开场提示词存成 `/zk`，直接输入 `/zk`）
- **跨模型审查**：「指派 Codex 审查这个 PR / 分支」或「让 Claude 审一下当前的改动」

> 仅需在单个项目内共享 Skill 时，也可以直接克隆或复制到该项目的 `.agents/skills/swimming-lane-dev/`。

---

### 方式二：命令行直接接入 / 升级任意仓库

不依赖 Skill，也可以直接运行 `install.sh` 植入任何 Git 仓库：

```bash
# 预览接入（不写入文件）
~/AIStudio/SwimmingLaneDev/install.sh <目标仓库> --preset split --agent both --dry-run

# 正式接入（支持 --preset split|fullstack|backend、--agent claude|agents|both、--labels）
~/AIStudio/SwimmingLaneDev/install.sh <目标仓库> --preset split --agent both --labels

# 后续升级脚本与流程文档（不覆盖 .lanes、看板与业务卡片）
~/AIStudio/SwimmingLaneDev/install.sh <目标仓库> --upgrade
```

接入后的 4 步启动：
1. 按项目真实目录核对 `.lanes`（泳道路径、迁移路径、`@默认开发代理` / `@默认审查代理`、`@总控提交策略`）。
2. **先提交接入基线**（必须在建第一个 worktree 之前提交，首次接入 `lane-check` 会自动放行）：
   ```bash
   git add -A && git commit -m "chore: 接入多泳道协同标准"
   ```
3. 在主目录 `main` 开总控会话：
   - 新项目：说「按 `docs/流程/30-总控.md` 第二节启动项目」
   - 已有项目：说「按 `docs/流程/30-总控.md` 第二节B 接入存量项目」
4. GitHub 上将 `lane · 泳道隔离` 设为分支保护的必过检查（非 GitHub 仓库可跳过）。

---

## 日常常用命令速查

| 脚本 | 适用角色 | 作用 |
|---|---|---|
| `scripts/lane/lane-health.sh [--summary]` | 总控 | 巡检主目录、worktree、PR、卡片停留、待人定/补漏、测试库；`--summary` 只列红黄项和总体 |
| `scripts/lane/lane-board.sh --write` | 总控 / CI | 从任务卡 front matter 自动生成看板、依赖图、关键路径并校验一致性 |
| `scripts/lane/lane-new.sh <卡号>` | 总控 | 校验 DoR / 依赖 / 范围不重叠 → 建 worktree & 分支 → 写 `.lane` 与实时守卫 → 改状态 |
| `scripts/lane/lane-new.sh <卡号> --here` | 总控 | 接管桌面应用自动创建的 worktree |
| `scripts/lane/lane-ctx.sh [卡号]` | 泳道会话 | 开工一键输出最小派工上下文包（边界、卡片、需求原文、前置交接） |
| `scripts/lane/lane-check.sh [--staged]` | 会话 / 钩子 / CI | 泳道隔离、敏感文件、只增迁移与交接归属检查 |
| `scripts/lane/lane-review.sh <PR\|分支>` | 总控 / Skill | 跨模型只读审查派发器（支持 `--engine auto\|codex\|claude\|gemini\|print`、`--prompt-only`、`--post`） |
| `scripts/lane/lane-status.sh <卡号> <状态>` | 总控 | 更新任务卡状态与字段 |
| `scripts/lane/lane-patrol.sh [--apply]` | 总控（可选；人在场手动，定时任务暂缓，D12） | 巡检：按拉动顺序列出下一步，`--apply` 时自动合并与开工 |
| `scripts/lane/lane-report.sh [--post]` | 总控（可选；人在场手动，定时任务暂缓，D12） | 晨报，可发到「总控日报」Issue |
| `scripts/lane/lane-cost.sh [--since]` | 总控 | 按卡片「成本」汇总单卡成本（按代理 / 泳道 / 流程） |
| `scripts/lane/lane-merge.sh <卡号>` | 总控 | 低风险卡自动合并：硬条件全满足才合并，`@自动合并` 控制 off / dry-run / on |
| `scripts/lane/lane-done.sh <卡号>` | 总控 | PR 合并后清理开发/审查/验收 worktree、分支与测试库，解锁下游卡 |

---

## 目录结构

```text
SKILL.md                        跨工具 Skill 入口（Antigravity / Claude Code / Codex）
install.sh                      一键安装 / 升级脚本（--preset / --agent / --upgrade / --dry-run / --labels）
test.sh                         端到端自测套件（49 项回归用例，仅依赖 bash + git）
presets/                        多技术栈 .lanes 预设（fullstack.lanes / backend.lanes）
标准/                            → 安装到目标仓库 docs/流程/
  00-总览.md                    原则、全流程与门禁（G0~G4）、泳道、命名、三层权限
  10-需求.md                    需求泳道：PRD 写法、REQ/AC 编号、G0
  20-拆分.md                    架构 → 契约 → 拆卡、DoR、热点文件约定、G1
  30-总控.md                    绿地启动、存量接入、派卡节奏、授权包、自动合并、跨模型审查、会话管理
  35-无人值守.md                夜间巡检与晨报（暂缓，见 docs/plan.md D12）
  40-开发.md                    开发泳道：开工、TDD、DoD、修复、止损
  50-审查.md                    审查清单、结论分级、只读管道输出格式
  60-验收.md                    单卡 / 批次验收、证据留存、G4
  70-发布运维.md                环境、发布、回滚、热修复、复盘、监控
  80-健康度与成本.md            健康度信号、度量调参、token 成本控制
template/                       → 安装到目标仓库根目录
  .lanes                        前后端分离默认规则与配置
  CLAUDE.lanes.md               追加进 CLAUDE.md / AGENTS.md 的精简铁律与项目地图片段
  .githooks/pre-commit          提交前执行 lane-check.sh --staged
  .github/workflows/lane-check.yml   CI：泳道隔离 + 任务卡一致性
  .github/pull_request_template.md
  .github/ISSUE_TEMPLATE/       待人定、补漏 Issue 模板
  scripts/lane/                 全套工具脚本（lane-new/ctx/guard/check/review/status/board/health/done + lib）
  docs/                         PRD、任务卡、交接记录、ADR、发布单模板与看板
archive/v1/                     v1 单文件版归档对照
```

---

## 依赖与自测

- **运行依赖**：`bash`（兼容 macOS 自带 bash 3.2）、`git ≥ 2.29`（只读评估用到 `fetch --no-write-fetch-head`）；`gh` 可选（无 GitHub 时自动降级，支持按分支名审查/验收）；`lane-guard.sh` 优先使用 `python3` / `jq` 解析钩子 JSON；测试库功能可选 `mysql` / `psql`。
- **运行自测**：修改标准包脚本后运行 `./test.sh` 验证完整生命周期回归。
