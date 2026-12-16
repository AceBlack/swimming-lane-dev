# 待办与待验证

## 待验证（需人在真实环境操作）
- [x] T1 信任继承：在 `Wis-property` 主目录开会话并信任（当前为未信任），再 `lane-new.sh` 新建一张卡，看新 worktree 是否还弹信任框。
  - 结论（2026-12-12，桌面端）：**不通过**，主目录与新 worktree 都弹信任框，信任不继承。缓解：总控用 start_session 开 263～267 五个会话未被卡；待确认夜间经 Agent HUD 派发是否会卡在信任框。
  - 仍弹 → 评估把 `@worktree` 改为 `.claude/worktrees/{卡号}`（需 .gitignore，并确认构建/测试工具不扫嵌套 worktree）。
  - **调研结论（2026-12-12；裁决 2026-12-13：暂缓，见 plan.md D12，下面两节留作重启时的起点）**：无人值守开会话的阻碍在**桌面端与 Agent HUD**，不在 Claude Code CLI。推荐夜间改用 CLI 后台会话 `claude --bg`，`@worktree` 保持同级不变。
    - 有两套信任检查，判断方式不同：
      - CLI（`claude` / `--bg`）：官方文档（permissions「project allow rules and workspace trust」）写明，git 仓库内按**仓库根**记录信任，worktree 用**主检出的根**；存在 `~/.claude.json` 的 `projects["<路径>"].hasTrustDialogAccepted`；`-p` 不检查信任；`--bg` 未信任时报 `Workspace not trusted` 退出。没有预信任的命令行参数或环境变量，文档给的办法是直接写这个字段。仓库外的目录：信任覆盖其子目录，但不覆盖嵌套的 git 仓库。
      - 桌面端 Code 标签页：在选择工作目录时自己弹框（官方文档没写）。从 `~/.claude.json` 看，它给每个 worktree 单独记了 `Wis-property-225…268: true`；上级 `Property`、主检出 `Wis-property` 早已为 true，268 照样弹框。由此推断：桌面端按 worktree 自己的路径判断，不回溯上级目录，也不认主检出。桌面端查表函数 `app.asar` 只做精确键匹配；键怎么归一化在编译后的字节码里，看不到。
    - 实测 1：临时目录 + 隔离的 `CLAUDE_CONFIG_DIR`，CLI 2.1.345，用 expect 驱动。未信任的 repo 弹框；接受后 `repo/sub`、嵌套的 `repo/.claude/worktrees/c1`、**同级的 `repo-c2`** 都不弹框；非 git 目录 `plain/child` 弹框。`claude --bg` 在 `repo-c2` 直接起来，在 `plain/child` 报 `Workspace not trusted`。
    - 实测 2（真实配置）：在标准包建临时同级 worktree `SwimmingLaneDev-bgprobe`，运行 `claude --bg -n bg-trust-probe "…"`。**没弹信任框**，直接走到调用模型那一步；`~/.claude.json` 没有为它新增记录，说明信任沿用了主检出。卡在 `Not logged in · Please run /login`：桌面端会话的凭据由桌面端注入，独立 CLI 要单独登录一次。探针会话、worktree、分支已清理。
    - Agent HUD：`startFolders.claude` 取自桌面端的「最近文件夹」（268 被人手动开过后已自动出现），再加上 HUD 设置里的 `agentStartFolders` 列表（当前为空）。工具说明只说"列在设置里的文件夹"，没看到支持上级目录或通配；而且新 worktree 在 HUD 里排在桌面端信任框之前被拦。所以走 HUD，每张新卡都要人点一次。
    - 桌面端自己的 `start_session`（带 `cwd`）能开同级 worktree：12-11 的 247、248，12-13 03:04 的 263～267 都成功，没被信任框卡住。但它**在自动事件、其他会话消息触发的回合里一律拒绝**（12-13 02:31 开 263～267 被拒，原文 "Start sessions only on the user's own words"）；改成提案卡又**不能带文件夹**。所以夜间巡检用不了，只适合人在场时由总控派。
    - `.claude/worktrees/{卡号}` 方案：对 CLI 多余，同级本来就能继承。对桌面端和 HUD 不能确认有效：桌面端判断方式未知，HUD 白名单仍要逐个加。构建工具方面风险小：物业的 Maven 根在 `server/`，Vite / Playwright 根在 `web/`，都不会扫到仓库根下的 `.claude/worktrees/`。但主目录里的全仓 grep、IDE 索引会看到重复代码，`git clean -x` 等操作也要多留神。不推荐为此迁移。
    - 推荐方案（待裁决）：
      1. 夜间「已开工」且无会话的卡，由总控在主目录用 Bash 运行 `cd <卡 worktree> && claude --bg -n "<卡标题>" --permission-mode auto "开工"`，代替 HUD `start_session`；HUD 派审到 Codex（`folder=""`）不变。
      2. 一次性准备（需人）：装独立的 `claude` CLI 并登录（`claude /login` 或 `claude setup-token`）。桌面端自带的 CLI 路径带版本号和哈希，不能写进脚本。确认物业主检出在 `~/.claude.json` 中为已信任（现在已是 true）。
      3. 上线前还要人在真实环境验一项：登录后的 `--bg` 会话能否被 HUD `list_sessions` 看到并且可达（HUD 插件是用户级的，理论上会加载），`send_message`「退修」能否送达；auto mode 在 `--bg` 下是否生效（隔离环境里显示 `auto mode on`）。
    - 改动面（裁决后再做）：`template/.lanes` 的 `@worktree` 不改；`lane-new.sh` 第 251 行的派发提示加一行 `claude --bg` 写法（或新增 `--start` 选项，直接后台起会话）；`lane-health.sh` 可加两项检查：主检出已信任（读 `~/.claude.json`）、`claude` CLI 在 PATH 上且已登录；`标准/35-无人值守.md` 第 25 行前提改为「CLI 已登录、主检出已信任」，第 56 行「不存在 → 经 HUD start_session」改为 `claude --bg`；物业仓库无需改动。
  - **固定槽位实测（2026-12-13，物业 `Wis-property-lane1`，detached 在 origin/main；未建分支、未提交，测完已删）**：
    - 结论：槽位路径固定后，**Codex 经 HUD 派进槽位能用**，删了重建和原地换提交两个变体都通过。**Claude 经 HUD 派发被一个与槽位无关的问题挡住**：HUD 派出去的 Claude 会话都报 `Not logged in`，往老文件夹派也一样。固定槽位解决了白名单和信任问题，解决不了这个。
    - ① 首次：人在桌面端开了一次 lane1 会话（`只回复收到`），在 Codex 里建了 lane1 项目。
      - Claude：`~/.claude.json` **没有**记下 lane1（人是否看到信任框未问到）。
      - **HUD 和桌面端「最近文件夹」只看没归档的会话**：人归档那个会话后，lane1 同时从 HUD `startFolders.claude` 和桌面端 `list_start_targets` 里消失；恢复归档后立即回来。268、accept-277 留在列表里，也是因为它们有没归档的会话。
      - Codex：`~/.codex/config.toml` 写入 `[projects."…/Wis-property-lane1"] trust_level = "trusted"`，`state_5.sqlite` 的 projects 表和 project_roots 表也有记录，lane1 进了 HUD 的 `startFolders.codex`。人做这一步之前，HUD 派 Codex 进 lane1 被拒："不是这个客户端在这台电脑上用过的文件夹"。
    - ② 变体 A「删了重建」：`git worktree remove` 之后，lane1 同时从 HUD 的 Claude、Codex 两个列表消失（HUD 会过滤掉不存在的目录），会话条目还在；Codex 的信任记录还在。原路径 `worktree add --detach` 重建后，HUD 列表马上恢复。
      - HUD `start_session(client=codex)` 送达，回复「收到」。
      - HUD `start_session(client=claude)` 送达，桌面端有会话记录，进程跑到了调用模型那一步，没被信任框卡住。但会话记录显示入口为 `cli`、`credential: none`，回复 `Not logged in · Please run /login`。
    - ③ 变体 B「留着换提交」：lane1 原地 `git switch --detach origin/main~3`，结果与 A 相同：Codex 回复「收到」，Claude 报 `Not logged in`。
      - 对照：HUD 派 Claude 到标准包主目录（老文件夹）也是入口 `cli`、`credential: none`、`Not logged in`。人手动开的会话（268、accept-277、lane1 首次那个）都是入口 `claude-desktop`、`credential: login`。按桌面端的会话记录，这是 HUD 第一次派 Claude 开发会话（以前开发会话都走桌面端自己的 `start_session`），所以 HUD 派 Claude 一直有这个问题，只是之前没触发。
    - ④ Codex：信任按路径记在 `config.toml`，首次要人在 Codex 里建一次项目；之后 HUD 派发不用人，删了重建也不用人。权限默认 `auto`，测试中没有确认提示。
    - ⑤ 记忆和会话记录：
      - Claude 自动记忆**本来就所有 worktree 共用**主检出的 `~/.claude/projects/-Users-apex-AiStudio-Property-Wis-property/memory`（263、268 的会话记录都读写这个路径），跟用不用槽位无关，不用为换卡清理。
      - 会话记录按路径存（`~/.claude/projects/<路径编码>/`），同一个槽位换卡后，前后几张卡的会话记录都落进同一个目录。HUD `list_sessions` 的 project 字段是槽位路径，35-无人值守第 47 行「按 worktree 找各卡的会话」会认错卡，要改成按标题里的卡号找；旧卡会话在 `lane-done` 时由人归档或标记。
      - Codex 的会话记录按日期存在 `~/.codex/sessions`，按 cwd 关联，问题一样。
    - 变体推荐：**A（删了重建）**。
      - 现有 `lane-done.sh` 的安全删除（包括子模块核对）可以直接复用；重建出来的目录是干净的，不会带上一张卡的构建产物和 `.lane`；HUD 列表和 Codex 信任都不受影响。
      - B 要额外清理：`server/**/target`、`.flattened-pom.xml`、`server/logs`（`web/node_modules` 1.1G 可以留着复用）。`.lane`、`.claude/settings.local.json` 记的是本卡的可改范围、端口、测试库、代理，换卡必须重写，`lane-new.sh --here` 能写。B 的风险是上一张卡的忽略文件和未跟踪文件留下来，污染下一张卡，而且 `git switch` 遇到冲突会停。
      - A 唯一的前提：槽位里得一直有一个没归档的 Claude 会话，否则 lane1 会掉出 HUD 列表。
    - 改动面（裁决后再做；前提是 HUD 派 Claude 的登录问题先解决，或开发会话改用 `claude --bg`）：
      - `@worktree`：占位符从 `{卡号}` 改为 `{槽位}`，例如 `../{仓库}-{槽位}`；`.lanes` 新增 `@槽位 开发=lane1..lane5 审查=review1..review2 验收=accept`。
      - `lane-new.sh`：选第一个不存在的槽位目录建 worktree，写进卡片的 `worktree:` 字段；槽位全满即停，与 `@WIP` 对齐。
      - `lane-done.sh`：删除逻辑不变，删了就算释放槽位。
      - `lane-health.sh` / `lane-patrol.sh`：按槽位统计占用，检查每个槽位在 Codex 里已信任（`config.toml`）、有没归档的 Claude 会话。
      - 物业 `@WIP 待审查=2` 对应 review1、review2 两个槽位；`开发=5` 对应 lane1..lane5；验收 1 个。审查当前经 HUD 用 `folder=""` 派 Codex，不进 worktree；如果要进 review 槽位，每个槽位在 Codex 里建一次项目。
      - 首次准备（需人）：每个槽位在 Claude 桌面端开一个会话（不归档）、在 Codex 里建一次项目。
    - 待人确认：
      - HUD 派 Claude 报 `Not logged in`，是不是在桌面端打开那个会话重发一次就能恢复？（未测；要报给 Agent HUD 作者或查它的设置。）
      - 人首次开 lane1 时有没有弹桌面端信任框。
    - 留下的测试痕迹（需人清理）：
      - 桌面端侧边栏 4 个会话：`只回复收到`（lane1，人开的），3 个标题以 `[Agent HUD · 来自 Claude Code` 开头的探针会话（lane1 ×2、标准包 ×1）。
      - Codex 里 lane1 项目下的 3 个线程。
      - `~/.codex/config.toml` 里 lane1 的信任条目。
