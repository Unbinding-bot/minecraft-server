#!/usr/bin/env bash
cd "$(dirname "$0")"

# Load shared settings (validation runs inside sync-config.sh)
source ./sync-config.sh

DO_AUTOSYNC=$(bool_setting startup.autosync true && echo yes || echo no)
DEFAULT_RAM=$(int_setting startup.default_ram_gb 4)
DO_CHECKPOINTS=$(bool_setting startup.checkpoint_loop true && echo yes || echo no)
DO_FINAL_PROMPT=$(bool_setting startup.final_sync_prompt true && echo yes || echo no)
MAP_PORT=$(int_setting map.web_port 8080)
INTERVAL_MIN=$(int_setting backup.interval_minutes 10)
RETENTION=$(int_setting backup.retention_count 3)

# Optional quick autosync on start
if [[ "$DO_AUTOSYNC" == "yes" && -x ./autosync.sh ]]; then
  echo "[Start] Auto-sync enabled. Run now? (y/N, auto-runs in 5s, Ctrl+C to skip)"
  if read -t 5 -r -n 1 -p "" REPLY; then
    echo
    if [[ ! "$REPLY" =~ ^[Yy]$ ]]; then
      echo "[Start] Skipped."
    else
      echo "[Start] Running quick auto-sync check..."
      ./autosync.sh
    fi
  else
    echo
    echo "[Start] Running quick auto-sync check..."
    ./autosync.sh
  fi
  echo ""
fi

read -r -p "Enter RAM allocation in GB (press Enter for $DEFAULT_RAM): " RAM
RAM=${RAM:-$DEFAULT_RAM}
if ! [[ "$RAM" =~ ^[0-9]+$ ]] || (( RAM < 1 || RAM > 64 )); then
  echo "[Start] Invalid RAM value '$RAM' — using default ${DEFAULT_RAM}GB."
  RAM=$DEFAULT_RAM
fi

# Start background checkpoint loop
if [[ "$DO_CHECKPOINTS" == "yes" && -x ./backup.sh ]]; then
  ./backup.sh loop &
  BACKUP_PID=$!
  echo "[Backup] Checkpoint loop started (PID $BACKUP_PID, every $INTERVAL_MIN min, keep last $RETENTION)."
else
  BACKUP_PID=""
fi

