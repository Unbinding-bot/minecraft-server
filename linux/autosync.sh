#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

source ./sync-config.sh
SRC="$ROOT"   # the whole server folder syncs - worlds, configs and scripts
acquire_lock autosync || exit 1
trap 'log_event "autosync script exited"; release_lock' EXIT

RCLONE_DIR="$ROOT/rclone"
RCLONE_BIN="$RCLONE_DIR/rclone"
REMOTE_BASE="${SYNC_CONFIG[remote_base]}"
CURRENT_PATH="$REMOTE_BASE/current"

ensure_rclone() {
  if [[ -x "$RCLONE_BIN" ]]; then return; fi
  echo "[rclone] Downloading portable binary..."
  mkdir -p "$RCLONE_DIR"
  ARCH=$(uname -m)
  case "$ARCH" in
    x86_64|amd64) RARCH="amd64" ;;
    aarch64|arm64) RARCH="arm64" ;;
    *) echo "Unsupported arch"; exit 1 ;;
  esac
  TMP="/tmp/rclone-linux.zip"
  curl -fsSL "https://downloads.rclone.org/rclone-current-linux-${RARCH}.zip" -o "$TMP"
  unzip -qo "$TMP" -d /tmp
  EXTRACTED=$(find /tmp -maxdepth 1 -type d -name "rclone-v*" | head -n1 || true)
  mkdir -p "$RCLONE_DIR"
  cp "$EXTRACTED/rclone" "$RCLONE_BIN"
  chmod +x "$RCLONE_BIN"
  rm -rf "$TMP" "$EXTRACTED"
}

test_rclone_config() {
  local remote_name="${REMOTE_BASE%%:*}"
  if ! "$RCLONE_BIN" listremotes 2>/dev/null | grep -q "^${remote_name}:"; then
    echo "rclone remote '${remote_name}' not found. Run: $RCLONE_BIN config"
    exit 1
  fi
}

# Get newest mod time as unix timestamp
newest_local() {
  # `|| true`: head -n1 exits early and SIGPIPEs sort (141) on big trees;
  # pipefail would otherwise kill the whole script after the banner.
  find "$ROOT" -type f \
    ! -path "*/rclone/*" ! -path "*/runtime/*" ! -path "*/playit/*" \
    ! -path "*/cloudflared/*" ! -path "*/logs/*" ! -path "*/cache/*" \
    ! -path "*/libraries/*" ! -path "*/.fabric/*" ! -path "*/crash-reports/*" \
    -printf '%T@\n' 2>/dev/null | LC_ALL=C sort -nr | head -n1 || true
}

newest_remote() {
  local json
  # Missing remote folder is normal on first-ever sync — treat as empty.
  if ! "$RCLONE_BIN" lsjson "$CURRENT_PATH" --files-only -R --max-depth 4 > /tmp/mc-autosync-lsjson.$$ 2>/dev/null; then
    rm -f /tmp/mc-autosync-lsjson.$$
    return 0
  fi
  json=$(cat /tmp/mc-autosync-lsjson.$$)
  rm -f /tmp/mc-autosync-lsjson.$$
  python3 -c '
import sys, json
from datetime import datetime
data = json.load(sys.stdin)
if not data:
    print(0)
else:
    times = []
    for f in data:
        try:
            t = datetime.fromisoformat(f["ModTime"].replace("Z", "+00:00")).timestamp()
            times.append(t)
        except (KeyError, TypeError, ValueError):
            continue
    print(max(times) if times else 0)
' <<< "$json"
}

ensure_rclone
test_rclone_config

echo "=================================================="
echo "     MC-SERVER AUTO-SYNC"
echo "=================================================="
echo "Comparing local vs current/ on Drive..."

LOCAL_TS=$(newest_local)
REMOTE_TS=$(newest_remote)

LOCAL_TS=${LOCAL_TS%.*}   # strip decimals
REMOTE_TS=${REMOTE_TS%.*}

echo ""
if [[ -n "$LOCAL_TS" && "$LOCAL_TS" != "0" ]]; then
  echo "Local newest file : $(date -d "@$LOCAL_TS" "+%Y-%m-%d %H:%M:%S" 2>/dev/null || echo $LOCAL_TS)"
else
  echo "Local newest file : (none)"
  LOCAL_TS=0
fi
if [[ -n "$REMOTE_TS" && "$REMOTE_TS" != "0" ]]; then
  echo "Remote newest file: $(date -d "@$REMOTE_TS" "+%Y-%m-%d %H:%M:%S" 2>/dev/null || echo $REMOTE_TS)"
else
  echo "Remote newest file: (none)"
  REMOTE_TS=0
fi
echo ""

THRESHOLD=120   # 2 minutes

if (( REMOTE_TS > LOCAL_TS + THRESHOLD )); then
  echo "→ Remote is newer. Will PULL (download differences)."
  ACTION="pull"
elif (( LOCAL_TS > REMOTE_TS + THRESHOLD )); then
  echo "→ Local is newer. Will PUSH (upload differences)."
  ACTION="push"
else
  echo "→ Both sides look roughly the same. Nothing to do."
  exit 0
fi

SRC="$ROOT"

if [[ "$ACTION" == "pull" ]]; then
  echo "Previewing non-destructive download; destination-only files will be kept..."
  "$RCLONE_BIN" copy "$CURRENT_PATH" "$SRC" "${EXCLUDES[@]}" --dry-run -P --stats-one-line
  if pgrep -f "fabric-server-launch\.jar" >/dev/null 2>&1 || pgrep -f "server-intermediary\.jar" >/dev/null 2>&1; then
    echo "Server is running – stop it first?"
    read -r -p "[1] Stop server & continue  [2] Cancel: " A
    if [[ "$A" == "1" ]]; then
      [[ -x ./kill_server.sh ]] && ./kill_server.sh
      sleep 2
    else
      echo "Cancelled."; exit 0
    fi
  fi
  read -r -p "Apply this download? [y/N]: " CONFIRM
  [[ "$CONFIRM" =~ ^[Yy]$ ]] || { echo "Cancelled."; exit 0; }
  echo "Downloading missing or changed files from current/ ..."
  "$RCLONE_BIN" copy "$CURRENT_PATH" "$SRC" "${EXCLUDES[@]}" --create-empty-src-dirs -P --stats-one-line
else
  echo "Previewing non-destructive upload; Drive-only files will be kept..."
  "$RCLONE_BIN" copy "$SRC" "$CURRENT_PATH" "${EXCLUDES[@]}" --dry-run -P --stats-one-line
  read -r -p "Apply this upload? [y/N]: " CONFIRM
  [[ "$CONFIRM" =~ ^[Yy]$ ]] || { echo "Cancelled."; exit 0; }
  echo "Uploading missing or changed files to current/ ..."
  "$RCLONE_BIN" copy "$SRC" "$CURRENT_PATH" "${EXCLUDES[@]}" --create-empty-src-dirs -P --stats-one-line
fi

echo "Auto-sync finished successfully."
