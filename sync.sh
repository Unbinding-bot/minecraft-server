#!/usr/bin/env bash
set -e
cd "$(dirname "$0")"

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
  EXTRACTED=$(find /tmp -maxdepth 1 -type d -name "rclone-v*" | head -n1)
  cp "$EXTRACTED/rclone" "$RCLONE_BIN"
  chmod +x "$RCLONE_BIN"
  rm -rf "$TMP" "$EXTRACTED"
}

test_rclone_config() {
  if ! "$RCLONE_BIN" listremotes 2>/dev/null | grep -q "^gdrive:"; then
    echo "rclone remote 'gdrive' not found. Run: ./rclone/rclone config"
    exit 1
  fi
}

server_path() {
  if [[ -d "./server" ]]; then echo "./server"; else echo "."; fi
}

confirm_5s() {
  echo ""
  echo "$1"
  echo "Continuing in 5 seconds... (Ctrl+C to cancel)"
  sleep 5
}

# ========== Menu ==========
clear
echo "=================================================="
echo "     MC-SERVER SYNC (rclone)"
echo "=================================================="
echo " [1] Download  (update local from Drive)"
echo " [2] Upload    (push local to Drive)"
echo "=================================================="
read -r -p "Select an option (1 or 2): " CHOICE

ensure_rclone
test_rclone_config
SRC=$(server_path)

if [[ "$CHOICE" == "1" ]]; then
  echo ""
  echo "What do you want to download?"
  echo " [1] current (latest live state)"
  echo " [2] Choose a checkpoint"
  read -r -p "Choice: " SUB

  if [[ "$SUB" == "2" ]]; then
    echo ""
    echo "Fetching checkpoint list..."
    mapfile -t CPS < <("$RCLONE_BIN" lsf "$CHECK_DIR" --dirs-only 2>/dev/null | sort -r)
    if [[ ${#CPS[@]} -eq 0 ]]; then
      echo "No checkpoints found."
      exit 1
    fi
    i=1
    declare -A MAP
    for c in "${CPS[@]}"; do
      name="${c%/}"
      echo " [$i] $name"
      MAP[$i]="$name"
      ((i += 1))
    done
    read -r -p "Select checkpoint number: " PICK
    if [[ -z "${MAP[$PICK]}" ]]; then
      echo "Invalid selection."
      exit 1
    fi
    REMOTE="$CHECK_DIR/${MAP[$PICK]}"
    LABEL="${MAP[$PICK]}"
  else
    REMOTE="$CURRENT_PATH"
    LABEL="current"
  fi

  confirm_5s "About to DOWNLOAD from '$LABEL' → local server folder.
Only different/missing files will be transferred."

  if pgrep -f "fabric-server-launch\.jar" >/dev/null 2>&1 || pgrep -f "server-intermediary\.jar" >/dev/null 2>&1; then
    echo "Minecraft server is running! Stop it first?"
    read -r -p "[1] Stop server and continue  [2] Cancel: " ANS
    if [[ "$ANS" == "1" ]]; then
      [[ -x ./kill_server.sh ]] && ./kill_server.sh
      sleep 2
    else
      echo "Cancelled."
      exit 0
    fi
  fi

  echo "Downloading (only differences)..."
  "$RCLONE_BIN" sync "$REMOTE" "$SRC" "${EXCLUDES[@]}" --create-empty-src-dirs -P --stats-one-line
  echo "SUCCESS! Local server updated from $LABEL."

elif [[ "$CHOICE" == "2" ]]; then
  confirm_5s "About to UPLOAD local server → current/ on Drive.
Only different/missing files will be transferred."

  if ! pgrep -f "fabric-server-launch\.jar" >/dev/null 2>&1 && \
     ! pgrep -f "server-intermediary\.jar" >/dev/null 2>&1; then
    rm -f server/world/session.lock world/session.lock 2>/dev/null || true
  fi

  echo "Uploading (only differences)..."
  "$RCLONE_BIN" sync "$SRC" "$CURRENT_PATH" "${EXCLUDES[@]}" --create-empty-src-dirs -P --stats-one-line
  echo "SUCCESS! current/ updated on Drive."
else
  echo "Invalid choice."
  exit 1
fi
