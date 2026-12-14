---
name: swimming-lane-dev
description: >-
  Install, upgrade, and orchestrate the Multi-Lane Parallel Development Standard (多泳道协同开发标准)
  for single-developer + multi-AI-agent workflows across Antigravity, Claude Code, Codex, and Gemini.
  Use this skill when the user asks to adopt or upgrade swimming-lane development in a repo,
  act as orchestrator (总控) to split cards, dispatch worktrees, check health/board, clean up merged cards,
  or dispatch cross-model read-only reviews (e.g., Antigravity assigning Codex/Claude to review, or
  Claude assigning Codex/Gemini to review) and milestone review prompts (G0/G1/G2/G4).
---

# 多泳道协同开发标准（Swimming Lane Dev）

本 Skill 是多泳道开发标准包的轻量编排入口：**只负责路由、接入/升级自动化、跨模型审查派发与大节点提醒**；具体的角色规范与门禁细则遵循「渐进式披露」，仅在进入对应角色时按需读取目标仓库的 `docs/流程/XX.md`（或本 Skill 目录下的 `./标准/XX.md`）。

## 一、意图路由

根据用户意图与当前工作目录（是否有 `.lane` 文件）立即选择分支，**不要通读全部文档**：

| 场景 / 意图 | 动作 | 按需读取 |
|---|---|---|
| **接入新/老项目**（"接入泳道标准"） | 执行第二节「一键接入」 | `./install.sh` |
| **升级已有项目**（"升级泳道脚本/文档"） | 运行 `./install.sh <仓库> --upgrade` | `./install.sh` |
| **有 `.lane` 的开发/审查/验收会话** | 先运行 `bash scripts/lane/lane-ctx.sh`，只读它列出的范围与规范 | `docs/流程/40-开发.md` 或 `50`/`60` |
| **总控指挥：拆卡 / 分配 / 多线派发 / 派审 / 合并 / 待人定**（主目录 `main`，D14） | 先跑 `lane-health.sh --summary`、读最近一份总控交接；主动给拆卡与分配方案，人批准后 `lane-new.sh` 开工，Codex / Antigravity 的卡用后台任务 `lane-run.sh <卡>` 同时跑，Claude 的卡开桌面版会话；跑完后台 `lane-review.sh --engine auto` 派审，🔴 退回原代理（后台卡 `lane-run.sh --note`，Claude 卡发回原会话）；每次回复给现状加一个推荐的下一步；只在批准方案、合并、待人定、异常时停下等人；交接只在换会话或收工时写 | `docs/流程/30-总控.md` |
| **夜间巡检 / 晨报 / 无人值守**（定时任务；**暂缓**，见决策 D12，人提出时先说明） | `lane-patrol.sh --apply`；晨报 `lane-report.sh --post`；遵守夜间铁律 | `docs/流程/35-无人值守.md` |
| **写 PRD / 架构拆卡** | 按对应阶段建卡或执行 | `docs/流程/10-需求.md` / `20-拆分.md` |
| **跨模型审查**（"让 Codex/Claude 审一下"或到达门禁） | 执行第三节「跨模型审查编排」 | `docs/流程/50-审查.md` |
| **发布 / 运维 / 热修复** | 按发布单与回滚规范执行 | `docs/流程/70-发布运维.md` |

---

## 二、一键接入与升级（新项目 & 存量项目通用）

当用户要求给某个仓库接入多泳道标准时，按以下步骤自动化完成：

1. **探测仓库结构**：检查目标目录是否为 git 仓库，并观察目录布局与技术栈：
   - 存在 `server/` + `web/`（或前后端分目录）→ `--preset split`
   - Next.js / Nuxt / SvelteKit / Prisma 等单仓全栈（`src/app/`、`src/components/`）→ `--preset fullstack`
   - 纯后端 / CLI / 类库（`cmd/`、`internal/`、`src/`、`tests/`）→ `--preset backend`
   - 团队或个人同时用 Antigravity / Codex + Claude Code → `--agent both`（同时写入 `CLAUDE.md` 与 `AGENTS.md`）
