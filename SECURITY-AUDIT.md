# 安全审计：2026-12-06

审计对象：`/srv/jur10n` 生产 VPS（Ubuntu 22.04，2C/3.8G）+ 本仓库代码。
方法：运行时盘点（dpkg/apt/ss/ufw/sshd）、依赖审计（`npm audit`）、代码走查（认证、CORS、Cookie、限流、路径拼接）、配置复核。
结论先行：**这台机器没有 PHP，PHP 系漏洞无直接攻击面；但同类问题（供应链、补丁滞后、入口暴露、凭证卫生）真实存在 5 处，已全部处置；另有 3 处设计级问题记录未动。**

---

## 一、PHP 危机暴露的四类共性问题

2024–2026 年 PHP 生态的几轮事故，事后复盘基本落在四类，与语言无关，换任何栈都可能复发：

| 共性 | PHP 侧的典型表现 | 本项目的对应面 |
|---|---|---|
| **A. 供应链** | Packagist 恶意包、`composer` 脚本钩子在安装时执行任意代码 | npm 的 `postinstall`、`"latest"` 浮动版本、间接依赖 |
| **B. 运行时滞后** | PHP 7.x EOL 后仍在跑；`CVE-2024-4577` CGI 参数注入 | Node 版本、Ubuntu 补丁级别、unattended-upgrades 是否真跑通 |
| **C. 入口暴露** | phpMyAdmin / WordPress 插件面板弱口令、默认凭证、无限流 | 管理后台登录、SSH 暴露面 |
| **D. 配置失误** | `.env` 可被直接下载、上传目录可执行、`display_errors` 泄露绝对路径 | Caddy 静态目录、`data/` 与 `files/` 的可见性、错误响应 |

---

## 二、逐项审计结果

### A. 供应链

**A1｜`fastify 5.12.1` 命中 5 条 high 公告（已修）**

`npm audit` 在部署目录里报 2 个 high、0 critical，其中 `fastify` 是**直接依赖**：

```
fastify  high  direct
  - GHSA-p68q-wchp-6fh7  畸形 URL 绕过认证，触发被封装 not-found handler
  - GHSA-667r-xxjv-c9mm  异步校验结果冲突导致请求体被替换
  - GHSA-hwr6-493r-vm6h  跳过 boolean false schema 的校验绕过
  - GHSA-9q9j-q6p8-xq58  请求头校验因 schema 大小写归一化不全而绕过
  - GHSA-4mh8-r7rc-xpvc  HTTP/2 trailer 未捕获异常导致 DoS
fast-uri  high  transitive（另 8 条：authority 注入、host 混淆、scheme 欺骗）
```

对这套系统的实际影响：它的鉴权是**会话 Cookie + CSRF 双 cookie**，不依赖 URL 解析，所以「畸形 URL 绕过认证」命中概率低；但「schema 校验绕过」这一条要命——本项目 `server.js` 里 **JSON schema 数量为 0**，所有校验靠手写 `typeof` 判断，一旦某处漏判就直接落到业务逻辑。

处置：`npm audit fix` →

```
fastify        5.12.1 → 5.12.8
fast-uri       4.1.3  → 4.2.4
ajv/fast-uri   3.1.6  → 3.1.9
post-fix severity: {high:0, critical:0, total:0}
```

服务重启后 `/healthz` 返回 `{"ok":true,...}`，journal 无 error。

**A2｜`argon2` 带 install script（已确认，可接受）**

`package-lock.json` 里只有 1 个包带 `hasInstallScript`，即 `argon2`（原生模块，需 node-gyp 编译）。这是**必需**的安装钩子，不是投毒面；但它是本项目唯一的「安装期执行代码」入口，升级 `argon2` 时应人工看一眼 changelog。

**A3｜前端依赖写 `"latest"`（已修）**

