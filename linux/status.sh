#!/usr/bin/env bash
set -e
cd "$(dirname "$0")"
source ./sync-config.sh
SRC=$(server_path) || exit 1

echo "=================================================="
echo "     MC-SERVER STATUS"
echo "=================================================="
echo "Server folder: $SRC"
server_running=0
while read -r pid; do
  [[ -n "$pid" ]] || continue
  cwd=$(readlink -f "/proc/$pid/cwd" 2>/dev/null || true)
  if [[ "$cwd" == "$ROOT/$SRC" ]]; then server_running=1; break; fi
done < <(pgrep -f "fabric-server-launch\.jar|server-intermediary\.jar" 2>/dev/null || true)
if (( server_running )); then echo "Server: RUNNING"; else echo "Server: STOPPED"; fi
if [[ -f "$SRC/world/session.lock" ]]; then echo "Session lock: PRESENT"; else echo "Session lock: CLEAN"; fi
world_size=$(du -sh "$SRC/world" 2>/dev/null | cut -f1)
echo "World size: ${world_size:-unknown}"
echo "Available disk: $(df -h "$SRC" | tail -n1 | awk '{print $4}')"
if [[ -f "$ROOT/logs/mc-server.log" ]]; then echo "Last log event:"; tail -n 5 "$ROOT/logs/mc-server.log"; else echo "Log: none"; fi