- [x] T2 第②层守卫是否生效：在任一现有 worktree 会话跑 `/status`，看加载的是 worktree 自己的 `.claude/settings.local.json` 还是主仓库的。官方文档称 worktree 读主仓库根的文件；若属实，per-worktree 的 deny 与 lane-guard 钩子失效。
  - 结论（2026-12-12，桌面端 auto 模式）：**通过**。在物业探针 worktree（主目录无 `.claude`）里，worktree 自己的 PreToolUse 钩子拦下 Write，deny 规则也拒绝了写 deny-probe.txt。`/status` 桌面端不可用，改用实际写文件验证。

## 调研
- [x] T5 物业治理环节实效统计 → D13 精简 v3（2026-12-13；结论和数据见 plan.md D13，**已裁决**，并入物业 P4）
  - 统计方法（全程只读，没改物业仓库；统计脚本放在会话的临时目录，用完已删）：
    - 越界：解析 `~/.claude/projects/*Wis-property*/*.jsonl`，找出工具结果里的「越界 N · 告警」，按触发命令分类（运行检查 / 提交钩子 / 测试），再按 ❌ 行归纳越界文件的类型。
    - 守卫：在同一批记录里找 `[lane-guard] 超出`。
    - CI：`gh run list`，看 12-12 起的 `lane-check` 与 `CI` 两个工作流，失败的逐个看是哪个 job。
    - 审查：在 `docs/交接记录` 里搜「必须修复」。PR 评论里几乎没有审查记录，所以没法精确统计审查次数。
    - 成本：Agent HUD `hud_statistics`，用会话级的 `cost`。HUD 按时段记的账本从 12-12 14:45 才开始，按天的数字不完整。
  - 局限：P3 样本只有 268、269 两张卡；审查结论没有统一格式，「必须修复」只能举例，不能算比率。D13 已提议统一审查结论格式。
  - 裁决（2026-12-13）：核心 / 可选 / 停止投入按草案；「随行」暂不做；守卫 + deny 保持默认开；看板物业继续开；开发会话自行派审在物业试一次。P3 跑完后按 D13 改动面实施。