2. **先预览再安装**（`PKG` 为本 `SKILL.md` 所在目录）：
   ```bash
   "$PKG/install.sh" <目标仓库> --preset <split|fullstack|backend> --agent both --dry-run
   "$PKG/install.sh" <目标仓库> --preset <split|fullstack|backend> --agent both [--labels]
   ```
   - 若输出提示已有 `core.hooksPath`（如 `.husky`），不要覆盖它，按提示将 `bash scripts/lane/lane-check.sh --staged || exit 1` 追加到原 `pre-commit`。
3. **贴合项目自动初始化**：
   - 根据仓库真实目录调整 `.lanes` 的泳道路径、`!只增` 迁移路径、`@泳道代理`（每条泳道由哪个 AI 写）、`@审查矩阵`、`@总控提交策略`（仓库开分支保护且不能直推 `main` 时设为 `manual`）。
   - 若是**存量项目**，扫描模块与构建/测试命令填入 `CLAUDE.md`（和 `AGENTS.md`）的「项目地图」。
4. **验证并提示提交基线**：
   - 确认 `bash scripts/lane/lane-board.sh --check` 通过。
   - 提醒用户（或在获得确认后）**先提交接入基线**，再启动第一个 worktree。
5. **后续升级**：运行 `"$PKG/install.sh" <目标仓库> --upgrade`，仅更新 `scripts/lane/`、`.githooks/pre-commit`、`.github/workflows/lane-check.yml` 和 `docs/流程/`，不覆盖 `.lanes`、看板与业务文档。

---

## 三、跨模型只读审查编排（核心能力）

**铁律：绝不用写代码的同一个模型审自己的代码。**
- 写代码的代理 = 卡片 `代理:`，留空按 `.lanes` 的 `@泳道代理`（默认后端 → Codex，前端 / 测试 / 文档 → Antigravity，需求 / 架构 / 契约 / 运维 → Claude）。
- 审查方 = `.lanes` 的 `@审查矩阵` 查表（默认 Claude → Codex，Codex → Antigravity，Antigravity → Codex），脚本保证结果不等于写代码的代理。
- 派卡时 `lane-new.sh` 会提示由哪个代理写、怎么开工（Codex / Antigravity → `lane-run.sh` 后台跑；Claude → 桌面版会话）；审查优先后台跑 `lane-review.sh <分支> --engine auto`（本机有 `codex` / `agy` / `claude` 命令时直接跑完），派不出去再走下面的通道。

### 派发步骤（三条通道自动衔接）

1. **准备只读审查 worktree 与最小上下文**：
   ```bash
   # 先确认目标（PR 号或分支名），生成只读 worktree；一次输出里给出「建议审查代理」、只读 worktree 路径、「审查的提交」，分隔线后是审查提示词
   bash scripts/lane/lane-review.sh <PR号|分支名> --engine print
   ```
   - 派发时只转发分隔线（`----`）之后的提示词正文；建议审查代理、路径、提交号从分隔线之前读。只要正文时可用 `--prompt-only`（仅输出正文：含只读路径和提交号，不含建议审查代理）。
   - 该命令只包含三样输入（diff 指引、契约段落、卡片 AC 与需求原文）以及 `50-审查.md` 输出格式，不夹带开发过程对话。
   - 若需要审查非 PR 的大节点产物（如 `G0` PRD、`G1` 架构/契约、`G4` 发布单），直接把对应文件路径与门禁清单组装为只读审查提示词。

