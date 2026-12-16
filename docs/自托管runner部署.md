# 自托管 Actions runner 部署（D11-1）· 智慧物业 Mac mini

> 目标：CI 改在 Mac mini 上的 Linux 虚拟机里跑，不再消耗 GitHub Actions 分钟额度；GitHub 托管 runner 保留为一键可切回的备用。
> 适用环境（2026-12-12 实测）：Mac mini，Apple 芯片（arm64），12 核，16 GB 内存，磁盘剩余约 120 GB，已有 Homebrew，未装 Docker / Lima。

## 一、方案要点

| 选择 | 做法 | 原因 |
|---|---|---|
| 跑在哪 | Lima 起一台 Ubuntu 24.04 虚拟机，runner 直接装在虚拟机里 | `ci.yml` 用了 `services: postgres` 容器，必须是 Linux + Docker；macOS runner 不支持 `services`。Lima 是 Apache-2.0 开源；OrbStack 个人免费，商业项目需付费，所以不用它 |
| 不用容器跑 runner | runner 装在虚拟机系统里，不放进 Docker | runner 放进容器后，`services` 映射的 `localhost:5432` 不在 runner 所在的网络里，现有 CI 会连不上数据库 |
| 几个 runner | **1 个** | 后端、数据库、前端三组都把 PG 映射到 `5432`，前端组还起了 `6379` 的 Redis；同一台虚拟机里两个 job 并发会撞端口 |
| 资源 | 虚拟机 6 核 / 6 GB 内存 / 60 GB 磁盘 | 16 GB 内存要和开发会话、本机后端、PG、Redis 分用；跑一周看监控再调 |
| 端口 | 关掉 Lima 的自动端口转发 | 虚拟机里 CI 的 8080 / 5432 / 6379 会被 Lima 转发到 Mac 本机，和开发环境冲突 |

**容量提醒**：只有一个 runner 时，CI 的 5 个 job 会排队串行执行，单次 CI 约 17 分钟（现在并行约 10 分钟）。按 12 月的节奏（每天约 36 次 CI），runner 会接近满负荷。所以 **D11-2 端到端分级要紧跟着做**，否则 PR 会排长队。

## 二、Mac 本机准备（一次性）

```bash
# 1. 停电恢复后自动开机（当前为 0）
sudo pmset -a autorestart 1

# 2. 装 Lima
brew install lima
```

## 三、创建 CI 虚拟机

> 以下为 2026-12-12 在本机实装通过的做法（Lima 2.3.1）。

1. 创建虚拟机（模板默认会挂载家目录、启用 containerd、转发端口，创建后逐项覆盖）：

```bash
cat > ~/lima-ci.yaml <<'YAML'
base: template:ubuntu-24.04
cpus: 6
memory: "6GiB"
disk: "60GiB"
YAML
limactl create --name=ci --tty=false ~/lima-ci.yaml
```

2. 覆盖三项默认值（`mounts: []` 写在配置文件里不生效，必须用 `--set`）：

```bash
limactl edit ci --tty=false --set '
  .mounts = [] |
  .containerd.system = false | .containerd.user = false |
  .portForwards = [
    {"guestIP":"0.0.0.0","guestIPMustBeZero":true,"guestPortRange":[1,65535],"proto":"any","ignore":true},
    {"guestIP":"127.0.0.1","guestPortRange":[1,65535],"proto":"any","ignore":true},
    {"guestIP":"::","guestPortRange":[1,65535],"proto":"any","ignore":true}
  ]'
limactl start ci
```

- `mounts = []`：不挂载 Mac 家目录。
- 关 containerd：模板自带的 nerdctl / containerd 和第四节的 Docker Engine 冲突。
- 三条忽略规则：只写一条 `guestPortRange` 时，虚拟机里绑在 `0.0.0.0` 的端口仍会被转发（实测 UDP 5353 被转发）。Docker 发布的 5432 / 6379 恰好都绑在 `0.0.0.0`，所以三种地址都要显式忽略。
- 验证：`limactl start ci` 的输出里不应再出现 `Forwarding`；在 Mac 上执行 `lsof -nP -iTCP:5432 -sTCP:LISTEN | grep lima` 应该没有输出。

## 四、虚拟机内安装依赖

```bash
# Docker Engine（官方 apt 源，rootful；services 容器要用）
sudo apt-get update
sudo apt-get install -y ca-certificates curl git jq unzip postgresql-client
sudo install -m 0755 -d /etc/apt/keyrings
sudo curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo $VERSION_CODENAME) stable" \
  | sudo tee /etc/apt/sources.list.d/docker.list >/dev/null
sudo apt-get update
sudo apt-get install -y docker-ce docker-ce-cli containerd.io
sudo usermod -aG docker "$USER"
exit
limactl stop ci && limactl start ci   # docker 组要重启虚拟机才生效（重新 shell 不够，SSH 连接会被复用）
```

```bash
limactl shell ci
docker run --rm hello-world   # 验证 Docker 可用
# 加 4 GB swap，防止 Maven 测试 + 端到端同时吃满内存
sudo fallocate -l 4G /swapfile && sudo chmod 600 /swapfile && sudo mkswap /swapfile && sudo swapon /swapfile
echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab
```

