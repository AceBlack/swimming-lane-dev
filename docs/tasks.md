# 待办与待验证

## 待验证（需人在真实环境操作）
- [ ] T1 信任继承：在 `Wis-property` 主目录开会话并信任（当前为未信任），再 `lane-new.sh` 新建一张卡，看新 worktree 是否还弹信任框。
  - 仍弹 → 评估把 `@worktree` 改为 `.claude/worktrees/{卡号}`（需 .gitignore，并确认构建/测试工具不扫嵌套 worktree）。
- [ ] T2 第②层守卫是否生效：在任一现有 worktree 会话跑 `/status`，看加载的是 worktree 自己的 `.claude/settings.local.json` 还是主仓库的。官方文档称 worktree 读主仓库根的文件；若属实，per-worktree 的 deny 与 lane-guard 钩子失效。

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

## 待实现（v3，见 plan.md）
- [x] D1 `@泳道代理` / `@审查矩阵` / 卡片 `代理:`；lane-review.sh 按卡片实际代理选审查方（见上方第一阶段）
- [x] D3 SKILL.md 与 30-总控.md 写入授权包；`.lanes` 新增 `@自动派发`，`@自动审查提示` 收窄为 G0 G1 G4
- [x] D4 `lane-merge.sh` + 00-总览 原则 8 / G3 / 状态图改写
- [ ] 第②层守卫按代理生成（Codex / Antigravity 的配置写法待按当前版本核实）
- [ ] 80-健康度 增加分代理指标
