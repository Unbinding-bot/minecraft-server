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

show_diffs() {
  local REMOTE_PATH="$1"
  local LABEL="$2"
  local SRC
  SRC=$(server_path)

  echo ""
  echo "Comparing local ↔ $LABEL  (this may take a moment)..."
  echo "------------------------------------------------------------"

  TMP=$(mktemp)
  "$RCLONE_BIN" check "$SRC" "$REMOTE_PATH" "${EXCLUDES[@]}" --combined "$TMP" --one-way 2>/dev/null || true

  ONLY_REMOTE=()
  ONLY_LOCAL=()
  DIFFER=()

  while IFS= read -r line; do
    case "$line" in
      "+ "*) ONLY_LOCAL+=("${line:2}") ;;
      "- "*) ONLY_REMOTE+=("${line:2}") ;;
      "* "*) DIFFER+=("${line:2}") ;;
    esac
  done < "$TMP"
  rm -f "$TMP"

  if [[ ${#DIFFER[@]} -eq 0 && ${#ONLY_REMOTE[@]} -eq 0 && ${#ONLY_LOCAL[@]} -eq 0 ]]; then
    echo "No differences found – local matches this backup."
    return
  fi

  if [[ ${#DIFFER[@]} -gt 0 ]]; then
    echo ""
    echo "Files that DIFFER:"
    local count=0
    for f in "${DIFFER[@]}"; do
      ((count += 1))
      if (( count > 40 )); then
        echo "  ... and $(( ${#DIFFER[@]} - 40 )) more"
        break
      fi
      local_file="$SRC/$f"
      if [[ -f "$local_file" ]]; then
        lt=$(date -r "$local_file" "+%Y-%m-%d %H:%M" 2>/dev/null || echo "?")
        printf "  * %-60s  local: %s\n" "$f" "$lt"
      else
        printf "  * %-60s  local: missing\n" "$f"
      fi
    done
  fi

  if [[ ${#ONLY_REMOTE[@]} -gt 0 ]]; then
    echo ""
    echo "Only on Drive (will be downloaded on restore):"
    local count=0
    for f in "${ONLY_REMOTE[@]}"; do
      ((count += 1))
      if (( count > 30 )); then echo "  ... and $(( ${#ONLY_REMOTE[@]} - 30 )) more"; break; fi
      echo "  + $f"
    done
  fi

  if [[ ${#ONLY_LOCAL[@]} -gt 0 ]]; then
    echo ""
    echo "Only local:"
    local count=0
    for f in "${ONLY_LOCAL[@]}"; do
      ((count += 1))
      if (( count > 20 )); then echo "  ... and $(( ${#ONLY_LOCAL[@]} - 20 )) more"; break; fi
      echo "  - $f"
    done
  fi

  echo ""
  echo "Summary: ${#DIFFER[@]} differ, ${#ONLY_REMOTE[@]} only remote, ${#ONLY_LOCAL[@]} only local"
}

# ========== Main ==========
ensure_rclone
test_rclone_config

clear
echo "=================================================="
echo "     MC-SERVER RESTORE"
echo "=================================================="
echo "Fetching available backups..."

BACKUPS=()
IDX=1

# current
if "$RCLONE_BIN" lsf "$CURRENT_PATH" --max-depth 1 >/dev/null 2>&1; then
  BACKUPS+=("$IDX|current|$CURRENT_PATH")
  ((IDX += 1))
fi

# checkpoints
mapfile -t CPS < <("$RCLONE_BIN" lsf "$CHECK_DIR" --dirs-only 2>/dev/null | sort -r)
for c in "${CPS[@]}"; do
  name="${c%/}"
  BACKUPS+=("$IDX|checkpoint $name|$CHECK_DIR/$name")
  ((IDX += 1))
done

if [[ ${#BACKUPS[@]} -eq 0 ]]; then
  echo "No backups found on Drive."
  exit 1
fi

echo ""
for b in "${BACKUPS[@]}"; do
  IFS='|' read -r i label path <<< "$b"
  echo " [$i] $label"
done
echo " [Q] Quit"
echo ""

read -r -p "Select a backup: " SEL
if [[ "$SEL" == "Q" || "$SEL" == "q" ]]; then exit 0; fi

CHOSEN=""
for b in "${BACKUPS[@]}"; do
  IFS='|' read -r i label path <<< "$b"
  if [[ "$i" == "$SEL" ]]; then
    CHOSEN="$b"
    break
  fi
done

if [[ -z "$CHOSEN" ]]; then
  echo "Invalid selection."
  exit 1
fi

IFS='|' read -r _ LABEL REMOTE_PATH <<< "$CHOSEN"

echo ""
echo "Selected: $LABEL"
echo "What do you want to do?"
echo " [1] Show detailed file differences + timestamps"
echo " [2] Restore it (only downloads what is different)"
echo " [3] Back / Cancel"
read -r -p "Choice: " ACTION

if [[ "$ACTION" == "1" ]]; then
  show_diffs "$REMOTE_PATH" "$LABEL"
  echo ""
  read -r -p "Press Enter to exit..."
elif [[ "$ACTION" == "2" ]]; then
  echo ""
  echo "About to RESTORE from '$LABEL'"
  echo "Only different/missing files will be downloaded."
  echo "Continuing in 5 seconds... (Ctrl+C to cancel)"
  sleep 5

  if pgrep -f "fabric-server-launch\.jar" >/dev/null 2>&1 || pgrep -f "server-intermediary\.jar" >/dev/null 2>&1; then
    echo "Server is running! Stop it first?"
    read -r -p "[1] Yes, stop it  [2] Cancel restore: " A
    if [[ "$A" == "1" ]]; then
      [[ -x ./kill_server.sh ]] && ./kill_server.sh
      sleep 2
    else
      echo "Cancelled."
      exit 0
    fi
  fi

  SRC=$(server_path)
  echo "Restoring..."
  "$RCLONE_BIN" copy "$REMOTE_PATH" "$SRC" "${EXCLUDES[@]}" --create-empty-src-dirs -P --stats-one-line
  echo "SUCCESS! Restored from $LABEL"
else
  echo "Cancelled."
fi
