#!/usr/bin/env python3
"""sanitize.py —— 本地二次脱敏：把快照目录里的残留敏感信息抹平。

用法:
    python sanitize.py <snapshot_dir>
    SANITIZE_DOMAIN_MAP="server.real.tld=server.example.com,dashboard.real.tld=dashboard.example.com" \
        python sanitize.py <snapshot_dir>

设计教训（第一版踩过的坑，这里全部修掉）:
  * **不要**无差别替换 IPv4 —— "0ubuntu0.24.04.1" 会被当成 4 段 IP 打码，把包版本号毁掉。
    现在只替换「公网 IP」且要求前后不是字母数字/点号（词边界严格）。
  * **不要**无差别替换长 hex / base64 —— Caddy 的 `v2.11.6 h1:sWxe...` 是构建哈希，不是密钥。
    现在只抹 PEM 私钥块、JWT、以及带明显前缀的令牌（sk-/ghp_/AKIA/xox）。
  * 域名按调用方给的映射表替换，保证 server/dashboard 两个域名不会被压成同一个占位符。
"""
import os
import re
import sys
from pathlib import Path

PRIVATE_NETS = ("0.", "127.", "10.", "172.16.", "172.17.", "172.18.", "172.19.", "172.2",
                "172.30.", "172.31.", "169.254.", "192.168.", "224.", "239.", "255.")
RESERVED_DOC = ("203.0.113.", "198.51.100.", "192.0.2.")

# 只把这些键名视为「值必须抹掉」
SENSITIVE_KEY = re.compile(
    r"(?i)(password|passwd|secret|token|api[_-]?key|apikey|credential|master[_-]?key|"
    r"private[_-]?key|session[_-]?key|cookie|dsn)"
)

KV = re.compile(r"(?im)^(\s*[\w.\-]{1,48}\s*[:=]\s*)(\S.*)$")
JSON_KV = re.compile(r'(?i)("[\w.\-]{1,48}"\s*:\s*")([^"]{1,200})(")')

UUID = re.compile(r"\b[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\b")
JWT = re.compile(r"\beyJ[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{5,}\b")
PREFIXED = re.compile(r"\b(sk-[A-Za-z0-9_\-]{16,}|ghp_[A-Za-z0-9]{20,}|gho_[A-Za-z0-9]{20,}|"
                      r"github_pat_[A-Za-z0-9_]{20,}|AKIA[0-9A-Z]{16}|xox[baprs]-[A-Za-z0-9\-]{10,})")
EMAIL = re.compile(r"\b[\w.+\-]{1,64}@[\w\-]+(?:\.[\w\-]+)+\.(com|net|org|cn|io|dev|top|xyz|cc)\b")
PRIVKEY = re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----.*?-----END [A-Z ]*PRIVATE KEY-----", re.S)
# VPN/订阅类「令牌即文件名」：32~64 位 hex + 数据文件后缀
TOKEN_FILENAME = re.compile(r"\b[0-9a-fA-F]{24,64}\.(yaml|yml|json|txt|conf)\b")

# 严格边界：前面不能是字母/数字/点/冒号/短横，后面不能是数字/点/短横
IPV4 = re.compile(r"(?<![A-Za-z0-9.:\-])(?:\d{1,3}\.){3}\d{1,3}(?![0-9.\-])")

TEXT_EXT = {".txt", ".md", ".json", ".conf", ".env", ".sh", ".yml", ".yaml", ".service",
            ".log", ".ini", ".cfg", ".toml", ".py", ".js", ".mjs", ".ts", ".html", ".css"}


def load_map():
    raw = os.environ.get("SANITIZE_DOMAIN_MAP", "").strip()
    m = {}
    for pair in raw.split(","):
        if "=" in pair:
            k, v = pair.split("=", 1)
            m[k.strip().lower()] = v.strip()
    return m


DOMAIN_MAP = load_map()


def ip_sub(m):
    ip = m.group(0)
    parts = ip.split(".")
    if any(int(p) > 255 for p in parts):
        return ip                      # 不是合法 IP，是版本号片段
    if ip.startswith(PRIVATE_NETS) or ip.startswith(RESERVED_DOC):
        return ip                      # 内网 / 环回 / 已占位，保留
    return "203.0.113.10"


def dom_sub_factory():
    # 从所有映射键的长域名开始匹配，避免 "real.tld" 抢先吃掉 "server.real.tld"
    keys = sorted(DOMAIN_MAP.keys(), key=len, reverse=True)
    if not keys:
        return None
    pattern = re.compile(r"(?<![A-Za-z0-9.\-])(" + "|".join(re.escape(k) for k in keys)
                         + r")(?![A-Za-z0-9.\-])", re.I)

    def sub(m):
        return DOMAIN_MAP[m.group(1).lower()]
    return pattern.sub, sub


def sanitize_text(s: str, dom_sub) -> str:
    s = PRIVKEY.sub("<REDACTED_PRIVATE_KEY_BLOCK>", s)

    def kv(m):
        if SENSITIVE_KEY.search(m.group(1)) and "<REDACTED" not in m.group(2):
            return m.group(1) + "<REDACTED>"
        return m.group(0)

    s = KV.sub(kv, s)

    def jkv(m):
        if SENSITIVE_KEY.search(m.group(1)) and "<REDACTED" not in m.group(2):
            return m.group(1) + "<REDACTED>" + m.group(3)
        return m.group(0)

    s = JSON_KV.sub(jkv, s)
    s = TOKEN_FILENAME.sub(r"<SUBSCRIPTION_TOKEN>.\1", s)
    s = JWT.sub("<REDACTED_JWT>", s)
    s = PREFIXED.sub("<REDACTED_TOKEN>", s)
    s = EMAIL.sub("user@example.com", s)
    s = IPV4.sub(ip_sub, s)
    if dom_sub:
        s = dom_sub[0](dom_sub[1], s)
    return s


def main():
    root = Path(sys.argv[1])
    dom = dom_sub_factory()
    changed = 0
    for p in root.rglob("*"):
        if not p.is_file():
            continue
        if p.suffix.lower() not in TEXT_EXT and p.name not in ("Caddyfile", "sshd_config"):
            continue
        try:
            raw = p.read_bytes()
            if b"\x00" in raw[:2048]:
                continue
            s = raw.decode("utf-8", "replace")
        except Exception:
            continue
        out = sanitize_text(s, dom)
        if out != s:
            p.write_text(out, encoding="utf-8")
            changed += 1
    print(f"sanitized files: {changed} (domain map: {len(DOMAIN_MAP)} rules)")


if __name__ == "__main__":
    main()
