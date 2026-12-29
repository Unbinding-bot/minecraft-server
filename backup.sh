#!/usr/bin/env bash
# Usage: ./backup.sh loop|final|checkpoint
set -e
cd "$(dirname "$0")"

MODE="${1:-}"
if [[ "$MODE" != "loop" && "$MODE" != "final" && "$MODE" != "checkpoint" ]]; then
  echo "Usage: $0 loop|final|checkpoint"
  exit 1
fi

RCLONE_DIR="./rclone"
RCLONE_BIN="$RCLONE_DIR/rclone"
REMOTE_BASE="gdrive:mc-server"
CURRENT_PATH="$REMOTE_BASE/current"
CHECK_DIR="$REMOTE_BASE/checkpoints"

EXCLUDES=(
  --exclude "logs/**"
  --exclude "crash-reports/**"
  --exclude "cache/**"
  --exclude "libraries/**"
  --exclude ".fabric/**"
  --exclude "squaremap/web/tiles/**"
  --exclude "*.zip"
  --exclude ".tmp_sync/**"
  --exclude "_prev_backup*/**"
  --exclude "runtime/**"
  --exclude "playit/**"
  --exclude "cloudflared/**"
  --exclude "rclone/**"
  --exclude "gdrive.env"
  --exclude ".git/**"
  --exclude "session.lock"
)

ensure_rclone() {
  if [[ -x "$RCLONE_BIN" ]]; then return; fi
  echo "[rclone] Portable binary not found – downloading..."
  mkdir -p "$RCLONE_DIR"
  ARCH=$(uname -m)
  case "$ARCH" in
    x86_64|amd64) RARCH="amd64" ;;
    aarch64|arm64) RARCH="arm64" ;;
    *) echo "Unsupported arch: $ARCH"; exit 1 ;;
  esac
  TMP="/tmp/rclone-linux.zip"
  curl -fsSL "https://downloads.rclone.org/rclone-current-linux-${RARCH}.zip" -o "$TMP"
  unzip -qo "$TMP" -d /tmp
  EXTRACTED=$(find /tmp -maxdepth 1 -type d -name "rclone-v*" | head -n1)
  cp "$EXTRACTED/rclone" "$RCLONE_BIN"
  chmod +x "$RCLONE_BIN"
  rm -rf "$TMP" "$EXTRACTED"
  echo "[rclone] Ready."
}

test_rclone_config() {
  if ! "$RCLONE_BIN" listremotes 2>/dev/null | grep -q "^gdrive:"; then
    echo "rclone remote 'gdrive' not found."
    echo "Run once: ./rclone/rclone config"
    echo "Create a remote named exactly 'gdrive'."
    exit 1
  fi
}

server_path() {
  if [[ -d "./server" ]]; then echo "./server"; else echo "."; fi
}

remove_session_lock() {
  if ! pgrep -f "fabric-server-launch\.jar" >/dev/null 2>&1 && \
     ! pgrep -f "server-intermediary\.jar" >/dev/null 2>&1; then
    rm -f server/world/session.lock world/session.lock 2>/dev/null || true
  fi
}

create_checkpoint() {
  ensure_rclone
  test_rclone_config
  remove_session_lock

  SRC=$(server_path)
  if [[ ! -d "$SRC/world" ]]; then
    echo "[Backup] No world folder – skipping checkpoint."
    return
  fi

  TS=$(date +"%Y-%m-%d_%H-%M")
  DEST="$CHECK_DIR/$TS"

  echo "[Checkpoint] Creating $TS ..."
  "$RCLONE_BIN" sync "$SRC" "$DEST" "${EXCLUDES[@]}" --create-empty-src-dirs -P --stats-one-line

  echo "[Checkpoint] Pruning old checkpoints (keeping 3)..."
  mapfile -t LIST < <("$RCLONE_BIN" lsf "$CHECK_DIR" --dirs-only 2>/dev/null | sort -r)
  if (( ${#LIST[@]} > 3 )); then
    for ((i=3; i<${#LIST[@]}; i++)); do
      D="${LIST[$i]%/}"
      echo "  Deleting old: $D"
      "$RCLONE_BIN" purge "$CHECK_DIR/$D" --quiet 2>/dev/null || true
    done
  fi
  echo "[Checkpoint] Done → $DEST"
}

sync_current() {
  ensure_rclone
  test_rclone_config
  remove_session_lock

  SRC=$(server_path)
  if [[ ! -d "$SRC/world" ]]; then
    echo "[Final] No world folder – skipping."
    return
  fi

  echo "[Final] Syncing to current/ (only changed files)..."
  "$RCLONE_BIN" sync "$SRC" "$CURRENT_PATH" "${EXCLUDES[@]}" --create-empty-src-dirs -P --stats-one-line
  echo "[Final] current/ is now up to date."
}

case "$MODE" in
  loop)
    echo "[Backup] Background checkpoint loop started (every 10 min, keep last 3)."
    while true; do
      sleep 600
      create_checkpoint || echo "[Backup] Checkpoint failed."
    done
    ;;
  final)
    sync_current
    ;;
  checkpoint)
    create_checkpoint
    ;;
esac