## 进行中
- [ ] T3 智慧物业自托管 runner（D11-1）：按 `docs/自托管runner部署.md` 部署；runner 注册需人在 GitHub 页面操作；`ci.yml` 的 `runs-on` 和 Redis 清理由运维卡提 PR。完成标准见该文档第八节验证清单。
  - 2026-12-12 已完成：Lima 2.3.1 安装；虚拟机 `ci`（Ubuntu 24.04 arm64，6 核 / 6 GB / 60 GB，4 GB swap，无挂载、无端口转发、关 containerd）；Docker 29.10.2、psql 16.16、git；验证 Docker + PG 容器可连、5432 未转发到 Mac。
  - 已完成：虚拟机登录自启（`~/Library/LaunchAgents/io.lima-vm.autostart.ci.plist`）。
  - 待办：`sudo pmset -a autorestart 1` 与 Mac 自动登录（需人）；runner 注册（需人，见第五节）；`ci.yml` 改动 PR。

## v3 第一阶段：D1 分工 + D8 分段（分支 feat/v3）
- 验收：`./test.sh` 全绿（含新增用例）；旧卡号格式（`BE-03`）项目行为不变。
- [x] 修 test.sh 环境依赖：裸仓库未指定默认分支，git 默认 master 导致 2 条用例失败（基线 47/49 → 49/49）
- [x] `.lanes`：`@泳道代理`、`@审查矩阵`、`@段端口基数`；`@卡号格式` 默认同时接受 `BE-03` 与 `256-BE`
- [x] lib.sh：`card_agent`（卡片 `代理:` → `@泳道代理` → `@默认开发代理`）、`review_agent_for`（`@审查矩阵` → `@默认审查代理`，且不等于写代码的代理）；分段卡号的端口推导
- [x] lane-new.sh：`.lane` 写入 `代理=`，提示用哪个客户端开会话
- [x] lane-review.sh：按卡片实际代理查审查矩阵选审查方
- [x] 任务卡模板、presets、00-总览 / 20-拆分 / 30-总控 / SKILL.md 同步
- [x] test.sh 新增：分段卡号识别、端口不冲突、代理解析、审查选型
- [x] 审查：Claude 子代理（干净上下文）3 条必须修复 + Codex 桌面端（经 Agent HUD 派发，跨模型）6 条必须修复，均已修复；`./test.sh` 83/83
- 留到第二阶段：看板按功能号汇总各段状态（Codex 建议）；lane-new 结尾提示改为桌面端优先（用户三家都用桌面端）

