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

## 待实现（v3，见 plan.md）
- [x] D1 `@泳道代理` / `@审查矩阵` / 卡片 `代理:`；lane-review.sh 按卡片实际代理选审查方（见上方第一阶段）
- [ ] D3 SKILL.md 与 30-总控.md 写入授权包；`.lanes` 新增 `@自动派发`，`@自动审查提示` 收窄为 G0 G1 G4
- [ ] D4 `lane-merge.sh` + 00-总览 原则 8 / G3 / 状态图改写
- [ ] 第②层守卫按代理生成（Codex / Antigravity 的配置写法待按当前版本核实）
- [ ] 80-健康度 增加分代理指标
