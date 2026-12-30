#!/usr/bin/env bash
set -e
cd "$(dirname "$0")"

source ./sync-config.sh
SRC="$ROOT"   # whole server folder: worlds, configs, scripts
acquire_lock restore || exit 1
trap 'log_event "restore script exited"; release_lock' EXIT

RCLONE_DIR="$ROOT/rclone"
RCLONE_BIN="$RCLONE_DIR/rclone"
REMOTE_BASE="${SYNC_CONFIG[remote_base]}"
CURRENT_PATH="$REMOTE_BASE/current"
CHECK_DIR="$REMOTE_BASE/checkpoints"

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

show_diffs() {
  local REMOTE_PATH="$1"
  local LABEL="$2"
  local SRC
  SRC="$ROOT"

  echo ""
  echo "Comparing local ↔ $LABEL  (this may take a moment)..."
  echo "------------------------------------------------------------"

  TMP=$(mktemp)
  status=0
  # rclone check exits 0 when identical, 1 when differences found, >=2 on real errors
  "$RCLONE_BIN" check "$SRC" "$REMOTE_PATH" "${EXCLUDES[@]}" --combined "$TMP" 2>/dev/null || status=$?
  if (( status >= 2 )); then
    rm -f "$TMP"
    echo "Could not compare local files with this backup." >&2
    return 1
  fi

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
echo "     ${SYNC_CONFIG[restore.title]}"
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

# Backup selection: taken from $1 when given, otherwise interactive.
# $1 = menu index, 'current', or a checkpoint name (e.g. 2026-01-01_12-00).
resolve_selection() {
  local spec="$1" b i label path
  for b in "${BACKUPS[@]}"; do
    IFS='|' read -r i label path <<< "$b"
    if [[ "$i" == "$spec" || "$label" == "$spec" || "$label" == "checkpoint $spec" ]]; then
      CHOSEN="$b"
      return 0
    fi
  done
  return 1
}

echo ""
for b in "${BACKUPS[@]}"; do
  IFS='|' read -r i label path <<< "$b"
  echo " [$i] $label"
done

CHOSEN=""
SEL="${1:-}"
if [[ -n "$SEL" ]]; then
  if resolve_selection "$SEL"; then
    echo "Selected (from argument): $SEL"
  else
    echo "Backup '$SEL' not found among available backups." >&2
    exit 1
  fi
else
  echo " [Q] ${SYNC_CONFIG[restore.choice.quit]}"
  echo ""
  read -r -p "${SYNC_CONFIG[restore.prompt.backup]} " SEL
  if [[ "$SEL" == "Q" || "$SEL" == "q" ]]; then exit 0; fi
  if ! resolve_selection "$SEL"; then
    echo "Invalid selection."
    exit 1
  fi
fi

IFS='|' read -r _ LABEL REMOTE_PATH <<< "$CHOSEN"

echo ""
echo "Selected: $LABEL"
# Action: taken from $2 when given, otherwise interactive.
# $2 = diffs | restore | cancel
if [[ -n "${2:-}" ]]; then
  case "${2,,}" in
    diffs|diff)  ACTION=1 ;;
    restore)     ACTION=2 ;;
    cancel)      ACTION=3 ;;
    *) echo "Invalid action '${2}'. Use: diffs | restore | cancel" >&2; exit 1 ;;
  esac
else
  echo "What do you want to do?"
  echo " [1] ${SYNC_CONFIG[restore.choice.diffs]}"
  echo " [2] ${SYNC_CONFIG[restore.choice.restore]}"
  echo " [3] ${SYNC_CONFIG[restore.choice.cancel]}"
  read -r -p "${SYNC_CONFIG[restore.prompt.action]} " ACTION
fi

if [[ "$ACTION" == "1" ]]; then
  show_diffs "$REMOTE_PATH" "$LABEL" || true
  if [[ -z "${1:-}" ]]; then
    echo ""
    read -r -p "Press Enter to exit..."
  fi
elif [[ "$ACTION" == "2" ]]; then
  echo ""
  echo "About to RESTORE from '$LABEL'"
  echo "Only different/missing files will be downloaded."
  if [[ -z "${1:-}" ]]; then
    echo "Continuing in 5 seconds... (Ctrl+C to cancel)"
    sleep 5
  fi

  if pgrep -f "fabric-server-launch\.jar" >/dev/null 2>&1 || pgrep -f "server-intermediary\.jar" >/dev/null 2>&1; then
    if [[ -n "${1:-}" ]]; then
      echo "Server is running - refusing to restore from a scheduled/non-interactive run. Stop the server first." >&2
      exit 1
    fi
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

  SRC="$ROOT"
  echo "Restoring..."
  "$RCLONE_BIN" copy "$REMOTE_PATH" "$SRC" "${EXCLUDES[@]}" --create-empty-src-dirs -P --stats-one-line
  echo "SUCCESS! Restored from $LABEL"
else
  echo "Cancelled."
fi