## v3 第二阶段：D3 授权包 + D4 低风险自动合并（分支 feat/v3）
- 验收：`./test.sh` 全绿；自动合并只在全部硬条件满足时发生，任一不满足回到「待合并，等人」并写明卡在哪条；默认 dry-run，不会误合。
- [x] 卡片新增 `风险:`（低 / 高，空 = 高）、`审查结论:`（`<审查代理> 🔴<n> 🟡<n>`，总控审完用 lane-status 写入）
- [x] `.lanes`：`@自动合并 off|dry-run|on`（模板默认 dry-run）、`@自动合并上限 行数=400 每日=5`、`@高风险路径`、`@自动派发 G2`；`@自动审查提示` 收窄为 G0 G1 G4
- [x] `lane-merge.sh <卡号>`：硬条件——状态待合并、风险低、不需验收、异构审查且 🔴0、前置卡已合并、PR 打开且非草稿、无 BREAKING 标签、改动行数不超上限、不碰高风险路径和只增路径、与主分支同步且检查全绿（mergeStateStatus=CLEAN）、当日自动合并未超限；通过后 squash 合并（标题带 [自动合并]）并调 lane-done
- [x] 文档：00-总览 原则 8 / G3 / 状态图；30-总控 授权包与自动合并；50-审查 结论回写；SKILL.md 授权包与 G2 自动派发
- [x] 第一阶段遗留：看板按功能号汇总；lane-new 结尾提示桌面端优先
- [x] test.sh：用假 gh 覆盖每条硬条件的拦截、dry-run 不合并、on 模式合并并收尾
- [x] Codex 第一轮审查 7 条必须修复已处理：PR 号严格校验 + 来源/目标分支核对；审查结论带审查提交 SHA，检查与合并锁定同一 head；gh 字段一次取齐逐项校验、失败即拦；改动文件本地按 head 计算（改名新旧路径都查）并与 GitHub 文件数比对；需验收须明确「否」、开工记录缺代理即拦、结论须完整唯一；前置卡只认已合并 / 已交接；加锁、刷新失败即拦；合并后确认 MERGED 才收尾（入队退出码 4）；30-总控 G2 措辞。test.sh 128/128
- [x] Codex 复审（第 3 轮）4 条必须修复 + 2 条建议已处理：改动文件用 `git diff -z` 读原始路径（引号、制表符、反斜杠）；开工记录核对 .lane 卡号、worktree 实际分支、单个合法代理（lane-new 同步收紧）；当日计数按刚抓取的主干 FETCH_HEAD，入队未确认的记入待确认并占额度；合并后复查同时看返回码；lane-review 复用审查 worktree 时对齐最新提交。test.sh 136/136
- [x] Codex 确认性复审 3 条必须修复（按方案 A 收敛）：待确认机制改为「有未确认完成的合并就暂停一切自动合并，lane-done 收尾时清除」，去掉跨日记账与重复计数；读写待确认记录失败即停；lane-review 对齐审查副本逐步检查退出码、有远端用 FETCH_HEAD、核对最终 HEAD；.lane 的卡号、代理键必须各恰好一行。test.sh 141/141
- [x] Codex 最后一次复审 1 条必须修复：lane-done 有待确认记录时按记录里的确切 PR 核验（收尾要 MERGED、取消要 CLOSED），查询失败或不符则保留记录与工作区；补跨卡暂停、不可读普通文件、旧 PR 已合并而当前 OPEN、清除只删本卡记录等用例。test.sh 145/145（bash 3.2）

## v3 第三阶段：D6 无人值守推进 + D10 脚本化减重（分支 feat/v3）
- 验收：`./test.sh` 全绿（bash 3.2）；巡检默认只出计划、无副作用，`--apply` 才动手；晨报不依赖 gh 也能生成，有 gh 时可发到「总控日报」Issue。
- [x] `lane-patrol.sh [--apply]`：按拉动顺序（合并 → 审查 → 修复 → 验收 → 开发 → 派新卡）给出下一步；待合并卡逐张跑 lane-merge（默认 --dry-run 评估，--apply 按 @自动合并 执行）；按 WIP 与依赖算派卡名额和候选卡，--apply 时调 lane-new；输出精简，供短会话总控只读这一份（D10-A）
- [x] `@离开模式 on|off`：开启时不派代理为 antigravity 的卡（D5）
- [x] `lane-report.sh [--since 时间] [--post]`：晨报——期间合并（含自动合并）、状态变化、在途统计、等你决定（待人定 Issue、阻塞卡、自动合并被拦原因、待确认合并）、异常（健康度红项）、今天建议；--post 发到「总控日报」Issue
- [x] 文档：标准/35-无人值守.md（巡检与晨报的定时任务提示词草稿、夜间铁律）；30-总控、SKILL.md 路由
- [x] test.sh 新增 24 条，全量 169/169（bash 3.2）
- [x] Codex 第一轮 6 条必须修复 + 1 条建议已处理：巡检只认「✅ 已自动合并 PR #」；只读路径（lane-merge --dry-run、巡检计划、晨报）不加锁、拉到本进程临时引用、不写 FETCH_HEAD / 远端跟踪分支，lane-health 加 --no-fetch，晨报复用一次巡检；--apply 加巡检锁、合并后重算名额、补会话上限与 PR 超时停派；派审 / 退修按当前提交去重（审查派发、退修派发字段）；离开模式另不派 @离开不派泳道；提示词先核预算 / 健康 / 人的决定 / 会话可达再 --apply；晨报区分查询失败与空、失败不新建日报、合并与其他提交分列、时间加上界；顺带修 lib to_epoch 在 macOS 用当前秒数填充的老问题。test.sh 185/185
- [x] Codex 复审 5 条必须修复 + 2 条建议已处理：priv_fetch 加 --refmap= --no-tags --no-prune（测试用远端新提交和新标签验证本地无变化）；lane-status 状态不变时不刷新状态时间；巡检与 lane-review 共用审查目标（有远端取远端分支，lane-review 新建或复用审查副本都对齐，均用私有拉取）和开工代理（card_dev_agent）；晨报检查巡检 / 健康结果、收录 ❌ 合并出错与开工失败、PR 数注明按标题估算；提示词只采纳 @决策人 的决定、区分会话不存在 / 不可达、补送审与验收。test.sh 193/193
- [x] Codex 确认性复审 4 条必须修复 + 2 条建议已处理：lane-review 只执行主目录可信脚本（LANE_FILE 指向主目录 .lanes），审查副本仅作数据；lane-new 按分支建审查 / 验收副本时有远端先私有拉取（远端独有分支可建）；巡检修复中取不到提交告警跳过；--apply 的 ❌ / ⏳ / ⚠️ 写本地巡检日志 .git/lane-patrol.log，晨报按区间读取；lane-review 提前注册临时引用清理；晨报以末行「**总体：」判断健康检查跑完。test.sh 199/199
- [x] 提交并推送到 PR #1（用户确认）