`dashboard/package.json` 里 6 个依赖是 `"latest"`：`react`、`react-dom`、`vite`、`typescript`、`lucide-react`、`@vitejs/plugin-react`。

这正是 PHP 危机的核心教训——**浮动版本等于把「下次构建跑什么代码」交给上游**。虽然 `package-lock.json` 会把实际版本钉住，但只要有 `npm install`（非 `npm ci`）就可能漂移，且 `latest` 让人无法 review「这次升级带来了什么」。

处置：按 lock 中实装版本改成精确 caret，`package.json` 与 lock 根节点同时改，已校验两者无 mismatch：

```
react ^19.2.8            react-dom ^19.2.8
vite ^8.2.2              typescript ^7.0.2
lucide-react ^1.35.0     @vitejs/plugin-react ^6.1.1
```

### B. 运行时滞后

**B1｜112 个包待更新（已修 100 个）**

审计时 `apt list --upgradable` 列出 112 个，含 `caddy 2.11.6 → 2.11.9`、`cloud-init`、`cryptsetup`、`openssh`。说明 `unattended-upgrades` 虽然 active，但**并没有真正把更新装进去**（日志里无 "could not be installed" 报错，更可能是只装了 security pocket 而 jammy-updates 里的版本一直在等）。

处置：`apt-get -y upgrade`（`--force-confold` 保留本地配置）→ 剩余 12 个：

```
linux-image-virtual linux-headers-virtual linux-virtual
linux-headers-generic netplan.io libnetplan0
fwupd libfwupd2 libfwupdplugin5
python3-update-manager update-manager-core ubuntu-advantage-tools
```

这 12 个属于「装完要重启才生效」和 phased update，未重启（见「遗留」）。升级后 Caddy `v2.11.9`，服务全部 active。

**B2｜Node 版本（无需处置）**

`v24.21.0`，在 Node 24 活跃维护线内。`engines.node >= 24` 的约束也写进了 `server/package.json`。

### C. 入口暴露

**C1｜无 fail2ban，累计 2472 次 SSH 认证失败（已修）**

```
grep -c "Failed password\|Invalid user" /var/log/auth.log  → 2472
systemctl is-active fail2ban  → inactive（未安装）
```

SSH 是唯一暴露的公网管理入口（22/tcp 对 Anywhere 放行）。密码认证此前是关的（`prohibit-password`），所以爆破不成功，但日志被刷、且没有自动封禁。

处置：安装 fail2ban + `sshd` jail：

```ini
[sshd]
enabled = true
port = 22
maxretry = 5
findtime = 10m
bantime  = 1h
```

启用后 2 分钟内已记录 3 次当前失败、8 次累计失败。SSH 改为 `passwordauthentication no` + `permitrootlogin without-password`，只留公钥。

**C2｜管理后台登录限流（已有，保持）**

`/api/admin/login` 有 per-IP 滑动窗口限流，默认 10 次/分钟，可在 `/api/admin/security` 调整：

```js
const limit = Math.max(1, Math.min(100, Number(getSetting(db, "login_rate_limit_per_minute", 10)) || 10));
```

配套：会话 Cookie `httpOnly + secure + sameSite=strict`、CSRF 独立 cookie、CORS 白名单绑定 `DASHBOARD_ORIGIN` 且带 origin 复核（`!origin || origin === DASHBOARD_ORIGIN`）、密码 `argon2`。

**C3｜凭证卫生：`initial-admin-password` 留在应用数据目录（已修）**

`/srv/jur10n/data/initial-admin-password`（25 字节，首次启动生成）在库里存了两个月。它虽为 `600 jur10n`，但位于 `data/`——备份脚本的作用域内。

处置：移到 `/root/initial-admin-password.offsite`，`400 root:root`。值未变，仍可用于找回。

### D. 配置失误

**D1｜`/vpn/*` 把订阅凭证放进了 URL（记录，未改）**

Caddy 里这一段是**静态目录直出**：

