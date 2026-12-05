#!/usr/bin/env bash
# =============================================================================
#  run_snapshot.sh —— 远程采集 → 脱敏 → 落入仓库（一条龙）
#
#  凭据从环境变量读，不出现在命令行参数里，避免落进 shell history / 进程列表：
#    TARGET_HOST   目标 IPv4 或域名
#    TARGET_PORT   SSH 端口（默认 22）
#    TARGET_USER   SSH 用户（默认 root）
#    TARGET_PASS   密码（与 TARGET_KEY 二选一）
#    TARGET_KEY    私钥文件绝对路径（推荐）
#    APP_ROOT      应用根目录（默认 /srv/jur10n）
#    SERVICE       systemd 服务名（默认 starlight-api）
#    REPO_DIR      本地仓库目录（默认 <本脚本上级>/_snapshot_src/jur10n-server）
#
#  用法：
#    TARGET_HOST=1.2.3.4 TARGET_PORT=22022 TARGET_USER=root \
#      TARGET_KEY=/c/Users/Administrator/.ssh/id_ed25519 bash run_snapshot.sh
# =============================================================================
set -euo pipefail

: "${TARGET_HOST:?需要 TARGET_HOST}"
TARGET_PORT="${TARGET_PORT:-22}"
TARGET_USER="${TARGET_USER:-root}"
APP_ROOT="${APP_ROOT:-/srv/jur10n}"
SERVICE="${SERVICE:-starlight-api}"
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO_DIR="${REPO_DIR:-$(cd "$HERE/.." && pwd)/_snapshot_src/jur10n-server}"
WORK="$HERE/_work"
mkdir -p "$WORK"

SSH_OPTS=()
SCP_OPTS=()
for o in "StrictHostKeyChecking=accept-new" "ConnectTimeout=20" \
         "ServerAliveInterval=15" "ServerAliveCountMax=4" "LogLevel=ERROR"; do
  SSH_OPTS+=(-o "$o")
  SCP_OPTS+=(-o "$o")
done
SSH_OPTS+=(-p "$TARGET_PORT")
SCP_OPTS+=(-P "$TARGET_PORT")

if [ -n "${TARGET_KEY:-}" ]; then
  SSH_OPTS+=(-i "$TARGET_KEY" -o IdentitiesOnly=yes)
  SCP_OPTS+=(-i "$TARGET_KEY" -o IdentitiesOnly=yes)
  echo "[auth] 私钥模式：$TARGET_KEY"
elif [ -n "${TARGET_PASS:-}" ]; then
  printf '%s' "$TARGET_PASS" > "$WORK/.pass"; chmod 600 "$WORK/.pass"
  printf '#!/bin/sh\ncat "%s/.pass"\n' "$WORK" > "$WORK/.askpass.sh"; chmod 700 "$WORK/.askpass.sh"
  export SSH_ASKPASS="$WORK/.askpass.sh" SSH_ASKPASS_REQUIRE=force DISPLAY=:0
  for o in "PreferredAuthentications=password,keyboard-interactive" "PubkeyAuthentication=no" \
           "NumberOfPasswordPrompts=1"; do
    SSH_OPTS+=(-o "$o"); SCP_OPTS+=(-o "$o")
  done
  echo "[auth] 密码模式（SSH_ASKPASS 注入，不落命令行）"
else
  echo "[auth] 未提供 TARGET_KEY / TARGET_PASS" >&2; exit 2
fi

DEST="$TARGET_USER@$TARGET_HOST"

echo "[1/5] 连通性探测"
ssh "${SSH_OPTS[@]}" "$DEST" 'echo OK; uname -srm; id -un' | sed 's/^/      /'

echo "[2/5] 上传采集脚本"
scp "${SCP_OPTS[@]}" "$HERE/collect.sh" "$DEST:/tmp/collect-jur10n.sh" >/dev/null
ssh "${SSH_OPTS[@]}" "$DEST" 'chmod +x /tmp/collect-jur10n.sh && bash -n /tmp/collect-jur10n.sh && echo SYNTAX_OK' | sed 's/^/      /'

echo "[3/5] 执行采集（只读，不改被采集机）"
OUT=$(ssh "${SSH_OPTS[@]}" "$DEST" "bash /tmp/collect-jur10n.sh '$APP_ROOT' '$SERVICE'")
printf '%s\n' "$OUT" | sed 's/^/      /'
REMOTE_TAR=$(printf '%s\n' "$OUT" | sed -n 's/^SNAPSHOT=//p' | tail -1)
[ -n "$REMOTE_TAR" ] || { echo "未拿到快照路径" >&2; exit 3; }

echo "[4/5] 下载 $REMOTE_TAR"
scp "${SCP_OPTS[@]}" "$DEST:$REMOTE_TAR" "$WORK/snapshot.tar.gz" >/dev/null
ls -lh "$WORK/snapshot.tar.gz" | sed 's/^/      /'
ssh "${SSH_OPTS[@]}" "$DEST" "rm -f '$REMOTE_TAR' /tmp/collect-jur10n.sh" || true

echo "[5/5] 解包 + 本地二次脱敏"
rm -rf "$WORK/unpacked"; mkdir -p "$WORK/unpacked"
tar -xzf "$WORK/snapshot.tar.gz" -C "$WORK/unpacked"
SNAP_DIR=$(find "$WORK/unpacked" -maxdepth 1 -type d -name 'jur10n-snapshot-*' | head -1)
python "$HERE/sanitize.py" "$SNAP_DIR"

STAMP=$(basename "$SNAP_DIR" | sed 's/^jur10n-snapshot-//')
TARGET="$REPO_DIR/snapshot/$STAMP"
mkdir -p "$REPO_DIR/snapshot"
rm -rf "$TARGET"; cp -r "$SNAP_DIR" "$TARGET"
echo "      落盘：$TARGET"
echo -n "      文件数: "; find "$TARGET" -type f | wc -l

rm -f "$WORK/.pass" "$WORK/.askpass.sh"
echo "完成。人工过一遍 $TARGET，再 git add / commit / push。"
