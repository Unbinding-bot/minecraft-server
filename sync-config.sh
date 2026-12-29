CONFIG_FILE="$(dirname "${BASH_SOURCE[0]}")/sync.conf"
if [[ ! -f "$CONFIG_FILE" ]]; then
  echo "Shared config not found: $CONFIG_FILE" >&2
  exit 1
fi

declare -gA SYNC_CONFIG=()
declare -ga EXCLUDES=()
while IFS='=' read -r config_key config_value; do
  [[ -z "$config_key" || "$config_key" == \#* ]] && continue
  if [[ "$config_key" == "exclude" ]]; then
    EXCLUDES+=(--exclude "$config_value")
  else
    SYNC_CONFIG["$config_key"]="$config_value"
  fi
done < "$CONFIG_FILE"

if [[ -z "${SYNC_CONFIG[remote_base]:-}" ]]; then
  echo "Shared config is missing remote_base." >&2
  exit 1
fi

for key in remote_base exclude \
  sync.title sync.choice.download sync.choice.upload sync.choice.select sync.prompt.choice \
  sync.choice.download_selected sync.choice.upload_selected sync.prompt.direction \
  sync.source.current sync.source.checkpoint sync.prompt.source sync.prompt.browser \
  restore.title restore.choice.diffs restore.choice.restore restore.choice.cancel restore.choice.quit \
  restore.prompt.backup restore.prompt.action; do
  if [[ "$key" != "exclude" && -z "${SYNC_CONFIG[$key]:-}" ]]; then
    echo "Shared config is missing required key: $key" >&2
    exit 1
  fi
done

server_path() {
  if [[ -d "./server" ]]; then
    echo "./server"
  else
    echo "ERROR: Required server folder is missing: $(pwd -P)/server" >&2
    return 1
  fi
}

log_event() {
  mkdir -p "$PWD/logs"
  printf '[%(%Y-%m-%d %H:%M:%S)T] %s\n' -1 "$*" >> "$PWD/logs/mc-server.log"
}

LOCK_DIR=""
acquire_lock() {
  local operation="${1:-operation}"
  LOCK_DIR="/tmp/mc-server-${operation}.lock"
  if ! mkdir "$LOCK_DIR" 2>/dev/null; then
    echo "Another $operation operation is already running." >&2
    return 1
  fi
  printf '%s\n' "$$" > "$LOCK_DIR/pid"
  log_event "acquired lock: $operation"
}

release_lock() {
  if [[ -n "$LOCK_DIR" && -d "$LOCK_DIR" ]]; then
    log_event "released lock: ${LOCK_DIR##*/}"
    rm -rf "$LOCK_DIR"
  fi
}
