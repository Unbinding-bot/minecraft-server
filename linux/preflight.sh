#!/usr/bin/env bash
set -e
cd "$(dirname "$0")"
source ./sync-config.sh

failures=0
check() {
  if [[ "$2" == "0" ]]; then printf '[PASS] %s\n' "$1"; else printf '[FAIL] %s\n' "$1"; failures=$((failures + 1)); fi
}

server_path=$(server_path 2>/dev/null) || server_path=""
check "Server folder: $ROOT/server" "$([[ -n "$server_path" ]] && echo 0 || echo 1)"
check "Server launcher: server/fabric-server-launch.jar" "$([[ -f "$server_path/fabric-server-launch.jar" ]] && echo 0 || echo 1)"
check "World folder: server/world" "$([[ -d "$server_path/world" ]] && echo 0 || echo 1)"
java21=1
if command -v java >/dev/null 2>&1 && java -version 2>&1 | grep -q '"21\.'; then
  java21=0
fi
check "Java 21 available" "$java21"

if [[ -x "$ROOT/rclone/rclone" ]]; then
  REMOTE_NAME="${SYNC_CONFIG[remote_base]%%:*}"
  if "$ROOT/rclone/rclone" listremotes 2>/dev/null | grep -q "^${REMOTE_NAME}:$"; then
    check "rclone remote $REMOTE_NAME" 0
  else
    check "rclone remote $REMOTE_NAME" 1
  fi
else
  check "Portable rclone binary" 1
fi

if (( failures > 0)); then
  echo "$failures preflight check(s) failed."
  exit 1
fi
echo "Preflight passed."
