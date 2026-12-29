#!/usr/bin/env bash
set -e
cd "$(dirname "$0")"
source ./sync-config.sh
SRC=$(server_path) || exit 1

echo "=================================================="
echo "     MC-SERVER STATUS"
echo "=================================================="
echo "Server folder: $PWD/$SRC"
if pgrep -f "fabric-server-launch\.jar" >/dev/null 2>&1; then echo "Server: RUNNING"; else echo "Server: STOPPED"; fi
if [[ -f "$SRC/world/session.lock" || -f "world/session.lock" ]]; then echo "Session lock: PRESENT"; else echo "Session lock: CLEAN"; fi
echo "World size: $(du -sh "$SRC/world" 2>/dev/null | cut -f1 || echo unknown)"
echo "Available disk: $(df -h "$SRC" | tail -n1 | awk '{print $4}')"
if [[ -f logs/mc-server.log ]]; then echo "Last log event:"; tail -n 5 logs/mc-server.log; else echo "Log: none"; fi