JDK 和 Node 不用手装，`setup-java` / `setup-node` 会下载并缓存在 runner 目录里。

## 五、注册 runner（需要你本人在 GitHub 页面上操作）

1. 打开仓库 **Settings → Actions → Runners → New self-hosted runner**，选 **Linux / ARM64**。
2. 页面会给出三段命令：建目录、下载（带当前版本号）、`./config.sh --url ... --token ...`。**按页面复制执行**。token 是一次性凭据，不要贴到聊天里，也不要写进任何文件。
3. 执行 `config.sh` 时补上标签和名字：

```bash
./config.sh --url https://github.com/AceBlack/Wis-property --token <页面上的 token> \
  --name macmini-ci --labels wy-ci --unattended
```

4. 装成系统服务，开机自启：

```bash
sudo ./svc.sh install
sudo ./svc.sh start
sudo ./svc.sh status
```

5. 回到 GitHub 的 Runners 页面，确认 `macmini-ci` 显示 **Idle**。

## 六、虚拟机随 Mac 开机自启

Lima 2.x 用：

```bash
limactl autostart enable ci      # 旧版本为 limactl start-at-login ci
```

如果你的 Lima 版本两个子命令都没有，就用 launchd：新建 `~/Library/LaunchAgents/io.lima.ci.plist`，内容如下（`/opt/homebrew/bin/limactl` 是 Homebrew 默认路径），然后执行 `launchctl load ~/Library/LaunchAgents/io.lima.ci.plist`。

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>io.lima.ci</string>
  <key>ProgramArguments</key><array>
    <string>/opt/homebrew/bin/limactl</string><string>start</string><string>ci</string>
  </array>
  <key>RunAtLoad</key><true/>
</dict></plist>
```

注意：launchd 的 LaunchAgent 要在用户登录后才运行。Mac mini 需要开启**自动登录**，否则停电重启后虚拟机不会起来。

## 七、`ci.yml` 要改的地方（按智慧物业流程由运维卡提交 PR，不在主目录直接改）

1. **五个 job 的 `runs-on` 都改成可切换**，默认走自托管，仓库变量 `CI_RUNNER=github` 时切回 GitHub 托管：

```yaml
runs-on: ${{ vars.CI_RUNNER == 'github' && 'ubuntu-24.04' || fromJSON('["self-hosted","wy-ci"]') }}
```

前端组原来固定 `ubuntu-24.04`，原因是 Playwright 不支持 26.04；改后切回托管时仍是 24.04，自托管虚拟机也是 24.04，两边一致。

2. **前端组起 Redis 之前先清掉上次残留的容器**。自托管机器不会每次都是全新环境，`docker run --name redis` 会报"名字已被占用"：

```yaml
          docker rm -f redis 2>/dev/null || true
          docker run -d --name redis -p 6379:6379 redis:7.2 redis-server --requirepass wy_ci_redis
```

3. 其余步骤不用改：
   - `services: postgres` 由 runner 每次新建并销毁容器。
   - 后台启动的 `java -jar` 在 job 结束时由 runner 清理残留进程（日志里会显示 "Cleaning up orphan processes"）。
   - `actions/cache` 照常可用。

## 八、验证清单

- [ ] Runners 页面上 `macmini-ci` 显示 Idle。
- [ ] 在 Actions 页手动触发一次 CI（`workflow_dispatch`，四组全跑）：每个 job 的 "Set up job" 日志里，runner 名字是 `macmini-ci`；五个 job 全部绿。
- [ ] 端到端那一步通过（arm64 版 Chromium 能装上并正常跑）。
- [ ] 跑完后在虚拟机里执行 `docker ps -a`，没有残留的 postgres 容器；如有 redis 容器，下一次运行能正常启动。
- [ ] 开一个测试 PR，确认 CI 在自托管 runner 上跑，并能作为分支保护的必需检查通过。
- [ ] 在 GitHub **Settings → Billing** 查看用量：之后的运行不再增加 Actions 分钟数。
- [ ] 把仓库变量 `CI_RUNNER` 设为 `github`，跑一次确认能切回托管；验证完删除这个变量。
- [ ] 跑一周后，在 Mac 上看内存压力和 CI 排队时长，决定是否调整虚拟机资源或推进 D11-2。

## 九、回滚

设置仓库变量 `CI_RUNNER=github`，CI 就会立即回到 GitHub 托管（会重新消耗分钟数）。不需要删除 runner 或虚拟机。

## 十、额度相关提醒

- 在 runner 跑通之前，托管 runner 的超额部分会继续计费。去 **Settings → Billing → Budgets and alerts** 看看有没有设 Actions 的支出上限，按你的意愿决定是否设为 0。设为 0 后，额度用完时托管 job 会直接失败，而不是继续扣费。
- 自托管 runner 不占分钟额度；`actions/cache` 的缓存仍占仓库的缓存空间（上限 10 GB），超出后旧缓存会被自动淘汰。