## v3 第四阶段：D10 其余减重项（分支 feat/v3）
- 验收：`./test.sh` 全绿（bash 3.2）；不配新字段的老卡片行为不变（档位、流程、成本都有默认）。
- D10-C 文档按需加载：已具备（CLAUDE.lanes.md 约 2200 字；lane-ctx.sh 只按卡片引用的 REQ 编号摘取需求小节），本阶段不改。
- [x] D 模型分档：卡片 `档位:`（强 / 中 / 轻），留空按 `.lanes` `@泳道档位`；lane-new 与巡检派发时给出建议档位；具体模型由总控经 Agent HUD 按档位选（`@档位说明` 写在 .lanes 注释）
- [x] E 流程分档：卡片 `流程:`（轻 / 标准 / 严），留空按 `@默认流程`。轻：只许风险低，免异构审查，满足其余硬条件可自动合并；严：必须单卡验收，永不自动合并。lane-merge、巡检、lane-board --check 接入
- [x] F 成本指标：卡片 `成本:`（收尾时总控按 Agent HUD 记录的标价金额，如 12.5）；`lane-cost.sh [--since]` 按代理 / 泳道 / 流程汇总单卡成本；晨报可带 `--controller-cost <金额>` 给出总控占比，超 `@总控成本告警`（默认 30%）告警
- [x] 文档：80-健康度与成本、30-总控、20-拆分、00-总览、35-无人值守、README、模板；test.sh 新增 37 条，全量 230/230（bash 3.2）
- [x] Codex 审查 5 条必须修复 + 2 条建议已处理：开工把流程 / 风险固化进 .lane，lane-merge 核对，开工后降级或缺记录不免审，开工记录为严永不自动合并；巡检免审核对开工记录与风险、需验收转待验收，35 / 晨报补免审动作；lane-done 收尾把开工代理 / 开工流程固化进卡片，lane-cost 优先读取、加截止时间、修最高单卡初值；晨报成本汇总失败或格式不符时告警且不算占比；补记成本沿用当前状态；轻 / 严在第 10 节全绿基线上验证。自查：轻量免审哨兵值可伪造，已改为独立标志。test.sh 238/238
- [x] Codex 复审 3 条必须修复 + 2 条建议已处理：lane-merge 只允许「流程」「风险」两行都不存在的老记录回退，残缺或重复一律拦，开工记录出现过「严」单独拦；lib 新增 kickoff_rec（核对卡号、分支、字段唯一），巡检免审改用它；晨报成本输出须恰好一行、金额两位小数，否则判失败不算占比；lane-done 先定路径再读记录、固化字段用独立参数；lane-cost 帮助改为沿用当前状态。test.sh 247/247
- [x] Codex 确认性复审 1 条必须修复 + 2 条建议已处理：kickoff_rec 校验分支非空且查询成功、代理恰好一行且合法、流程 / 风险为单个合法词（拒绝夹制表符等），巡检以完整字符串比较「轻<TAB>低」；晨报成本输出按原始行数严格一行；错卡用例只让卡号不匹配。test.sh 253/253
- [x] Codex 确认性复审：无必须修复
- 遗留建议（未做，不影响金额与占比）：晨报成本摘要尾部多余空行会被命令替换吞掉、仍计为一行
- [x] 提交并推送到 PR #1

