# snapshot —— 生产服务器状态快照

这个目录保存的是**某台真实运行中的 VPS 的只读状态采集**，用来在服务器退役之后还能回答一个问题：

> 那套东西当初到底是怎么跑起来的？

它**不含业务数据**，也**不含任何密钥**。取舍原则见下文「脱敏政策」。

## 现有快照

| 时间（UTC） | 源主机 | 内容 |
|---|---|---|
| 2026-12-05T16:31:50Z | `/srv/jur10n` 生产 VPS（Ubuntu 22.04，2C/4G） | 47 个文件，全量系统与服务状态 |

对应机器已于 2026-12 到期停止续费，采集是退役前的最后一次状态留存。

## 目录导航

每份快照内部结构一致：

```text
20261205T163150Z/
├── 00_meta/        内核、发行版、CPU/内存、cloud-init
├── 10_services/    systemd 单元原文、运行中/已启用服务、cron、timer
├── 20_network/     监听端口、UFW、iptables、sshd 配置、Caddyfile
├── 30_packages/    dpkg 包清单+版本、运行时版本、docker 状态
├── 40_app/         应用目录结构、占用、env 配置、package.json、git HEAD
├── 50_schema/      SQLite schema + 每表行数（零行数据）
├── 60_storage/     磁盘/inode 使用率、data 目录结构与文件计数
├── 70_security/    用户与 UID、sudoers、登录记录尾部
└── _errors.log     采集中失败的命令（正常为空）
```

## 脱敏政策

分两层，先在目标机上抹一次，再在本地按上下文抹一次。

**抹掉的：**

| 类别 | 处理方式 |
|---|---|
| 密钥值 | `MASTER_SECRET`、`ADMIN_INITIAL_PASSWORD` 等 → `<REDACTED>` |
| 私钥块 | PEM 整段 → `<REDACTED_PRIVATE_KEY_BLOCK>` |
| 令牌 | JWT、`sk-`/`ghp_`/`AKIA`/`xox` 前缀 → `<REDACTED_*>` |
| 订阅凭证 | VPN 订阅以 token 作文件名（32 位 hex） → `<SUBSCRIPTION_TOKEN>.yaml` |
| 公网 IP | → `203.0.113.10`（TEST-NET-3） |
| 真实域名 | → `server.example.com` / `dashboard.example.com` |
| 邮箱 | → `user@example.com` |
| 业务数据 | 完全不采集：DB 只导 schema、`data/` 只统计文件数与目录 |
| 管理员初始密码文件 | 不读内容，`initial-admin-password` 仅出现在权限清单里 |

**刻意保留的：**

- 内网/环回地址（`127.0.0.1`、`10.0.7.2`、`0.0.0.0`）——这些是「服务怎么起的」的关键事实，且不可从公网利用
- 包名与版本（`0ubuntu0.22.04.8` 这类串）——第一版脱敏把它们当 IP 打了码，属于过度脱敏，已修正
- Caddy 构建哈希（`h1:...`）——是校验值不是密钥
- 每张表的行数——是规模指标不是内容

## 怎么复现一套新的快照

`tools/` 里就是当时用的工具，跑在任何一台 Linux 上：

```bash
# 1) 采（在目标机上，只读）
bash tools/collect.sh /srv/jur10n jur10n-api
# 产物 /tmp/jur10n-snapshot-<UTC>.tar.gz

# 2) 抹（在本地，按上下文）
SANITIZE_DOMAIN_MAP="server.real.tld=server.example.com,dashboard.real.tld=dashboard.example.com" \
  python3 tools/sanitize.py <解包后的目录>

# 3) 一条龙（远程采集 + 回传 + 脱敏 + 落盘）
TARGET_HOST=HOST TARGET_PORT=22 TARGET_USER=root TARGET_KEY=~/.ssh/id_ed25519 \
APP_ROOT=/srv/jur10n SERVICE=jur10n-api bash tools/run_snapshot.sh
```

`run_snapshot.sh` 支持两种认证：私钥（`TARGET_KEY`）或密码（`TARGET_PASS`，经 `SSH_ASKPASS` 注入，不出现在命令行和进程列表里）。

## 用它做什么

- **重建**：按 `10_services/` 的单元原文 + `20_network/Caddyfile.txt` + `40_app/env-config.txt` 就能把服务原样立起来，剩下只需填密钥
- **排障考古**：某个包什么时候升的、某个端口谁占的、Caddy 的 header 策略是什么，都在里面
- **面试级证据**：这份东西能证明「确实跑过」，而不是「照着教程抄过」

历史版本的 `node_modules`、构建产物、`api.previous-*` 目录**没有**采集——那些都能从源码重新生成，存进来只会让快照变成垃圾场。
