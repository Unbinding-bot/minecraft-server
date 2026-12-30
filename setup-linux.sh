#!/usr/bin/env bash
# New-desktop bootstrap (Linux). No git needed.
#
#   bash setup-linux.sh [target-dir] [-z repo.zip]
#     target-dir default: ./mc-server
#
# The repo is PRIVATE: anonymous zip downloads get a 401/404. If -z is
# given we use that zip (browser download from GitHub works when logged
# in); otherwise we try the URL anyway (works if the repo is public or a
# GITHUB_TOKEN env var is set).
# Steps: unpack the repo zip, install a portable rclone, make sure the
# 'gdrive' remote is configured, then restore everything from Drive.
set -euo pipefail

REPO_ZIP_URL="https://github.com/Unbinding-bot/minecraft-server/archive/refs/heads/main.zip"
TARGET=""
ZIP=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    -z|--zip) ZIP="$2"; shift 2 ;;
    *) TARGET="$1"; shift ;;
  esac
done
TARGET="${TARGET:-$PWD/mc-server}"

echo "[Setup] Target folder: $TARGET"
if [[ -e "$TARGET" ]] && [[ -n "$(ls -A "$TARGET" 2>/dev/null)" ]]; then
  echo "ERROR: $TARGET already exists and is not empty." >&2
  exit 1
fi

# ---- 1. Repo scripts (zip: from -z, or downloaded if reachable) ----
TMP_ZIP=$(mktemp /tmp/mc-setup-XXXX.zip)
TMP_EXT=$(mktemp -d)
trap 'rm -rf "$TMP_ZIP" "$TMP_EXT"' EXIT
if [[ -n "$ZIP" ]]; then
  [[ -f "$ZIP" ]] || { echo "ERROR: zip not found: $ZIP" >&2; exit 1; }
  echo "[Setup] Using provided zip: $ZIP"
  cp "$ZIP" "$TMP_ZIP"
else
  echo "[Setup] Downloading scripts from GitHub..."
  CURL_AUTH=()
  if [[ -n "${GITHUB_TOKEN:-}" ]]; then
    CURL_AUTH=(-H "Authorization: token $GITHUB_TOKEN")
    echo "[Setup] Using GITHUB_TOKEN for private repo download."
  fi
  if ! curl -fsSL "${CURL_AUTH[@]}" "$REPO_ZIP_URL" -o "$TMP_ZIP"; then
    echo "ERROR: Could not download the repo zip." >&2
    echo "The repo is private - download it from GitHub in your browser" >&2
    echo "(Code -> Download ZIP), then re-run: bash setup-linux.sh -z <path to zip>" >&2
    exit 1
  fi
fi
unzip -q "$TMP_ZIP" -d "$TMP_EXT"
mkdir -p "$TARGET"
# GitHub zips wrap contents in <repo>-<branch>/; bare archives have no wrapper.
if [[ -d "$TMP_EXT/minecraft-server-main" ]]; then
  mv "$TMP_EXT"/minecraft-server-main/* "$TARGET/"
else
  mv "$TMP_EXT"/* "$TARGET/"
fi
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
