#!/usr/bin/env bash
# =============================================================================
#  collect.sh —— 服务器状态快照采集器（只读，不修改被采集机器）
#  用法（在目标机上执行，root 或带 NOPASSWD sudo）：
#     bash collect.sh [APP_ROOT] [SERVICE_NAME]
#  产物：/tmp/jur10n-snapshot-<UTC时间>.tar.gz
#
#  脱敏分工（重要）：
#    本脚本只做**第一层**：抹掉配置文件里的密钥值（MASTER_SECRET 之类）。
#    它**不**碰 IP、不碰域名、不碰版本号 —— 那些交给本地 sanitize.py 按上下文精确处理，
#    否则 "0ubuntu0.24.04.1" 这种版本串会被误认成 IP 打成马赛克。
# =============================================================================
set -u

APP_ROOT="${1:-/srv/jur10n}"
SERVICE="${2:-jur10n-api}"
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
OUT="/tmp/jur10n-snapshot-${STAMP}"
mkdir -p "$OUT"/{00_meta,10_services,20_network,30_packages,40_app,50_schema,60_storage,70_security}
ERR="$OUT/_errors.log"
: > "$ERR"

run() { local dest="$1"; shift; { "$@" ; } >"$dest" 2>>"$ERR" || echo "[FAIL] $*" >>"$ERR"; }
sh1() { local dest="$1" cmd="$2"; { bash -c "$cmd"; } >"$dest" 2>>"$ERR" || echo "[FAIL] $cmd" >>"$ERR"; }

SECRET_KEY_RE='(PASSWORD|PASSWD|SECRET|TOKEN|APIKEY|API_KEY|CREDENTIAL|PRIVATE_KEY|PRIVKEY|MASTER_KEY|SESSION_KEY)'

redact_unit() {
  sed -E "s/^(Environment=[A-Za-z0-9_]*${SECRET_KEY_RE}[A-Za-z0-9_]*=).*/\1<REDACTED>/I"
}

echo "== 00_meta =="
run "$OUT/00_meta/uname.txt"      uname -a
run "$OUT/00_meta/os-release.txt" cat /etc/os-release
run "$OUT/00_meta/uptime.txt"     uptime
run "$OUT/00_meta/date.txt"       date -u
run "$OUT/00_meta/cpu-mem.txt"    bash -c 'nproc; free -h'
run "$OUT/00_meta/cloud-init.txt" bash -c 'cloud-init --version 2>/dev/null; ls /etc/cloud 2>/dev/null'

echo "== 10_services =="
sh1 "$OUT/10_services/running.txt"  "systemctl list-units --type=service --state=running --no-pager --no-legend"
sh1 "$OUT/10_services/enabled.txt"  "systemctl list-unit-files --state=enabled --no-pager --no-legend"
sh1 "$OUT/10_services/timers.txt"   "systemctl list-timers --all --no-pager"
sh1 "$OUT/10_services/failed.txt"   "systemctl --failed --no-pager"
sh1 "$OUT/10_services/unit-files.txt" "systemctl list-unit-files --no-pager --no-legend | grep -Ei 'jur10n|starlight|caddy|docker|sing|vpn|node' || true"
sh1 "$OUT/10_services/cron-root.txt" "crontab -l 2>/dev/null || true"
sh1 "$OUT/10_services/cron-d.txt"    "ls -la /etc/cron.d 2>/dev/null; for f in /etc/cron.d/*; do [ -f \"\$f\" ] && { echo \"### \$f\"; cat \"\$f\"; }; done 2>/dev/null || true"
sh1 "$OUT/10_services/cron-user.txt" "for u in root jur10n; do echo \"### \$u\"; crontab -u \$u -l 2>/dev/null || true; done"

for u in "$SERVICE" caddy sing-box; do
  { systemctl cat "$u" 2>/dev/null | redact_unit; } > "$OUT/10_services/unit-${u}.txt" 2>>"$ERR" || true
done

echo "== 20_network =="
sh1 "$OUT/20_network/listen.txt"   "ss -tlnp 2>/dev/null || netstat -tlnp 2>/dev/null"
sh1 "$OUT/20_network/ports.txt"    "ss -tulnp 2>/dev/null | head -80"
sh1 "$OUT/20_network/ufw.txt"      "ufw status verbose 2>/dev/null || true"
sh1 "$OUT/20_network/iptables.txt" "iptables-save 2>/dev/null | head -200 || true"
sh1 "$OUT/20_network/ip.txt"       "ip -br addr 2>/dev/null; ip route 2>/dev/null"
sh1 "$OUT/20_network/ssh-config.txt" "grep -Ev '^[[:space:]]*#' /etc/ssh/sshd_config 2>/dev/null | grep -Ev '^[[:space:]]*$' || true"
sh1 "$OUT/20_network/ssh-conf-d.txt" "ls -la /etc/ssh/sshd_config.d 2>/dev/null; for f in /etc/ssh/sshd_config.d/*; do [ -f \"\$f\" ] && { echo \"### \$f\"; cat \"\$f\"; }; done 2>/dev/null || true"
for f in /etc/caddy/Caddyfile /etc/nginx/nginx.conf; do
  [ -e "$f" ] && { cat "$f" > "$OUT/20_network/$(basename "$f").txt" 2>>"$ERR" || true; }
done

