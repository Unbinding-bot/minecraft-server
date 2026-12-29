#!/usr/bin/env bash
set -e
cd "$(dirname "$0")"

echo "[kill] Stopping any running Minecraft Java processes..."
SCRIPT_DIR=$(pwd -P)
ROOT="$(readlink -f "$SCRIPT_DIR/..")"
SERVER_DIR="$ROOT/server"

process_matches_server() {
  local pid="$1" kind="$2" command cwd
  [[ -r "/proc/$pid/cmdline" ]] || return 1
  command=$(tr '\0' ' ' < "/proc/$pid/cmdline")
  cwd=$(readlink -f "/proc/$pid/cwd" 2>/dev/null || true)
  case "$kind" in
    mc) [[ "$cwd" == "$SERVER_DIR" && "$command" == *fabric-server-launch.jar* ]] ;;
    backup) [[ "$cwd" == "$SCRIPT_DIR" && "$command" == *backup.sh*loop* ]] ;;
    playit) [[ "$command" == *"$ROOT/playit/playit.toml"* ]] ;;
    cloudflared) [[ "$command" == *"$ROOT/cloudflared/cloudflared"* && "$command" == *tunnel* ]] ;;
  esac
}

stop_server_processes() {
  local kind="$1" pid attempt
  shift
  for pattern in "$@"; do
    while read -r pid; do
      [[ -n "$pid" ]] || continue
      process_matches_server "$pid" "$kind" || continue
      echo "[kill] Stopping this server's $kind process (PID $pid)..."
      kill -TERM "$pid" 2>/dev/null || continue
      for ((attempt=0; attempt<10; attempt++)); do
        process_matches_server "$pid" "$kind" || break
        sleep 1
      done
      if process_matches_server "$pid" "$kind"; then
        echo "[kill] $kind did not stop gracefully; forcing it to exit."
        kill -KILL "$pid" 2>/dev/null || true
      fi
    done < <(pgrep -f "$pattern" 2>/dev/null || true)
  done
}

mc_process_running() {
  local pid
  while read -r pid; do
    if [[ -n "$pid" ]] && process_matches_server "$pid" mc; then return 0; fi
  done < <(pgrep -f "fabric-server-launch\.jar" 2>/dev/null || true)
  return 1
}

# Try a graceful in-console 'stop' first — this saves the world cleanly.
# Open the FIFO read-write so the open() never blocks even if start.sh
# died and left no reader on the other end.
if mc_process_running && [[ -p /tmp/mc-server.in ]]; then
  echo "[kill] Sending Minecraft 'stop' command..."
  if exec 3<> /tmp/mc-server.in 2>/dev/null; then
    echo "stop" >&3 2>/dev/null || true
    for ((attempt=0; attempt<30; attempt++)); do
      mc_process_running || break
      sleep 1
    done
    exec 3>&- 2>/dev/null || true
  fi
fi

stop_server_processes mc 'fabric-server-launch\.jar'

stop_server_processes backup 'backup\.sh.*loop'
stop_server_processes playit 'playit.*playit\.toml'
stop_server_processes cloudflared 'cloudflared/.+tunnel'

if mc_process_running; then
  echo "[kill] WARNING: server process still running — keeping session.lock."
else
  rm -f "$ROOT/server/world/session.lock"
  rm -f /tmp/playit_mc.sock
  rm -f /tmp/mc-server.in
fi
echo "[kill] Finished stopping processes owned by this server."