## 智慧物业 v1 → v3 迁移（方案见 docs/迁移-智慧物业-v1到v3.md）
- [x] 方案起草：在临时克隆上完整试跑（安装、合并 .lanes、转换在途卡、看板 / 巡检 / 派工说明 / 健康度）
- [x] 方案经 Codex 审查（第一轮 5 条必须修复 + 2 条建议），已改为第二版：总控提交改 manual + 总控 PR；切换拆成工具 PR 与规则卡板 PR；依赖只写 v3 卡；端口沿用 6000 + 卡号；泳道权限调整；回退补全
- [x] 第二版复审 5 条必须修复 + 2 条建议，已改为第三版：单个切换 PR；升级豁免三条件（基线无 @、本次引入 @、文件白名单）；总控卡板 PR 脚本与新卡先入基线；批次写数字部分；端口 / 库名分配写清；回退分工具、规则两个 PR 按序撤
- [x] 第三版复审 4 条必须修复 + 2 条建议，已改为第四版：卡板 PR 合并后按快照逐文件同步、总控交接纳入范围；install 从标准包路径调用、切换后移除切换 worktree 并另建总控卡板 worktree，lane-health 识别总控 worktree（新增 ⑦）；回退授权两个确切路径；白名单收窄到实际安装的 .github 文件
- [x] 第四版复审 3 条方案层必须修复，已改为第五版：切换路径统一绝对路径；巡检先同步卡板 PR 再查健康、待合期间追加到同一 PR、lane-health 容忍总控交接；同步只在 PR 已合并且主干内容与本地一致时清理
- [x] 第五版复审 2 条必须修复，已改为第六版：卡板 PR 只在 OPEN 且分支头部是自己上次推送时追加，否则暂停自动提交并报告；docs/交接记录/总控/* 加入 !总控专属；新增 ⑧ 开工前卡片须已在主干
- [x] 第六版复审：无必须修复，方案定稿
- （卡板 PR 相关部分已被方案 B 取代）P0 测试须覆盖（Codex 建议）：同步时快进到已核对的提交、暂存与工作区不同、同步中断后重试；主目录有新卡但主干没有时巡检 --apply 跳过；跨轮按记录的 PR 号查状态（关闭未合并、查询后推送前分支变化、合并后内容不一致的下一轮都不覆盖、不重提、不另开 PR）；主干抓取失败或开工基线落后时不用缓存放行，手动开工与巡检都验证实际建 worktree 的基线含卡，并测无远端项目兼容；未跟踪新卡、开 PR 后并发改卡、审阅中改稿或删卡、同步失败重试、连续两轮夜巡（不丢数据、不重复开 PR）；总控卡板 worktree 不占开发名额，会话上限是否计入要明确
- [x] P0 标准包补能力（test.sh 288/288；智慧物业独立克隆演练通过，见迁移方案附录说明）：① 升级豁免（三条件）；③ @卡片范围优先（钩子 / CI / 守卫一致，只读 / 禁止 / 专属 / 只增 / 交接归属仍优先）；④ 总控卡板 PR 脚本 + @提交尾行（脚本部分已被方案 B 取代）；⑤ @需求文件（表格行），已有需求文件时不放示例 PRD；⑥ 纯数字卡号不报端口告警；⑦ lane-health 识别泳道=总控 的 worktree、容忍总控交接；⑧ 开工前卡片须已在主干
- [x] P0 代码 Codex 第一轮 8 条必须修复已处理（lane-board-pr.sh 部分已被方案 B 取代）：lane-board-pr.sh 按安全优先重写（仓库锁、状态校验与原子写入、未记录 PR 检查、NUL 分隔与字面路径、卡板 worktree 须干净、与 PR 已含清单对账、提交 / 推送失败还原、sync 核对工作区与暂存区、先备份再逐个复核清理）；升级豁免按暂存区 / CI HEAD 判断且 .lanes 须在改动里、查询失败不豁免；lane-new --here 核对 HEAD 含卡；install 安装前记录是否已有 .lanes。test.sh 302/302；智慧物业独立克隆二次演练通过
- [x] P0 代码 Codex 第二轮仍有 5 条卡板 PR 脚本的并发丢数据问题（符号链接 / 取哈希失败、复核与还原之间的窗口、加锁前读状态、回滚误删并发写入、主目录落后时首次提交覆盖主干新改动）；另 2 条（巡检抓取失败不派新卡、升级豁免读基线失败与精确匹配）已修
- [x] 改用方案 B（人定，2026-12-12）：删除 lane-board-pr.sh；智慧物业 CLAUDE.md 的"不直推 main"给总控专属文件开例外 + 分支保护允许所有者绕过，`@总控提交策略 auto`；标准包新增 `@提交尾行`——lane-status --commit（lane-new / lane-done 经它提交）把尾行附在标题后；30-总控、35-无人值守、迁移方案 ④ 与切换 / 回退步骤同步改。test.sh 283/283
- [x] 方案 B 复审 4 条必须修复 + 2 条建议已处理：主目录直推主分支只放行基线 .lanes 的 !总控专属（!公共、回退用钩子 / 工作流被拦；模板 !总控专属补发布单、总控交接）；lane-status 改写卡片 / git add / 提交失败都返回失败，lane-new / lane-done 逐层传递并给出恢复命令；迁移方案 CLAUDE.md 两处禁直推统一加例外、保留禁强推、回退先恢复分支保护，新卡先直推再开工，第 9 步分别验证直推与自动尾行，删旧同步规则与 @需求编号格式；@提交尾行 注明「空格+#」限制。test.sh 286/286
- [x] 方案 B 第二轮复审 3 条必须修复 + 3 条建议已处理：巡检首卡部分开工（worktree 已建、卡片提交被拒）后本轮停派；lane-check 基线文件列表读不到不当首次接入、直推时基线 .lanes 读不到即拒、改动列表读取失败即拒；lane-done 先写卡片状态再清理（写卡 / 提交失败时什么都没删，原样重跑），直推也校验 !只增；迁移方案改正 §七第 5 条、§九 scope 加「看板」；补部分开工停派、抓取失败不派、收尾被拒后重跑、基线读取失败测试。test.sh 291/291
- [x] 方案 B 第三轮复审 2 条必须修复 + 3 条建议已处理：lane-check 首次接入判断按仓库根目录 ls-tree（子目录手跑不再误判跳过）；lane-done 删除开发 worktree 前复核脏状态（status 失败算脏）、分支与 .lane 卡号，挪开 .lane / 未跟踪 .claude 后普通 remove，失败挪回并非零退出；巡检部分开工时保留补提交命令；测试改为不重叠的两张卡、抓取失败独立留名额，假 gh 验证提交被拒时待确认记录保留、重跑只清本卡，补写卡期间提交钩子写草稿的反例。test.sh 293/293
- [x] 方案 B 第四轮复审 3 条必须修复 + 1 条建议已处理：lane-done 写卡前与删除前核对身份（开发：卡片分支非空且等于当前分支、.lane 卡号唯一且等于本卡；审查 / 验收：卡号唯一、泳道唯一且为审查 / 验收），读不到即停；脏检查改 status -uall，只排除 .lane 与 .claude/settings.local.json 两个确切文件，删除时只挪这两个文件，普通 remove 失败挪回、挪不回报备份路径；审查 / 验收 worktree 走同一安全删除，剩余未删的非零退出。补空身份、.claude 草稿、锁定 worktree 删除失败恢复、非审查身份不删用例，终态用 HEAD 中的卡片验证。test.sh 298/298
- [x] 方案 B 第五轮复审 2 条必须修复 + 2 条建议已处理：删除 worktree 不再挪任何文件——生成的 .lane、.claude/settings.local.json 由 info/exclude 忽略（lane_exclude 抽到 lib，lane-new / lane-done 共用），脏检查对任何未提交改动都拒绝，普通 git worktree remove 一并删掉被忽略文件（.claude 是跟踪的符号链接时不碰外部配置）；本地分支只按本次核验过的提交 update-ref -d，重跑时没有核验过的同名分支留给人。测试拆开空分支 / 缺 .lane，锁定删除失败比对原文，补符号链接外部配置、重跑不删同名分支。test.sh 301/301
- [x] 方案 B 第六轮复审 1 条必须修复 + 2 条建议已处理：lane-done 在写卡前固定开发 worktree 的 HEAD，删除前核对未变（写卡 / 钩子期间被推进就不删 worktree 与分支），删分支前再与已合并 PR 的 headRefOid 比对（不一致或查询失败保留分支）；info/exclude 与 .gitignore 生成规则锚定根目录（/.lane 等），注明普通 remove 会删被 git 忽略的文件；重跑测试先断言分支已删、重建成功并比对 SHA，补钩子推进分支、headRefOid 不一致用例。test.sh 304/304
- [x] 方案 B 第七轮复审 1 条必须修复 + 3 条建议已处理：lane-done 删本地分支必须能证明已合入——PR 号优先取 --pr（lane-merge 传入已核验的确切 PR）、其次待确认记录、再次 gh 按分支查；没有 PR 号、没有 gh、headRefOid 查询失败或不一致一律保留分支；br_sha 显式初始化；推进用例先断言读取成功再比对 SHA；00-总览说明分支保留规则，迁移方案提醒核对 v1 不带 / 的 .gitignore 规则。补无 gh、空结果、查询失败、--pr 一致时删除用例。test.sh 307/307
- [x] 方案 B 第八轮复审 2 条必须修复 + 1 条建议已处理：lane-done 取消路径不做合并推断（--cancel 与 --merged / --pr 冲突即停）；--pr 与待确认记录不一致即停，单传 --pr 须 gh 核验为 MERGED；删本地分支前一次取 state / headRefName / baseRefName / headRefOid，须为 已合并 / 卡片分支 / 主分支 / 本次核验的提交；pr list 非零时丢弃输出。测试桩按参数区分并记录调用，补 OPEN 同 SHA、list 输出号后失败、取消时 CLOSED 写成取消用例。test.sh 311/311
- [x] 方案 B 第九轮复审 1 条必须修复 + 2 条建议已处理：lane-done 在写卡、清理之前核对选中 PR 的归属（已合并、来源是卡片分支、目标是主分支），不符或查询失败即停；合并时的提交在同一次查询里取出，删分支时比对；PR 号用 [[ =~ ^[1-9][0-9]*$ ]] 校验，重复 --pr 拒绝。补来源分支错误、目标分支错误（HEAD / worktree / 待确认记录不变）、--pr 与待确认记录冲突、--cancel --merged、重复 --pr 用例。test.sh 316/316
- [x] 方案 B 第十轮复审：无必须修复。已按建议加固归属反例（预置本卡待确认记录，比对卡片原文、暂存区、记录）。test.sh 316/316
- 遗留建议（未做，不影响正确性）：lane-done 非取消路径对同一 PR 会查询 2～3 次，可合并为一次四字段查询
- [x] P2 前补：lane-done 删除带已初始化子模块的 worktree（物业 `prototype`；git 拒绝普通 remove）——整棵树含子模块干净、子模块提交已推送才 --force，否则保留。test.sh 330/330（Codex 五轮复审，第五轮无必须修复：从主树逐层核对 gitlink——已检出的仓库必须在本 worktree 的 modules 里、引用安全、工作区干净，未检出的目录必须为空（列不出不算空）；modules 下每个仓库的分支、标签、reflog、stash、外挂 worktree 都核对；强删前再查主树；检查—删除窗口降为建议）
- [x] P1 前置验证（人）：T2 通过；Agent HUD 派审到 Codex 通过（十余轮复审）；自托管 runner macmini-ci 在线、近 6 次 CI 成功；T1 不通过（见上；无人值守已暂缓，D12；原待确认夜间派发）
- [x] P2 切换（2026-12-13）：#276 合并（1376441，CI 6 项全绿含 lane · 泳道隔离）；切换 worktree 与分支已清；健康检查全绿；总控主目录直推看板 fa17cbd 成功（GitHub 提示绕过规则，pre-commit 越界 0），主目录暂存 server/ 文件被直推规则拦下
  - 物业分支保护快照（2026-12-13，切换前）：经典保护，无规则集；必需检查 接口定义 / 数据库 / 后端 / 前端（strict=true）；要求 PR、审批数 0；enforce_admins=false（管理员可绕过，owner 已能直推，无需另开绕过）；禁强推、禁删除；无线性历史、无推送限制。回退时按此核对
- [x] 第 9 步④：首卡 268 由新总控 `lane-status --commit` 提交（c18a6c3 就绪、d81ab4f 开发中），四行尾行齐全、过 commit-msg、直推 main
- [x] 决策 D12（2026-12-13）：无人值守暂缓，v3 目标收缩为硬隔离、总控减负降本、异构审查、低风险自动合并；派发改为人在场（plan.md D12；35-无人值守、30-总控、00-总览、README、SKILL、迁移文档已标注）。T1 下的 `claude --bg` 与固定槽位结论留作重启时的起点，不实施
- [x] P3 试运行（2026-12-13，人定到 270 为止）：268（#277）、269（#278）、270（#279）均已合并、已交接
  - 基线（物业总控交接 2026-12-13「P3 成本基线」）：270 成本 2.0（Sonnet，轻档）；268、269 会话归档后 HUD 查不到，成本留空（人定不补）；总控会话快照 13.6；270 审查三轮 🔴1🟡2 → 🔴0🟡1 → 🔴0🟡0；dry-run 判 270 不自动合并（风险中、落后主分支、改契约），与人判断一致
  - 发现：270 中途补【可改】（e2e 账号）；总控曾让开发会话 rebase 已推送分支导致强推；先归档后记成本导致取不到——三条已写进 30-总控 / 80-健康度（D13 标准包改动）
  - 新发现（物业总控交接 docs/交接记录/总控/2026-12-12.md）：① Agent HUD `start_session` 只能在用过的文件夹开会话（当前只有物业主目录、标准包），新 worktree 被拒，268 开发会话由人手动开；② T1 复现：新 worktree 首次打开必弹信任框。两者叠加，夜间无人值守派卡走不通（历史发现；2026-12-13 决策 D12 暂缓无人值守，不再作为 P4 前提。原方向：HUD startFolders 加 worktree 上级目录并看信任是否按上级生效；或 `@worktree` 改 `.claude/worktrees/{卡号}` 看能否沿用主目录信任）
- [x] 物业 `docs/流程/` 副本同步 D12（2026-12-14 核对：272 升级后物业 30-总控 第四节已是「暂缓（决策 D12）：不建定时任务」）：下次 `install.sh --upgrade`（走 PR）前，物业已装的 30-总控 第四节"人不在时"仍写定时任务；升级前在物业总控交接写明"以 D12 为准，不建定时任务"
- [ ] P4 按 D13 减重（2026-12-13 开始）：①标准包 D13 改动（00 / 20 / 30 / 80、README、SKILL、`lane-health --summary`）；②物业升级 `docs/流程/` 并补 `.lanes`；③总控短会话；④`lane-check` 设为必需；⑤后端 Codex 试点；⑥试开发会话自行派审 → 跑一周对比 → P5 清理
  - 进度（2026-12-13）：①②③ 已完成（272 升级、`.lanes` 补 `types.gen.ts`、总控用 `/zk` 短会话）；273 CI 提速（12 分 57 秒 → 9 分 40 秒）；④ 已完成（2026-12-14：274 合并、push CI 跑通、strict 已关、`lane · 泳道隔离` 设为必需）；⑤⑥ 未开始。**一周计时推到 R3 开工**（人定 2026-12-14：R2 开发卡已做完，物业近期没有后端卡，空跑的一周对比不出四项指标；R3 原定 2027-02-22 开工，⑤ Codex 试点用 R3 第一张后端卡）。
  - [x] 物业反馈回标准包（2026-12-13）：`install.sh --upgrade` 保留项目自定义的 `lane-check.yml` `runs-on`；需求字段只按编号取原文（273 的「第 1 项」误带出口径表序号 1 的行）；总控改为自判换会话 + 三行「▶ 下一步」+ 开场提示词（30-总控 第八节，plan.md D13「物业试跑后的调整」）。
  - [x] 274 合并后补进标准（2026-12-14）：关 strict 之前必须有 push 到 main 的 CI（`paths-ignore` 卡片 / 看板 / 交接，`cancel-in-progress` 只对 PR 生效），写入 30-总控 第一节。物业 274（#283，ea9047e）合并后 main 的 push CI 已跑通；分支保护 strict=false，必需检查已含 `lane · 泳道隔离`——④ 完成（一周计时后改为推到 R3 开工，见上）。
  - [x] 40-开发「合主分支」改为两种情况，strict 同步只作开着 strict 的仓库的附加条件（2026-12-14）：物业 274 已在自己副本删掉 strict 一条，避免下次升级改回去。
  - [ ] 物业升级卡（R3 开工前开，走 PR，让一周对比从新规则开始）：`install.sh --upgrade` 预览会更新 lib.sh、lane-ctx.sh、lane-board.sh（需求只按编号取原文）、00-总览、30-总控（自判换会话、三行下一步、关 strict 前提）、40-开发；`lane-check.yml` 的 runs-on 保留不动。
  - [ ] ⑤ Codex 试点前置：Agent HUD 的 codex `start_session` 只能在 Codex 打开过的文件夹开会话，新 worktree `Wis-property-NNN` 不在列表里（物业总控交接 2026-12-14 续一）。试点前要人在 Codex 应用里打开该 worktree，或在 Agent HUD 设置里加可开目录；核实后写进标准包的 Codex 接入说明。`lane-new.sh` 写的会话权限只对 Claude Code 生效，Codex 沙箱另看。

- [x] D14 总控指挥 + 三代理并行（2026-12-14）：新增 `lane-run.sh`（Codex / Antigravity 后台派卡，`--model`、`--note`、`--no-pr`、`--dry-run`，退出码 0/1/2/3/4/5）；`lane-review.sh` 加 `antigravity` 引擎（`agy -p --mode plan --sandbox`）并按 `@代理模型` 选模型；`.lanes` 默认分工改为后端 codex、前端 / 测试 / 文档 antigravity、需求 / 架构 / 契约 / 运维 claude，审查矩阵 claude→codex、codex→antigravity、antigravity→codex，新增 `@代理模型`、`@后台放行`；卡片模板加「模型:」；30-总控 第八节改为「总控怎么指挥」，去掉三行「▶」和三时机；本机 `codex`、`agy` 链到 `~/.local/bin` 并加进 PATH。test.sh 375/375
  - [ ] Codex 额度恢复后用真实 `codex exec` 跑一次 `lane-run.sh`（临时仓库试跑的卡 B 当时额度用完）
  - [ ] 物业重启前开升级卡：带入 D14 脚本和 `.lanes` 分工（后端 codex、前端 / 测试 / 文档 antigravity，`@代理模型`、`@后台放行` 里加物业的构建测试命令）

- [x] 同步 LaneStudio C7 的标准改动（2026-12-17）：只同步 `标准/10-需求.md` 的面板说明。`docs/需求/PRD*.md` 不进模板和预设的 `!总控专属`：不用面板时 PRD 由需求泳道的 `REQ-01` 卡写，进了总控专属会被 lane-check / lane-guard 拦住；用面板的项目由 LaneStudio 向导按项目加。

## 待实现（v3，见 plan.md）
- [x] D1 `@泳道代理` / `@审查矩阵` / 卡片 `代理:`；lane-review.sh 按卡片实际代理选审查方（见上方第一阶段）
- [x] D3 SKILL.md 与 30-总控.md 写入授权包；`.lanes` 新增 `@自动派发`，`@自动审查提示` 收窄为 G0 G1 G4
- [x] D4 `lane-merge.sh` + 00-总览 原则 8 / G3 / 状态图改写
- [ ] 第②层守卫按代理生成（Codex / Antigravity 的配置写法待按当前版本核实）
- [ ] 80-健康度 增加分代理指标
