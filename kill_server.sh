#!/usr/bin/env bash
set -e
cd "$(dirname "$0")"

echo "[kill] Stopping any running Minecraft Java processes..."
ROOT=$(pwd -P)
SERVER_DIR="$ROOT/server"

process_matches_server() {
  local pid="$1" kind="$2" command cwd
  [[ -r "/proc/$pid/cmdline" ]] || return 1
  command=$(tr '\0' ' ' < "/proc/$pid/cmdline")
  cwd=$(readlink -f "/proc/$pid/cwd" 2>/dev/null || true)
  case "$kind" in
    mc) [[ "$cwd" == "$SERVER_DIR" && "$command" == *fabric-server-launch.jar* ]] ;;
    backup) [[ "$cwd" == "$ROOT" && "$command" == *backup.sh*loop* ]] ;;
    playit) [[ "$cwd" == "$ROOT" && "$command" == *playit/playit* && "$command" == *playit.toml* ]] ;;
    cloudflared) [[ "$cwd" == "$ROOT" && "$command" == *cloudflared/cloudflared* && "$command" == *tunnel* ]] ;;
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

stop_server_processes mc 'fabric-server-launch\.jar'

if [[ -p /tmp/mc-server.in ]]; then
  echo "[kill] Sending Minecraft 'stop' command..."
  echo "stop" > /tmp/mc-server.in 2>/dev/null || true
  for ((attempt=0; attempt<15; attempt++)); do
    server_process_running=0
    while read -r pid; do
      if [[ -n "$pid" ]] && process_matches_server "$pid" mc; then server_process_running=1; break; fi
    done < <(pgrep -f "fabric-server-launch\.jar" 2>/dev/null || true)
    (( server_process_running == 0 )) && break
    sleep 1
  done
fi

stop_server_processes backup 'backup\.sh.*loop'
stop_server_processes playit 'playit/.+playit\.toml'
stop_server_processes cloudflared 'cloudflared/.+tunnel'

server_process_running=0
while read -r pid; do
  if [[ -n "$pid" ]] && process_matches_server "$pid" mc; then server_process_running=1; break; fi
done < <(pgrep -f "fabric-server-launch\.jar" 2>/dev/null || true)
if (( server_process_running == 0 )); then
  rm -f "server/world/session.lock" "world/session.lock"
fi
rm -f /tmp/playit_mc.sock
rm -f /tmp/mc-server.in
echo "[kill] Finished stopping processes owned by this server."