echo "== 30_packages =="
sh1 "$OUT/30_packages/dpkg.txt"     "dpkg -l 2>/dev/null | awk '\$1==\"ii\"{print \$2, \$3}' || true"
sh1 "$OUT/30_packages/held.txt"     "apt-mark showhold 2>/dev/null || true"
sh1 "$OUT/30_packages/versions.txt" "for c in node npm python3 docker docker-compose caddy sqlite3 git openssl nginx sing-box; do printf '%-16s' \$c; command -v \$c >/dev/null && \$c --version 2>&1 | head -1 || echo '(absent)'; done"
sh1 "$OUT/30_packages/docker.txt"   "docker ps -a --format '{{.Names}} | {{.Image}} | {{.Status}} | {{.Ports}}' 2>/dev/null || true"
sh1 "$OUT/30_packages/docker-images.txt" "docker images --format '{{.Repository}}:{{.Tag}} {{.Size}}' 2>/dev/null || true"
sh1 "$OUT/30_packages/docker-volumes.txt" "docker volume ls 2>/dev/null || true"
sh1 "$OUT/30_packages/docker-compose-files.txt" "find /srv /opt -maxdepth 3 -name 'docker-compose*.y*ml' 2>/dev/null || true"

echo "== 40_app =="
sh1 "$OUT/40_app/tree.txt"      "find '$APP_ROOT' -maxdepth 3 -not -path '*/node_modules/*' -not -path '*/data/*' -not -name '*.sqlite3*' -printf '%y %10s %p\n' 2>/dev/null | sort -k3 | head -500"
sh1 "$OUT/40_app/du.txt"        "du -sh '$APP_ROOT'/* 2>/dev/null; echo '---'; du -sh '$APP_ROOT' 2>/dev/null"
sh1 "$OUT/40_app/etc-jur10n.txt" "ls -la /etc/jur10n 2>/dev/null; echo '--- files (mode/owner/size, no content) ---'; find /etc/jur10n -maxdepth 2 -type f -printf '%m %u:%g %10s %p\n' 2>/dev/null || true"
sh1 "$OUT/40_app/env-config.txt" "for f in /etc/jur10n/*.env '$APP_ROOT/.env' '$APP_ROOT/api/.env'; do [ -f \"\$f\" ] && { echo \"### \$f\"; awk -F= '/^[A-Za-z0-9_]+=/ { if (\$1 ~ /PASSWORD|PASSWD|SECRET|TOKEN|APIKEY|API_KEY|CREDENTIAL|PRIVATE_KEY|MASTER_KEY|SESSION/) print \$1 \"=<REDACTED>\"; else print \$0 }' \"\$f\"; }; done 2>/dev/null || true"
sh1 "$OUT/40_app/package-json.txt" "for f in '$APP_ROOT/api/package.json' '$APP_ROOT/dashboard/package.json'; do [ -f \"\$f\" ] && { echo \"### \$f\"; cat \"\$f\"; }; done 2>/dev/null || true"
sh1 "$OUT/40_app/git-head.txt"  "for d in '$APP_ROOT/api' '$APP_ROOT/dashboard'; do [ -d \"\$d/.git\" ] && { echo \"### \$d\"; git -C \"\$d\" log -1 --format='%H %ad %s' 2>/dev/null; }; done 2>/dev/null || true"
sh1 "$OUT/40_app/deploy-artifacts.txt" "ls -la '$APP_ROOT/dashboard' 2>/dev/null | head -12; echo '--- api ---'; ls -la '$APP_ROOT/api' 2>/dev/null | head -12; echo '--- logs ---'; ls -la '$APP_ROOT/logs' 2>/dev/null | head -6"

echo "== 50_schema （只导 schema，不导数据）=="
if command -v sqlite3 >/dev/null 2>&1; then
  for db in "$APP_ROOT"/data/*.sqlite3; do
    [ -f "$db" ] || continue
    name="$(basename "$db")"
    { echo "### $db"; echo "-- tables/indexes/triggers/views only, zero rows --";
      sqlite3 "$db" ".schema" 2>/dev/null;
      echo "-- row counts --";
      for t in $(sqlite3 "$db" "select name from sqlite_master where type='table' and name not like 'sqlite_%';" 2>/dev/null); do
        printf "%-44s %s\n" "$t" "$(sqlite3 "$db" "select count(*) from \"$t\";" 2>/dev/null)";
      done; } > "$OUT/50_schema/schema-${name}.txt" 2>>"$ERR"
  done
else
  echo "sqlite3 not installed on target" > "$OUT/50_schema/_note.txt"
fi

echo "== 60_storage =="
sh1 "$OUT/60_storage/df.txt"  "df -hT"
sh1 "$OUT/60_storage/inodes.txt" "df -i"
sh1 "$OUT/60_storage/data-dir.txt" "find '$APP_ROOT/data' -maxdepth 2 -type d -printf '%p\n' 2>/dev/null | head -50; echo '--- file count (names omitted) ---'; find '$APP_ROOT/data' -type f 2>/dev/null | wc -l; echo '--- per-dir size ---'; du -sh '$APP_ROOT/data/'* 2>/dev/null"

echo "== 70_security =="
sh1 "$OUT/70_security/users.txt"    "getent passwd | awk -F: '\$3>=1000 || \$3==0 {print \$1, \$3, \$6, \$7}'"
sh1 "$OUT/70_security/sudoers.txt"  "ls -la /etc/sudoers.d 2>/dev/null; for f in /etc/sudoers.d/*; do [ -f \"\$f\" ] && { echo \"### \$f\"; cat \"\$f\"; }; done 2>/dev/null || true"
sh1 "$OUT/70_security/auth-log-tail.txt" "last -n 15 2>/dev/null | head -18"

TAR="/tmp/jur10n-snapshot-${STAMP}.tar.gz"
tar -czf "$TAR" -C /tmp "jur10n-snapshot-${STAMP}" 2>>"$ERR"
chmod 600 "$TAR"
echo "SNAPSHOT=$TAR"
echo "SIZE=$(du -h "$TAR" | cut -f1)"
echo "FILES=$(find "$OUT" -type f | wc -l)"
echo "ERRORS=$(wc -l < "$ERR")"