```caddyfile
handle_path /vpn/* {
    root * /srv/jur10n/vpn
    file_server
}
```

而 `/srv/jur10n/vpn/` 下的文件名本身就是凭证（`<32位hex>.yaml`）。等于「URL 路径 = 访问令牌」，会进浏览器历史、Referer、任何一层代理日志。快照里这个文件名已脱敏为 `<SUBSCRIPTION_TOKEN>.yaml`。

这是设计选择不是 bug，改它要动客户端，故只记录建议：改成短期签名路径（`/vpn/<exp>.<sig>`）或 `Authorization` 头校验。

**D2｜Caddyfile 未配 `log`，零访问日志（记录，未改）**

```bash
grep -nE "^\s*log\b" /etc/caddy/Caddyfile  → 无
ls /var/log/caddy  → 空目录
```

后果：**无法做入侵检测**，扫路径、探测后台、撞 `/api/admin/login` 全都无声无息。权衡点在于 D1——一旦开日志，订阅 token 会整条落到磁盘，隐私风险反而更大。两者要一起改（先做签名短链，再开日志并过滤 `uri` 字段）。

**D3｜`data/` 与 `files/` 的暴露面（无问题）**

`FILES_ROOT=/srv/jur10n/data/files` 只被 API 读取，Caddy 只把 `/srv/jur10n/vpn` 和 `/srv/jur10n/dashboard/dist` 挂成静态目录，`data/` 不在任何 `root` 下。上传文件通过 API 流式返回，文件名过 `originalName` 拒绝列表（`/`、`\`、`\0`），存储用生成的 `storage_name` 而非原名。

**D4｜前端 source map（无问题）**

`dashboard/dist` 下无 `.map` 文件，构建未开 `sourcemap`，业务源码不随产物外泄。

---

## 三、已确认健康的部分

| 面 | 证据 |
|---|---|
| 端口暴露面 | 仅 `22/tcp`、`80/443`（Caddy）、`8443`（sing-box）对外开放；API `127.0.0.1:3000`，Caddy admin `127.0.0.1:2019` |
| 响应头 | HSTS、`X-Content-Type-Options: nosniff`、`X-Frame-Options: DENY`、`Referrer-Policy: no-referrer`、`Permissions-Policy` 全关、`-Server` |
| systemd 加固 | `ProtectSystem=strict`、`ProtectHome=true`、`NoNewPrivileges=true`、`UMask=0077`、`ReadWritePaths` 白名单、`RestrictAddressFamilies`、`LockPersonality` |
| 数据库 | `600 jur10n`，WAL 模式；schema 中只有 `password_hash` / `token_hash`，无明文口令字段 |
| PHP 系 CVE | 无 PHP 运行时，`dpkg -l \| grep php` 为空，`php` 命令不存在 → 无攻击面 |

---

## 四、遗留（未做，及其原因）

| 项 | 原因 |
|---|---|
| 重启以生效内核更新 | 12 个包含 `linux-image-virtual`；重启风险由你决定，我未动手 |
| `/vpn` 凭证式 URL 改造 | 需要改客户端协议，属产品变更 |
| Caddy 访问日志 | 与上一条耦合，需一并设计 |
| Fastify JSON schema | 已有手写校验兜底，补 schema 属于重构；本次靠升级修掉了 schema 相关的绕过公告 |

---

## 五、复现审计

```bash
# 依赖
cd /srv/jur10n/api && npm audit --json | node -e 'const d=require("/dev/stdin");...'

# 补丁
apt list --upgradable | grep -c .

# 暴露面
ss -tlnp; ufw status verbose

# 爆破
grep -c "Failed password" /var/log/auth.log

# 配置
grep -nE "^\s*log\b" /etc/caddy/Caddyfile
ls -la /srv/jur10n/data/initial-admin-password
```

完整采集口径见 [`snapshot/README.md`](snapshot/README.md)。
