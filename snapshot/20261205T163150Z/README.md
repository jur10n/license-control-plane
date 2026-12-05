# 2026-12-05T16:31:50Z —— 退役前的最后状态

采集对象：`/srv/jur10n` 生产 VPS。采集方式：只读 SSH，47 个文件，0 条错误。

## 机器

| 项 | 值 |
|---|---|
| 发行版 | Ubuntu 22.04 LTS (Jammy) |
| 内核 | `5.15.0-204-generic x86_64` |
| CPU / 内存 | 2 核 / 3.8 GiB（无 swap） |
| 磁盘 | `/dev/vda1` ext4 58 GB，已用 4.0 GB（7%） |
| 内网地址 | `eth0: 10.0.7.2`（公网走 NAT） |
| 应用根目录 | `/srv/jur10n`，69 MB |
| 时区 | UTC |

## 运行中的服务（与本项目相关的）

| 单元 | 状态 | 作用 |
|---|---|---|
| `jur10n-api.service` | running | Fastify API，`User=jur10n`，`ExecStart=/usr/bin/node /srv/jur10n/api/src/server.js` |
| `caddy.service` | running | 公网 80/443，反代 `127.0.0.1:3000`，admin API 在 `127.0.0.1:2019` |
| `sing-box.service` | running | VPN 模块，监听 `*:8443` |
| `ssh.service` | running | `0.0.0.0:22` |
| `unattended-upgrades.service` | running | 自动安全更新 |

`sing-box` 这一项是**扩展实例**：它不参与授权逻辑，是照「旁路服务」这个扩展点接入的独立进程，接入方式见主 [`README.md`](../../README.md#已加入的改造实例vpn-模块)。

完整单元原文见 [`10_services/unit-jur10n-api.txt`](10_services/unit-jur10n-api.txt)（含全部 systemd 加固项：`ProtectSystem=strict`、`NoNewPrivileges=true`、`ReadWritePaths=` 白名单、`UMask=0077`）。

## 端口暴露面

```text
127.0.0.53:53     systemd-resolved（本次内部 DNS）
127.0.0.1:3000    jur10n-api        ← 不对外
127.0.0.1:2019    caddy admin API   ← 不对外
0.0.0.0:22        sshd
*:80 *:443        caddy             ← 唯二公网入口
*:8443            sing-box
```

Node 只监听环回，公网流量必须先过 Caddy——这条边界在 `Caddyfile` 和 `jur10n-api.service` 里各锁了一次。

## 运行时版本

```text
node       v24.21.0
npm        11.19.0
caddy      v2.11.6 h1:sWxeamdlCZvcH4qeDz8bB0mdxgfYTeqV7HxOjXyIRas=
sqlite3    3.37.2
python3    3.10.12
git        2.34.1
docker     (absent)      ← 没有用容器，纯 systemd
nginx      (absent)      ← Caddy 独占 80/443
```

## 配置（非密钥部分）

[`40_app/env-config.txt`](40_app/env-config.txt) 保留了可公开的运行时配置：

```ini
NODE_ENV=production
HOST=127.0.0.1
PORT=3000
SQLITE_DATABASE_PATH=/srv/jur10n/data/app.sqlite3
FILES_ROOT=/srv/jur10n/data/files
DASHBOARD_ORIGIN=https://dashboard.example.com
MIN_FREE_BYTES=268435456        # 256 MiB 写盘保护
MIN_FREE_INODES=128
MAX_FILE_BYTES=67108864         # 64 MiB 单文件上限
CLIENT_TIMESTAMP_WINDOW_MS=60000
CLIENT_HEARTBEAT_TIMEOUT_SECONDS=300
MASTER_SECRET=<REDACTED>
ADMIN_INITIAL_PASSWORD=<REDACTED>
```

这组数值是调过的：`MIN_FREE_BYTES` 与 `MAX_FILE_BYTES` 一起构成了「磁盘写满前先拒绝上传」的护栏。

## 数据库

`data/app.sqlite3`，WAL 模式，schema 26 张表。完整 DDL 见 [`50_schema/schema-app.sqlite3.txt`](50_schema/schema-app.sqlite3.txt)。

按职责分组：

| 域 | 表 | 采集时行数 |
|---|---|---|
| 授权核心 | `license_codes` / `license_bindings` / `license_devices` / `license_keys` | 56 / 39 / 0 / 0 |
| 软件与密钥 | `software_slots` / `software_keys` / `software_variables` / `software_releases` | 3 / 4 / 5 / 0 |
| 客户端会话 | `client_sessions` / `client_nonces` / `nonce_cache` | 4169 / 2 / 0 |
| 数据槽 | `data_slots` / `data_store` / `data_usage` / `data_uploads` | 4 / 2 / 0 / 14 |
| 运营 | `audit_log` / `users` / `sessions` / `settings` | 565 / 2 / 68 / 3 |
| 其它 | `free_users` / `ingest_events` / `integration_clients` / `resource_uploads` / `agent_grants` | 0 / 2 / 0 / 0 / 0 |

`client_sessions` 4169 行对 56 个卡密，说明会话是**短周期+高周转**的（单码登录 + heartbeat 续期），而不是长期驻留。`audit_log` 565 行 / `schema_migrations` 11 行给出了系统的真实运行跨度。

> 行数是规模指标，不含任何一条记录内容。

## 存储

```text
/srv/jur10n/backups     18M   ← 本地备份（含密钥，未采集）
/srv/jur10n/api         17M   ← 部署副本（node_modules 未采集）
/srv/jur10n/data       8.0M   ← SQLite + 上传文件（只统计，不采集）
/srv/jur10n/dashboard  6.5M   ← dist + 历史构建
/srv/jur10n/logs       4.0K
/srv/jur10n/vpn         12K   ← 订阅 yaml（文件名即凭证，已脱敏）
```

`api.previous-*` 有三个历史部署副本（10-02、10-03、10-04），配合 `deploy/release.sh` 的回滚逻辑——每次发布保留上一版目录。

## 重建时只需要补三样东西

1. `MASTER_SECRET`（32 字节随机，丢失则所有软件密钥与卡密失效）
2. 管理员密码（`ADMIN_INITIAL_PASSWORD`，首次登录后强制改）
3. 两个域名的真实值 + DNS 指向

其余全部可从本仓库重建：单元文件、Caddyfile、env 键值、schema、发布脚本。步骤见 [DEPLOYMENT_GUIDE.md](../../DEPLOYMENT_GUIDE.md)。
