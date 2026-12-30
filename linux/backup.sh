#!/usr/bin/env bash
# Usage: ./backup.sh loop|final|checkpoint
set -e
cd "$(dirname "$0")"

MODE="${1:-}"
if [[ "$MODE" != "loop" && "$MODE" != "final" && "$MODE" != "checkpoint" ]]; then
  echo "Usage: $0 loop|final|checkpoint"
  exit 1
fi

source ./sync-config.sh
SRC="$ROOT"   # whole server folder: worlds, configs, scripts
acquire_lock backup || exit 1
trap 'log_event "backup script exited"; release_lock' EXIT

RCLONE_DIR="$ROOT/rclone"
RCLONE_BIN="$RCLONE_DIR/rclone"
REMOTE_BASE="${SYNC_CONFIG[remote_base]}"
CURRENT_PATH="$REMOTE_BASE/current"
CHECK_DIR="$REMOTE_BASE/checkpoints"
INTERVAL_MIN=$(int_setting backup.interval_minutes 10)
RETENTION=$(int_setting backup.retention_count 3)
INTERVAL_SECS=$(( INTERVAL_MIN * 60 ))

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
  mkdir -p "$RCLONE_DIR"
  cp "$EXTRACTED/rclone" "$RCLONE_BIN"
  chmod +x "$RCLONE_BIN"
  rm -rf "$TMP" "$EXTRACTED"
  echo "[rclone] Ready."
}

test_rclone_config() {
  local remote_name="${REMOTE_BASE%%:*}"
  if ! "$RCLONE_BIN" listremotes 2>/dev/null | grep -q "^${remote_name}:"; then
    echo "rclone remote '${remote_name}' not found."
    echo "Run once: $RCLONE_BIN config"
    echo "Create a remote named exactly '${remote_name}'."
    exit 1
  fi
}

remove_session_lock() {
  if ! pgrep -f "fabric-server-launch\.jar" >/dev/null 2>&1 && \
     ! pgrep -f "server-intermediary\.jar" >/dev/null 2>&1; then
    rm -f "$ROOT/server/world/session.lock" 2>/dev/null || true
  fi
}

create_checkpoint() {
  ensure_rclone
  test_rclone_config
  remove_session_lock

  SRC="$ROOT"
  if [[ ! -d "$ROOT/server/world" ]]; then
    echo "[Backup] No world folder – skipping checkpoint."
    return
  fi

  TS=$(date +"%Y-%m-%d_%H-%M")
  DEST="$CHECK_DIR/$TS"

  echo "[Checkpoint] Creating $TS ..."
  if ! "$RCLONE_BIN" sync "$SRC" "$DEST" "${EXCLUDES[@]}" --create-empty-src-dirs -P --stats-one-line; then
    echo "[Checkpoint] Failed to create checkpoint." >&2
    return 1
  fi
  if ! "$RCLONE_BIN" check "$SRC" "$DEST" "${EXCLUDES[@]}" --one-way --download 2>/dev/null; then
    echo "[Checkpoint] Verification failed for $DEST." >&2
    log_event "checkpoint verification failed: $TS"
    return 1
  fi
  log_event "checkpoint created and verified: $TS"

  echo "[Checkpoint] Pruning old checkpoints (keeping $RETENTION)..."
  mapfile -t LIST < <("$RCLONE_BIN" lsf "$CHECK_DIR" --dirs-only 2>/dev/null | sort -r)
  if (( ${#LIST[@]} > RETENTION )); then
    for ((i=RETENTION; i<${#LIST[@]}; i++)); do
      D="${LIST[$i]%/}"
      echo "  Deleting old: $D"
      if ! "$RCLONE_BIN" purge "$CHECK_DIR/$D" --quiet 2>/dev/null; then
        echo "[Checkpoint] Failed to delete old checkpoint: $D" >&2
        return 1
      fi
    done
  fi
  echo "[Checkpoint] Done → $DEST"
}

sync_current() {
  ensure_rclone
  test_rclone_config
  remove_session_lock

  SRC="$ROOT"
  if [[ ! -d "$ROOT/server/world" ]]; then
    echo "[Final] No world folder – skipping."
    return
  fi

  echo "[Final] Syncing to current/ (only changed files)..."
  if ! "$RCLONE_BIN" sync "$SRC" "$CURRENT_PATH" "${EXCLUDES[@]}" --create-empty-src-dirs -P --stats-one-line; then
    echo "[Final] Failed to sync current/." >&2
    return 1
  fi
  if ! "$RCLONE_BIN" check "$SRC" "$CURRENT_PATH" "${EXCLUDES[@]}" --one-way --download 2>/dev/null; then
    echo "[Final] Verification failed for current/." >&2
    log_event "current sync verification failed"
    return 1
  fi
  log_event "current sync completed and verified"
  echo "[Final] current/ is now up to date."
}

case "$MODE" in
  loop)
    echo "[Backup] Background checkpoint loop started (every $INTERVAL_MIN min, keep last $RETENTION)."
    while true; do
      sleep "$INTERVAL_SECS"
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
