#!/usr/bin/env bash
# New-desktop bootstrap (Linux). No git needed.
#
#   curl -fsSL <raw-url>/setup-linux.sh -o setup-linux.sh
#   bash setup-linux.sh [target-dir]     # default: ./mc-server
#
# Steps: download this repo as a zip, install a portable rclone, make sure
# the 'gdrive' remote is configured, then restore everything from Drive.
set -euo pipefail

REPO_ZIP_URL="https://github.com/Unbinding-bot/minecraft-server/archive/refs/heads/main.zip"
TARGET="${1:-$PWD/mc-server}"

echo "[Setup] Target folder: $TARGET"
if [[ -e "$TARGET" ]] && [[ -n "$(ls -A "$TARGET" 2>/dev/null)" ]]; then
  echo "ERROR: $TARGET already exists and is not empty." >&2
  exit 1
fi

# ---- 1. Repo scripts (zip download, no git required) ----
echo "[Setup] Downloading scripts from GitHub..."
TMP_ZIP=$(mktemp /tmp/mc-setup-XXXX.zip)
TMP_EXT=$(mktemp -d)
trap 'rm -rf "$TMP_ZIP" "$TMP_EXT"' EXIT
curl -fsSL "$REPO_ZIP_URL" -o "$TMP_ZIP"
unzip -q "$TMP_ZIP" -d "$TMP_EXT"
mkdir -p "$TARGET"
mv "$TMP_EXT"/minecraft-server-main/* "$TARGET/"
rm -rf "$TMP_ZIP" "$TMP_EXT"
trap - EXIT

# ---- 2. Portable rclone (restore.sh would fetch it too, but we need it
#         now to check/configure the remote) ----
RCLONE_BIN="$TARGET/rclone/rclone"
if [[ ! -x "$RCLONE_BIN" ]]; then
  echo "[Setup] Downloading rclone..."
  case "$(uname -m)" in
    x86_64|amd64)  RARCH="amd64" ;;
    aarch64|arm64) RARCH="arm64" ;;
    *) echo "ERROR: Unsupported arch: $(uname -m)" >&2; exit 1 ;;
  esac
  TMP_RZIP=$(mktemp /tmp/rclone-setup-XXXX.zip)
  trap 'rm -rf "$TMP_RZIP"' EXIT
  curl -fsSL "https://downloads.rclone.org/rclone-current-linux-${RARCH}.zip" -o "$TMP_RZIP"
  unzip -q "$TMP_RZIP" -d "$TMP_RZIP.dir"
  mkdir -p "$TARGET/rclone"
  cp "$(find "$TMP_RZIP.dir" -name rclone -type f | head -n1)" "$RCLONE_BIN"
  chmod +x "$RCLONE_BIN"
  rm -rf "$TMP_RZIP" "$TMP_RZIP.dir"
  trap - EXIT
fi

# ---- 3. Remote config ----
if ! "$RCLONE_BIN" listremotes 2>/dev/null | grep -q '^gdrive:'; then
  echo ""
  echo "[Setup] No 'gdrive' remote found. rclone config will open now."
  echo "        Create a Google Drive remote named exactly: gdrive"
  echo ""
  "$RCLONE_BIN" config
  if ! "$RCLONE_BIN" listremotes 2>/dev/null | grep -q '^gdrive:'; then
    echo "ERROR: Still no 'gdrive' remote. Fix it later with: $RCLONE_BIN config" >&2
    exit 1
  fi
fi

# ---- 4. Restore from Drive (pull before push!) ----
echo ""
echo "[Setup] Restoring everything from gdrive:mc-server/current ..."
"$TARGET/linux/restore.sh" current restore

echo ""
echo "[Setup] Done. Start the server with: $TARGET/linux/start.sh"