2. **选择派发通道（按优先级）**：
   - **通道 A：Agent HUD MCP 跨客户端直接指派（优先，适合 Antigravity ↔ Codex ↔ Claude Code ↔ DeepSeek/Kimi）**
     1. 检查当前环境是否具备 `agent-hud` MCP 工具（`list_sessions` / `send_message`）。目标 `client` 取 `lane-review.sh` 输出的「建议审查代理」（按 `@审查矩阵` 查表，已避开写代码的代理）。
     2. **优先发给常驻会话**：`list_sessions` 找该客户端一个可达的常驻会话，`send_message(to=<会话>, text=<审查提示词>, require_reply=true)`；`text` 开头写明审查 worktree 的绝对路径，并强调 `请只读检查 worktree <wt>，严禁修改任何文件`。常驻会话按绝对路径读文件，不需要在新目录开会话（决策 D12）。
     3. 没有可达的常驻会话时，才用 `start_session`：`folder` 必须已在该客户端的 `startFolders` 里（新 worktree 通常不在，会被拒）；可以退到项目主目录，但主目录也必须在该客户端的 `startFolders` 里，并同样写明只读路径。都不在就直接报告人。
     4. 仍然派不出去，或对方回复读不到文件：报告人，由人在场处理（开会话、点信任），不要绕路。
     5. 收到审查回复后，把结论写回卡片：`lane-status.sh <卡> <新状态> "审查结论=<审查代理> 🔴<n> 🟡<n> @<审查的提交>" --commit`（每轮单独提交）（提交 SHA 取 `lane-review.sh` 输出的「审查的提交」）。有 🔴 则状态为 `修复中`，退回开发会话；无 🔴 则推进至 `待验收` 或 `待合并`，再运行 `lane-merge.sh <卡>`：低风险且硬条件全满足会自动合并，否则请人说「合并 <卡号>」，人说了由总控核对 CI 后执行 `gh pr merge` 并收尾（`30-总控.md` 第三节）。若是 GitHub PR 且用户同意，代发 PR 评论。
   - **通道 B：本机异构 CLI 直接执行**
     ```bash
     # LANE_CURRENT_AGENT 设为当前自身（如 antigravity / claude / codex），脚本会自动避开它选异构 CLI
     LANE_CURRENT_AGENT=<当前代理> bash scripts/lane/lane-review.sh <PR号|分支名> --engine auto [--model <模型>] [--post]
     ```
   - **通道 C：人工会话兜底**（既无 Agent HUD 也无异构 CLI）
     - 运行 `bash scripts/lane/lane-review.sh <PR号|分支名> --engine print`，将只读 worktree 路径与提示词呈现给用户，由用户在另一模型会话中粘贴执行。

---

## 四、大节点自动提示触发（Auto-Checkpoints）

在以下关键节点完成并准备推进下一步时：属于 `.lanes` 的 `@自动派发`（默认 `G2`）的，**直接派发异构审查、不再询问**（授权包，见 `docs/流程/30-总控.md`）；属于 `@自动审查提示`（默认 `G0 G1 G4`）的，**主动停下来提示用户**，询问是否立即派发（不要未经确认静默消耗外部客户端额度；若用户已明确授权本轮自动派发，则直接执行）：

| 触发节点 | 时机 | 建议审查重点 |
|---|---|---|
| **G0 · PRD 定稿前** | `REQ-*` 写完自查通过，准备批准前 | 异常与边界遗漏、不可判定 AC、范围隐含冲突 |
| **G1 · 架构 / 契约冻结前** | `ARC-01` 或 `CT-01` 完成，准备大规模并行前 | 目录泳道切分、热点文件、接口字段/错误码/幂等性 |
| **G2 · 单卡送审** | 开发完成 + 验收命令绿 + `lane-check` 通过 + 交接已写 | 按 `50-审查.md` 八项清单逐条核对 diff / 契约 / AC |
| **G4 · 批次发布前** | 里程碑所有卡已合并，发布单准备完毕 | 跨卡集成风险、数据库迁移兼容性、回滚方案可操作性 |
| **止损触发** | 同一问题连续修复 2 轮仍未通过 | 换异构模型给出第三视角根因诊断，判断是否拆卡或改契约 |

标准提示话术模板：
> 已到达门禁 **\<节点>**（\<卡号/产物>）。按多泳道「审查换模型」规则，建议指派 **\<异构模型/客户端>** 做一次独立只读审查。需要我现在直接派发吗？（可选：立即派发默认审查代理 / 指定其他模型 / 本次跳过）

---

## 五、标准包验证与参考

- 修改本标准包脚本后，运行 `./test.sh` 验证全流程回归（覆盖安装、升级、守卫、隔离、看板、跨模型审查、收尾）。
- 详细角色规范按需查阅（不要一次性全读）：
  - [总览与原则](./标准/00-总览.md) · [需求 PRD](./标准/10-需求.md) · [架构与拆卡](./标准/20-拆分.md)
  - [总控调度](./标准/30-总控.md) · [无人值守](./标准/35-无人值守.md) · [开发泳道](./标准/40-开发.md) · [审查泳道](./标准/50-审查.md)
  - [验收泳道](./标准/60-验收.md) · [发布运维](./标准/70-发布运维.md) · [健康度与成本](./标准/80-健康度与成本.md)
