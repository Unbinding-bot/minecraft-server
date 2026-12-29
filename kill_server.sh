#!/usr/bin/env bash
set -e
cd "$(dirname "$0")"

echo "[kill] Stopping any running Minecraft Java processes..."
pkill -f "fabric-server-launch\.jar" 2>/dev/null || true
pkill -f "server-intermediary\.jar" 2>/dev/null || true
sleep 1
pkill -9 -f "fabric-server-launch\.jar" 2>/dev/null || true
pkill -9 -f "server-intermediary\.jar" 2>/dev/null || true

echo "[kill] Stopping Playit and background backup processes..."
pkill -f "playit" 2>/dev/null || true
pkill -f "cloudflared" 2>/dev/null || true
pkill -f "backup\." 2>/dev/null || true
sleep 1
pkill -9 -f "playit" 2>/dev/null || true

rm -rf "${XDG_CONFIG_HOME:-$HOME/.config}/playit_gg" 2>/dev/null || true
rm -f "server/world/session.lock" "world/session.lock"
echo "[kill] Cleaned up Playit config and removed session.lock files."
