# 草稿 · 智慧物业运维卡：CI 改跑自托管 runner

> 起草：2026-12-12，标准包会话（对应 plan.md D11-1）。
> 智慧物业的任务卡**只由总控写**（单写者），所以本文只是草稿：由总控审定、定卡号（建议 259）后，写进当周任务卡文件再派卡。格式照 `R1-W8.md` 的 202 / 203 两张运维卡。

---

### 259 · CI 改跑自托管 runner（运维）
- **【可改】** `.github/workflows/ci.yml`；`docs/交接记录/2026-12/259.md`。
- **【前置】** Mac mini 上的 runner `macmini-ci`（标签 `wy-ci`）已注册，并在仓库 Settings → Actions → Runners 显示 Idle。注册由人操作，步骤见标准包 `docs/自托管runner部署.md` 第五节。
- **【内容】** 人定 12-12：12-01~12-12 Actions 共 510 次运行、计费 7124 分钟，是月额度 3000 的 2.4 倍；其中前端组约 62%，取消加失败约 20%。202（按路径跳过）和 203（合入 main 不重跑）已经做过，余量不够，改为自托管。
  - 运行环境：Mac mini 上的 Lima 虚拟机 `ci`，Ubuntu 24.04 arm64，6 核 / 6 GB / 4 GB swap，装有 Docker Engine、`psql`、`git`。没有挂载 Mac 目录，也没有端口转发，所以 CI 的 8080 / 5432 / 6379 不会和本机开发环境冲突。
  - 只有 1 个 runner，五个 job 会排队串行执行。
  - 改三处：
    1. **五个 job 的 `runs-on` 改为可切换**：默认走自托管；仓库变量 `CI_RUNNER=github` 时回到原来的托管镜像。四个组原来是 `ubuntu-latest`，前端组原来固定 `ubuntu-24.04`（Playwright 不支持 26.04），切回时保持各自原值：
       ```yaml
       # 改动判定 / 接口定义 / 数据库 / 后端
       runs-on: ${{ vars.CI_RUNNER == 'github' && 'ubuntu-latest' || fromJSON('["self-hosted","wy-ci"]') }}
       # 前端
       runs-on: ${{ vars.CI_RUNNER == 'github' && 'ubuntu-24.04' || fromJSON('["self-hosted","wy-ci"]') }}
       ```
       同时更新文件头和前端组上方关于运行环境的注释。
    2. **前端组起 Redis 之前先清理残留容器**。自托管机器上一次运行留下的 `redis` 容器，会让 `docker run --name redis` 报名字冲突：在"端到端库 wy_e2e 与 Redis"一步的 `docker run` 前加 `docker rm -f redis 2>/dev/null || true`。
    3. **逐步核对自托管下的持久状态假设**，拿不准的写进交接记录：
       - 已知不用改的：`services: postgres` 每次由 runner 新建、销毁；后台启动的 `java -jar` 在 job 结束时由 runner 清理；`files.txt`、`backend.log`、`e2e-data` 在工作目录里，由 checkout 清理；`sudo apt-get install` 可重复执行；`actions/cache` 照常可用。
       - 需要会话自己确认的：arm64 上 `setup-java`（temurin 21）、`setup-node`（20）、`npx playwright install --with-deps chromium`、`@redocly/cli` 都能正常工作；`git submodule update --init prototype` 在自托管机器上能拉到子模块。
  - 不做：端到端分级（另开卡，对应标准包 D11-2）；增加 runner 或并发；改分支保护；改各组内部步骤（第 2 处的 Redis 清理除外）。必需检查的 job 名称保持不变。
- **【验收】**
  - 本 PR 的 CI 五个 job 都在 `macmini-ci` 上运行（看每个 job 的 "Set up job" 日志里的 runner 名），并且全绿；`.github/` 有改动，所以四组会全跑。
  - 跑完后在虚拟机内执行 `docker ps -a`，没有残留的 postgres 容器。
  - 同一分支连跑两次（第二次用 `workflow_dispatch` 手动触发），两次都绿，验证"上次残留不影响下次"。
  - 回滚演练：设仓库变量 `CI_RUNNER=github`，手动触发一次，确认回到托管镜像；验证完删除变量。这一次会消耗托管分钟；如果额度已停跑，就跳过并在交接记录里写明。
  - 交接记录写入：一次完整 CI 的总耗时（自托管串行 vs 之前托管并行）、各 job 耗时，作为端到端分级卡的依据。
  - 合并后第二天由总控核对：Settings → Billing 里的 Actions 分钟数不再增加。
