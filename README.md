# license-control-plane —— 软件授权控制面

一套自托管的**软件授权 / 激活后台**：卡密、单码登录、机器绑定、IP 策略、心跳保活、远程变量、数据槽快照。
Fastify + SQLite WAL + React 管理台，Caddy 终止 TLS，systemd 直跑（不用容器）。

独立 Linux VPS 上的后台。不是同级 `cfkv` 里的 `ssjj-cookies` Worker，也不是同级 `webpage` 里的公开站。

```text
客户端 / 浏览器
        │ HTTPS
        ▼
Caddy（公网 80/443）
        ├── dashboard 域名 /      → dashboard/dist
        ├── dashboard 域名 /api/* → 127.0.0.1:3000
        └── server 域名 /*        → 127.0.0.1:3000
                    │
                    ▼
Node.js 24 + Fastify + SQLite
```

Node 只监听 `127.0.0.1:3000`。`MASTER_SECRET`、管理员密码、软件密钥和卡密放在服务器的 `/etc/jur10n/jur10n.env`，不要写进这个目录。

## 目录

```text
jur10n-server/
├── server/                 # Fastify API，v1 / v2 客户端协议
│   ├── src/server.js
│   ├── src/db.js
│   ├── src/crypto.js
│   ├── test/
│   └── API.md              # 协议契约
├── dashboard/              # React + Vite 管理台
├── examples/               # PyQt6 v2 客户端
├── deploy/                 # Caddy、systemd、备份、UFW 模板
├── snapshot/               # 生产服务器状态快照（已脱敏，含采集工具）
├── backups/                # 本地 VPS 快照，含密钥，不提交
├── run-pyqt-client.ps1
└── DEPLOYMENT_GUIDE.md     # 从零部署和迁移
```

## 服务器快照（源机器已退役）

原生产机在 2026-12 到期停止续费。退役前做了一次全量只读采集，产物在 [`snapshot/`](snapshot/README.md)：

```text
snapshot/20261205T163150Z/     47 个文件：systemd 单元原文、Caddyfile、端口、包版本、
                               env 配置、SQLite schema + 行数、目录结构、登录面
snapshot/tools/                collect.sh / sanitize.py / run_snapshot.sh，可复现采集
```

采集**不含业务数据与密钥**（DB 只导 schema，`data/` 只统计文件数，密钥值一律 `<REDACTED>`）。这份快照能回答「当初是怎么跑起来的」，也够照着重建一台。

## 安全审计

[`SECURITY-AUDIT.md`](SECURITY-AUDIT.md) 是对同一台机器的一次完整审计（2026-12-06）：按「PHP 危机」暴露的四类共性问题（供应链 / 运行时滞后 / 入口暴露 / 配置失误）逐项对照，含 `npm audit` 明细、补丁清单、暴露面、爆破计数，以及已修 / 未修的分界。

已处置：`fastify 5.12.8`（0 漏洞）、前端依赖去 `latest` 化、112→12 个补丁、fail2ban、初始管理员密码文件移出数据目录。

## 可 DIY 扩展

本项目刻意做成「稳定内核 + 可插拔外围」，而不是一体化黑盒。下列扩展点都不需要改动核心授权逻辑：

| 扩展点 | 位置 | 改动方式 | 生效成本 |
|---|---|---|---|
| 客户端动作 | `server/src/server.js` 的 `ALLOWED_OPS` 与 `/api/v1|v2/client` | 增加一个 `op` 分支即扩一种客户端行为 | 重启服务 + 同步 `API.md` |
| 鉴权与限流策略 | `requireAdmin` / `requireMutation` / `app.loginBuckets` | 调整会话 TTL、IP 策略、每分钟阈值 | 重启服务，或在面板 `/api/admin/security` 热改 |
| 管理台页面 | `dashboard/src/` | 增加路由与页面，复用现有 API | 重新 `build` 并发布 `dist/` |
| 站点与反代 | `deploy/Caddyfile` | 增加站点块、修改响应头、挂载静态目录 | `caddy reload`，无需重建 |
| 运行时边界 | `deploy/*.service.template` | 调整 systemd 加固项与资源限制 | 重启对应服务 |
| 旁路服务 | 新增 systemd 单元 + UFW 规则 | 挂一个与原服务完全解耦的独立进程 | 独立启停，不影响授权面 |

### 已加入的改造实例：VPN 模块

`vpn/` 是对上表**「旁路服务」扩展点**的一次完整落地，已在该机器上实际运行：

```text
sing-box（独立 systemd 单元，TCP/UDP 8443）
  ├── VLESS + Reality（TCP 8443，伪装 TLS 到 www.microsoft.com）
  └── Hysteria2（UDP 8443，自签证书）

Caddy  server.example.com/vpn/*  →  /srv/jur10n/vpn/<token>.yaml（静态直出，no-store）
Fastify GET /api/admin/vpn       →  读 /srv/jur10n/data/vpn/meta.json
Dashboard /vpn 页                →  展示订阅链接、二维码与导入步骤
```

这次改造的边界值得记录：**核心授权代码一行未改**，全部通过「新增一个 systemd 单元 + 一段 Caddyfile 路由 + 一个只读端点 + 一个前端页面」接入。这说明扩展面是成立的，代价也清楚——订阅凭证以文件名承载（见 [`SECURITY-AUDIT.md`](SECURITY-AUDIT.md) D1），这是该实例自身的取舍，不影响内核。

照这个模式再加旁路能力的成本，大致是「一只单元文件 + 一段反代规则 + 一个只读端点」。


## 本地

服务端：

```bash
cd server
npm install
npm test
npm run dev
```

管理台：

```bash
cd dashboard
npm install
npm run dev
```

PyQt 客户端：`run-pyqt-client.ps1`，或先 `pip install -r examples/requirements.txt` 再运行 `examples/pyqt_client.py`。虚拟环境在 `.venv/`。

换机器、换域名或换供应商时，按 [DEPLOYMENT_GUIDE.md](DEPLOYMENT_GUIDE.md) 做。日常改代码、加功能、对接 app、发布与回滚的流程见 [WORKFLOW.md](WORKFLOW.md)（一键发布：`bash deploy/release.sh api|web|all`）。协议细节在 [server/API.md](server/API.md)。

## 公开仓库说明：需要补充的占位符

真实 IP、域名、供应商、凭证已全部抹去（git 历史重写过，提交邮箱换成 GitHub noreply）。部署前把代码和配置里的 `TODO(需要补充)` 占位符全部换成你自己的值：

| 位置 | 要填的内容 |
| --- | --- |
| `vpn/generate.mjs` 顶部 | `SERVER_IP`、`API_DOMAIN` 占位符（推荐写进 gitignored 的 `vpn/values.json` 的 `serverIp`/`apiDomain` 字段） |
| `vpn/deploy.sh` | 创建 gitignored 的 `vpn/deploy.env`：`VPS_IP` / `API_ORIGIN` / `SSH_KEY` |
| `deploy/Caddyfile` | 两个站点域名（本机真实配置放 gitignored 的 `deploy/Caddyfile.local`，`deploy.sh` 会优先使用） |
| `server/src/server.js` | `DASHBOARD_ORIGIN`（建议在服务器 env 里覆盖为你的后台域名） |
| `dashboard/src/App.tsx` | 界面上展示的 API 域名 |
| `server/debug-e2e.mjs` | 用 `BASE_URL` 指向你的 API 域名 |

凭证类（`vpn/values.json`、`vpn/out/`、`server/initial-admin-password`、SQLite 文件、`backups/`）被 `.gitignore` 挡住，永远不入库。
