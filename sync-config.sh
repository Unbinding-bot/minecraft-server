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

# Whole-number settings with bounds. Keys listed here are optional; a value
# present must be a positive integer within its bounds.
validate_int() {
  local key="$1" min="$2" max="$3"
  local val="${SYNC_CONFIG[$key]:-}"
  [[ -z "$val" ]] && return 0
  if [[ ! "$val" =~ ^[0-9]+$ ]]; then
    echo "Config value for $key must be a whole number, got: $val" >&2
    exit 1
  fi
  if (( val < min || val > max )); then
    echo "Config value for $key must be between $min and $max, got: $val" >&2
    exit 1
  fi
}
validate_int backup.interval_minutes 1 1440
validate_int backup.retention_count 1 100
validate_int startup.default_ram_gb 1 64
validate_int map.web_port 1 65535

# true/false settings. Keys listed here are optional; a value present must be
# true or false exactly.
validate_bool() {
  local key="$1"
  local val="${SYNC_CONFIG[$key]:-}"
  [[ -z "$val" ]] && return 0
  if [[ "$val" != "true" && "$val" != "false" ]]; then
    echo "Config value for $key must be true or false, got: $val" >&2
    exit 1
  fi
}
validate_bool startup.autosync
validate_bool startup.checkpoint_loop
validate_bool startup.final_sync_prompt

# Helper: read an integer setting with a default (used by backup/start).
int_setting() {
  local key="$1" default="$2"
  local val="${SYNC_CONFIG[$key]:-}"
  echo "${val:-$default}"
}

# Helper: read a boolean setting with a default (used by start).
bool_setting() {
  local key="$1" default="$2"
  local val="${SYNC_CONFIG[$key]:-$default}"
  [[ "$val" == "true" ]]
}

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