# Java detection / download (same style as before). Data folders live at $ROOT.
JAVA_BIN="$ROOT/runtime/java21-linux/bin/java"
if [[ ! -x "$JAVA_BIN" ]]; then
  if command -v java >/dev/null 2>&1 && java -version 2>&1 | grep -q '"21\.'; then
    JAVA_BIN="java"
  else
    echo "[Java] Java 21 not found — downloading Eclipse Temurin 21..."
    ARCH=$(uname -m)
    case "$ARCH" in
      x86_64|amd64) T_ARCH="x64" ;;
      aarch64|arm64) T_ARCH="aarch64" ;;
      *) echo "ERROR: Unsupported arch $ARCH"; exit 1 ;;
    esac
    TMP_TAR="/tmp/temurin21.tar.gz"
    TMP_EXT="/tmp/temurin21_ext"
    rm -rf "$TMP_TAR" "$TMP_EXT"
    mkdir -p "$TMP_EXT" "$ROOT/runtime"
    curl -fL "https://api.adoptium.net/v3/binary/latest/21/ga/linux/${T_ARCH}/jdk/hotspot/normal/eclipse" -o "$TMP_TAR"
    tar -xzf "$TMP_TAR" -C "$TMP_EXT"
    rm -rf "$ROOT/runtime/java21-linux"
    mv "$TMP_EXT"/* "$ROOT/runtime/java21-linux"
    rm -rf "$TMP_TAR" "$TMP_EXT"
    JAVA_BIN="$ROOT/runtime/java21-linux/bin/java"
    chmod +x "$JAVA_BIN" 2>/dev/null || true
  fi
fi

# Playit (data folder at $ROOT/playit)
PLAYIT_PID=""
PLAYIT_SOCK="/tmp/playit_mc.sock"
if [[ -f "$ROOT/playit/playit.toml" ]]; then
  rm -f "$PLAYIT_SOCK"
  PLAYIT_BIN=""
  if [[ -f "$ROOT/playit/playit-linux-amd64" ]]; then
    chmod +x "$ROOT/playit/playit-linux-amd64" 2>/dev/null || true
    PLAYIT_BIN="$ROOT/playit/playit-linux-amd64"
  elif [[ -f "$ROOT/playit/playit" ]]; then
    chmod +x "$ROOT/playit/playit" 2>/dev/null || true
    PLAYIT_BIN="$ROOT/playit/playit"
  elif command -v playit >/dev/null 2>&1; then
    PLAYIT_BIN="playit"
  else
    echo "[playit] Binary not found -- downloading..."
    case "$(uname -m)" in
      x86_64)  PARCH="amd64" ;;
      aarch64) PARCH="aarch64" ;;
      *)       PARCH="" ;;
    esac
    if [[ -n "${PARCH:-}" ]]; then
      mkdir -p "$ROOT/playit"
      if curl -fsSL "https://github.com/playit-cloud/playit-agent/releases/download/v2.1.1/playit-linux-${PARCH}" \
           -o "$ROOT/playit/playit-linux-${PARCH}" \
        && chmod +x "$ROOT/playit/playit-linux-${PARCH}"; then
        PLAYIT_BIN="$ROOT/playit/playit-linux-${PARCH}"
      else
        rm -f "$ROOT/playit/playit-linux-${PARCH}"
        echo "[playit] WARNING: download failed - tunnel will not start." \
             "Get it from https://playit.gg/download into $ROOT/playit/ and re-run."
      fi
    fi
  fi
  if [[ -n "$PLAYIT_BIN" ]]; then
    "$PLAYIT_BIN" --secret-path "$ROOT/playit/playit.toml" --socket-path "$PLAYIT_SOCK" >/tmp/playit_mc.log 2>&1 &
    PLAYIT_PID=$!
    sleep 2
    if kill -0 "$PLAYIT_PID" 2>/dev/null; then
      echo "[playit] Started portable tunnel (PID $PLAYIT_PID)."
    else
      echo "[playit] WARNING: Tunnel exited early!"
      cat /tmp/playit_mc.log
    fi
  fi
fi

# Cloudflare / squaremap (data folder at $ROOT/cloudflared)
CF_PID=""
if [[ ! -f "$ROOT/cloudflared/cloudflared" ]]; then
  echo "[cloudflared] Not found -- downloading (squaremap live-map tunnel)..."
  case "$(uname -m)" in
    x86_64)  CFARCH="amd64" ;;
    aarch64) CFARCH="arm64" ;;
    *)       CFARCH="" ;;
  esac
  if [[ -n "${CFARCH:-}" ]]; then
    mkdir -p "$ROOT/cloudflared"
    if curl -fsSL "https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-${CFARCH}" \
         -o "$ROOT/cloudflared/cloudflared" \
      && chmod +x "$ROOT/cloudflared/cloudflared"; then
      :
    else
      rm -f "$ROOT/cloudflared/cloudflared"
      echo "[cloudflared] Download failed - continuing without the live-map URL."
    fi
  fi
fi
if [[ -f "$ROOT/cloudflared/cloudflared" ]]; then
  chmod +x "$ROOT/cloudflared/cloudflared" 2>/dev/null || true
  rm -f /tmp/cf_map.log
  "$ROOT/cloudflared/cloudflared" tunnel --url "http://localhost:$MAP_PORT" > /tmp/cf_map.log 2>&1 &
  CF_PID=$!
  for i in $(seq 1 30); do
    sleep 1
    MAP_URL=$(grep -oE 'https://[a-z0-9-]+\.trycloudflare\.com' /tmp/cf_map.log | head -n 1 || true)
    if [[ -n "$MAP_URL" ]]; then
      echo "[squaremap] Live map URL: $MAP_URL"
      # POST to Discord bot so it can serve the URL to users
      curl -fsSL -X POST "https://mincecraft-bot.onrender.com/update-map" \
        -H "Content-Type: application/json" \
        -H "X-Map-Secret: imsolonely72" \
        -d "{\"url\":\"$MAP_URL\"}" >/dev/null 2>&1 || true
      break
    fi
  done
fi

echo "Starting MC Server with ${RAM}GB RAM (Ctrl+C or 'stop' will save & sync cleanly)..."

# Fabric libraries are excluded from sync - regenerate via the official
# self-installing launcher if they are missing (ClassNotFoundException guard)
# Loader version pinned to 0.20.1 = version this server was installed with.
if [[ ! -d "$ROOT/server/libraries/net/fabricmc" ]]; then
  echo "[Fabric] Server libraries missing - downloading self-installing launcher..."
  rm -f "$ROOT/server/fabric-server-launch.jar"
  if curl -fsSL "https://meta.fabricmc.net/v2/versions/loader/1.21.1/0.20.1/1.1.0/server/jar" \
       -o "$ROOT/server/fabric-server-launch.jar"; then
    echo "[Fabric] Launcher downloaded - libraries install on this first boot."
  else
    echo "[Fabric] ERROR: launcher download failed - server may not start."
  fi
fi

FIFO="/tmp/mc-server.in"
rm -f "$FIFO"
mkfifo "$FIFO"
exec 3<>"$FIFO"

(cd "$ROOT/server" && exec "$JAVA_BIN" \
  -Xms${RAM}G -Xmx${RAM}G \
  -XX:+UseG1GC -XX:+ParallelRefProcEnabled -XX:MaxGCPauseMillis=200 \
  -XX:+UnlockExperimentalVMOptions -XX:+DisableExplicitGC \
  -XX:G1NewSizePercent=30 -XX:G1MaxNewSizePercent=40 -XX:G1HeapRegionSize=8M \
  -XX:G1ReservePercent=20 -XX:G1HeapWastePercent=5 -XX:G1MixedGCCountTarget=4 \
  -XX:InitiatingHeapOccupancyPercent=15 -XX:G1MixedGCLiveThresholdPercent=90 \
  -XX:G1RSetUpdatingPauseTimePercent=5 -XX:SurvivorRatio=32 \
  -XX:+PerfDisableSharedMem -XX:MaxTenuringThreshold=1 \
  -jar fabric-server-launch.jar nogui) <&3 &
MC_PID=$!

graceful_stop() {
  echo ""
  echo "Ctrl+C detected — sending 'stop' to Minecraft server..."
  echo "stop" >&3 2>/dev/null || true
}
trap graceful_stop INT TERM

while kill -0 "$MC_PID" 2>/dev/null; do
  if read -r -t 1 LINE; then
    echo "$LINE" >&3
  fi
done

wait "$MC_PID" 2>/dev/null
EXIT_CODE=$?
trap - INT TERM
exec 3>&-
rm -f "$FIFO"

# Cleanup
[[ -n "$BACKUP_PID" ]] && kill "$BACKUP_PID" 2>/dev/null || true
if [[ -n "$PLAYIT_PID" ]]; then
  kill "$PLAYIT_PID" 2>/dev/null || true
  rm -f "$PLAYIT_SOCK" 2>/dev/null || true
  echo "[playit] Stopped tunnel."
fi
if [[ -n "$CF_PID" ]]; then
  kill "$CF_PID" 2>/dev/null || true
  echo "[squaremap] Stopped Cloudflare tunnel."
fi

rm -f "$ROOT/server/world/session.lock"

if [[ "$EXIT_CODE" -eq 0 ]]; then
  echo "Server stopped cleanly!"
  if [[ "$DO_FINAL_PROMPT" == "yes" && -x ./backup.sh ]]; then
    read -r -t 5 -p "Sync final state to current/ on Drive? [Y/n] (auto in 5s): " SKIP || true
    echo ""
    if [[ ! "$SKIP" =~ ^[Nn]$ ]]; then
      echo "Syncing to current/ ..."
      ./backup.sh final
    else
      echo "Skipped final sync."
    fi
  fi
else
  echo "Server crashed (exit code $EXIT_CODE) — skipping final sync."
fi
