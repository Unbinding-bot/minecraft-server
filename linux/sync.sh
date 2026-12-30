#!/usr/bin/env bash
set -e
cd "$(dirname "$0")"

source ./sync-config.sh
SRC="$ROOT"   # whole server folder: worlds, configs, scripts
acquire_lock sync || exit 1
trap 'log_event "sync script exited"; release_lock' EXIT

RCLONE_DIR="$ROOT/rclone"
RCLONE_BIN="$RCLONE_DIR/rclone"
REMOTE_BASE="${SYNC_CONFIG[remote_base]}"
CURRENT_PATH="$REMOTE_BASE/current"
CHECK_DIR="$REMOTE_BASE/checkpoints"

ensure_rclone() {
  if [[ -x "$RCLONE_BIN" ]]; then return; fi
  echo "[rclone] Downloading portable binary..."
  mkdir -p "$RCLONE_DIR"
  ARCH=$(uname -m)
  case "$ARCH" in
    x86_64|amd64) RARCH="amd64" ;;
    aarch64|arm64) RARCH="arm64" ;;
    *) echo "Unsupported arch"; exit 1 ;;
  esac
  TMP="/tmp/rclone-linux.zip"
  curl -fsSL "https://downloads.rclone.org/rclone-current-linux-${RARCH}.zip" -o "$TMP"
  unzip -qo "$TMP" -d /tmp
  EXTRACTED=$(find /tmp -maxdepth 1 -type d -name "rclone-v*" | head -n1)
  mkdir -p "$RCLONE_DIR"
  cp "$EXTRACTED/rclone" "$RCLONE_BIN"
  chmod +x "$RCLONE_BIN"
  rm -rf "$TMP" "$EXTRACTED"
}

test_rclone_config() {
  local remote_name="${REMOTE_BASE%%:*}"
  if ! "$RCLONE_BIN" listremotes 2>/dev/null | grep -q "^${remote_name}:"; then
    echo "rclone remote '${remote_name}' not found. Run: $RCLONE_BIN config"
    exit 1
  fi
}

confirm_5s() {
  echo ""
  echo "$1"
  echo "Continuing in 5 seconds... (Ctrl+C to cancel)"
  sleep 5
}

selective_sync() {
  local direction source label file_list command token start end i number path prefix rest child item
  local invalid files_from selected_count status answer selected_here total_here
  local -a FILES TOKENS CHECKPOINTS CHILDREN
  local -A CHILD_TYPE=()
  declare -A SELECTED=()

  echo ""
  echo " [1] ${SYNC_CONFIG[sync.choice.download_selected]}"
  echo " [2] ${SYNC_CONFIG[sync.choice.upload_selected]}"
  read -r -p "${SYNC_CONFIG[sync.prompt.direction]} " direction

  if [[ "$direction" == "1" ]]; then
    echo ""
    echo " [1] ${SYNC_CONFIG[sync.source.current]}"
    echo " [2] ${SYNC_CONFIG[sync.source.checkpoint]}"
    read -r -p "${SYNC_CONFIG[sync.prompt.source]} " source
    if [[ "$source" == "2" ]]; then
      mapfile -t CHECKPOINTS < <("$RCLONE_BIN" lsf "$CHECK_DIR" --dirs-only 2>/dev/null | sort -r)
      if (( ${#CHECKPOINTS[@]} == 0 )); then
        echo "No checkpoints found."
        return 1
      fi
      for ((i=0; i<${#CHECKPOINTS[@]}; i++)); do
        printf ' [%d] %s\n' "$((i + 1))" "${CHECKPOINTS[$i]%/}"
      done
      read -r -p "Select checkpoint number: " number
      if [[ ! "$number" =~ ^[0-9]+$ ]]; then
        echo "Invalid selection."
        return 1
      fi
      number=$((10#$number))
      if (( number < 1 || number > ${#CHECKPOINTS[@]} )); then
        echo "Invalid selection."
        return 1
      fi
      source="$CHECK_DIR/${CHECKPOINTS[$((number - 1))]%/}"
      label="checkpoint ${CHECKPOINTS[$((number - 1))]%/}"
    elif [[ "$source" == "1" ]]; then
      source="$CURRENT_PATH"
      label="current"
    else
      echo "Invalid selection."
      return 1
    fi
  elif [[ "$direction" == "2" ]]; then
    source="$SRC"
    label="local server"
  else
    echo "Invalid direction."
    return 1
  fi

  if ! file_list=$("$RCLONE_BIN" lsf "$source" --files-only -R "${EXCLUDES[@]}" 2>/dev/null); then
    echo "Could not list files in '$source'."
    return 1
  fi
  if [[ -z "$file_list" ]]; then
    echo "No eligible files found in '$label'."
    return 1
  fi
  mapfile -t FILES <<< "$file_list"
  prefix=""

  while true; do
    CHILD_TYPE=()
    CHILDREN=()
    for path in "${FILES[@]}"; do
      [[ "$path" == "$prefix"* ]] || continue
      rest="${path#"$prefix"}"
      if [[ "$rest" == */* ]]; then
        child="${rest%%/*}"
        CHILD_TYPE[$child]="dir"
      elif [[ -n "$rest" ]]; then
        CHILD_TYPE[$rest]="file"
      fi
    done
    mapfile -t CHILDREN < <(printf '%s\n' "${!CHILD_TYPE[@]}" | sort)
    if [[ -z "$prefix" ]]; then item="/"; else item="${prefix%/}"; fi
    echo ""
    printf '%s: %s (%d files selected)\n' "$label" "$item" "${#SELECTED[@]}"
    for ((i=0; i<${#CHILDREN[@]}; i++)); do
      child="${CHILDREN[$i]}"
      number=$((i + 1))
      if [[ "${CHILD_TYPE[$child]}" == "dir" ]]; then
        path="$prefix$child/"
        selected_here=0
        total_here=0
        for item in "${FILES[@]}"; do
          [[ "$item" == "$path"* ]] || continue
          total_here=$((total_here + 1))
          [[ -n "${SELECTED[$item]:-}" ]] && selected_here=$((selected_here + 1))
        done
        if (( selected_here == 0 )); then
          printf ' [ ] %d %s/\n' "$number" "$child"
        elif (( selected_here == total_here )); then
          printf ' [x] %d %s/\n' "$number" "$child"
        else
          printf ' [-] %d %s/\n' "$number" "$child"
        fi
      else
        path="$prefix$child"
        if [[ -n "${SELECTED[$path]:-}" ]]; then
          printf ' [x] %d %s\n' "$number" "$child"
        else
          printf ' [ ] %d %s\n' "$number" "$child"
        fi
      fi
    done
    read -r -p "${SYNC_CONFIG[sync.prompt.browser]} " command

    case "${command,,}" in
      \.\.)
        if [[ -n "$prefix" ]]; then
          prefix="${prefix%/}"
          if [[ "$prefix" == */* ]]; then prefix="${prefix%/*}/"; else prefix=""; fi
        else
          echo "Already at the root."
        fi
        ;;
      a)
        for path in "${FILES[@]}"; do SELECTED[$path]=1; done
        ;;
      c)
        SELECTED=()
        ;;
      s)
        if (( ${#SELECTED[@]} == 0 )); then
          echo "Select at least one file first."
          continue
        fi
        break
        ;;
      q)
        echo "Cancelled."
        return 0
        ;;
      o\ *)
        number="${command#o }"
        number="${number// /}"
        if [[ ! "$number" =~ ^[0-9]+$ ]]; then
          echo "Use: o <folder number>"
          continue
        fi
        number=$((10#$number))
        if (( number < 1 || number > ${#CHILDREN[@]} )); then
          echo "Invalid folder number."
          continue
        fi
        child="${CHILDREN[$((number - 1))]}"
        if [[ "${CHILD_TYPE[$child]}" != "dir" ]]; then
          echo "That entry is a file, not a folder."
        else
          prefix="$prefix$child/"
        fi
        ;;
      *)
        IFS=',' read -r -a TOKENS <<< "$command"
        invalid=0
        for token in "${TOKENS[@]}"; do
          if [[ "$token" =~ ^([0-9]+)(-([0-9]+))?$ ]]; then
            start=$((10#${BASH_REMATCH[1]}))
            if [[ -n "${BASH_REMATCH[3]}" ]]; then
              end=$((10#${BASH_REMATCH[3]}))
            else
              end=$start
            fi
            if (( start < 1 || end < start || end > ${#CHILDREN[@]} )); then
              invalid=1
              break
            fi
            for ((i=start-1; i<end; i++)); do
              child="${CHILDREN[$i]}"
              if [[ "${CHILD_TYPE[$child]}" == "dir" ]]; then
                path="$prefix$child/"
                selected_here=0
                total_here=0
                for item in "${FILES[@]}"; do
                  [[ "$item" == "$path"* ]] || continue
                  total_here=$((total_here + 1))
                  [[ -n "${SELECTED[$item]:-}" ]] && selected_here=$((selected_here + 1))
                done
                if (( selected_here == total_here )); then
                  for item in "${FILES[@]}"; do [[ "$item" == "$path"* ]] && unset 'SELECTED[$item]'; done
                else
                  for item in "${FILES[@]}"; do [[ "$item" == "$path"* ]] && SELECTED[$item]=1; done
                fi
              else
                path="$prefix$child"
                if [[ -n "${SELECTED[$path]:-}" ]]; then unset 'SELECTED[$path]'; else SELECTED[$path]=1; fi
              fi
            done
          else
            invalid=1
            break
          fi
        done
        if (( invalid )); then echo "Invalid number or range."; fi
        ;;
    esac
  done

  if [[ "$direction" == "1" ]] && \
     (pgrep -f "fabric-server-launch\.jar" >/dev/null 2>&1 || pgrep -f "server-intermediary\.jar" >/dev/null 2>&1); then
    echo "Minecraft server is running. Stop it before downloading files."
    read -r -p "[1] Stop server and continue  [2] Cancel: " answer
    if [[ "$answer" == "1" ]]; then
      [[ -x ./kill_server.sh ]] && ./kill_server.sh
      sleep 2
    else
      echo "Cancelled."
      return 0
    fi
  elif [[ "$direction" == "2" ]] && \
       (pgrep -f "fabric-server-launch\.jar" >/dev/null 2>&1 || pgrep -f "server-intermediary\.jar" >/dev/null 2>&1); then
    echo "Warning: selected files may change while the server is running."
  fi

  files_from=$(mktemp)
  for path in "${FILES[@]}"; do [[ -n "${SELECTED[$path]:-}" ]] && printf '%s\n' "$path" >> "$files_from"; done
  selected_count=${#SELECTED[@]}
  if [[ "$direction" == "2" ]]; then
    confirm_5s "Copying $selected_count selected file(s) from the local server to Drive."
    if "$RCLONE_BIN" copy "$source" "$CURRENT_PATH" --files-from "$files_from" "${EXCLUDES[@]}" -P --stats-one-line; then
      status=0
    else
      status=$?
    fi
  else
    confirm_5s "Copying $selected_count selected file(s) from '$label' to the local server."
    if "$RCLONE_BIN" copy "$source" "$SRC" --files-from "$files_from" "${EXCLUDES[@]}" -P --stats-one-line; then
      status=0
    else
      status=$?
    fi
  fi
  rm -f "$files_from"
  if (( status == 0 )); then echo "Selected files copied successfully."; fi
  return "$status"
}

# ========== Menu ==========
clear
echo "=================================================="
echo "     ${SYNC_CONFIG[sync.title]}"
echo "=================================================="
echo " [1] ${SYNC_CONFIG[sync.choice.download]}"
echo " [2] ${SYNC_CONFIG[sync.choice.upload]}"
echo " [3] ${SYNC_CONFIG[sync.choice.select]}"
echo "=================================================="
read -r -p "${SYNC_CONFIG[sync.prompt.choice]} " CHOICE

ensure_rclone
test_rclone_config
SRC="$ROOT"

if [[ "$CHOICE" == "3" ]]; then
  selective_sync
elif [[ "$CHOICE" == "1" ]]; then
  echo ""
  echo "What do you want to download?"
  echo " [1] ${SYNC_CONFIG[sync.source.current]}"
  echo " [2] ${SYNC_CONFIG[sync.source.checkpoint]}"
  read -r -p "${SYNC_CONFIG[sync.prompt.source]} " SUB
  if [[ "$SUB" != "1" && "$SUB" != "2" ]]; then
    echo "Invalid source choice."
    exit 1
  fi

  if [[ "$SUB" == "2" ]]; then
    echo ""
    echo "Fetching checkpoint list..."
    mapfile -t CPS < <("$RCLONE_BIN" lsf "$CHECK_DIR" --dirs-only 2>/dev/null | sort -r)
    if [[ ${#CPS[@]} -eq 0 ]]; then
      echo "No checkpoints found."
      exit 1
    fi
    i=1
    declare -A MAP
    for c in "${CPS[@]}"; do
      name="${c%/}"
      echo " [$i] $name"
      MAP[$i]="$name"
      ((i += 1))
    done
    read -r -p "Select checkpoint number: " PICK
    if [[ ! "$PICK" =~ ^[0-9]+$ ]] || [[ -z "${MAP[$PICK]:-}" ]]; then
      echo "Invalid selection."
      exit 1
    fi
    REMOTE="$CHECK_DIR/${MAP[$PICK]}"
    LABEL="${MAP[$PICK]}"
  else
    REMOTE="$CURRENT_PATH"
    LABEL="current"
  fi

  confirm_5s "About to DOWNLOAD from '$LABEL' → local server folder.
Only different/missing files will be transferred."

  if pgrep -f "fabric-server-launch\.jar" >/dev/null 2>&1 || pgrep -f "server-intermediary\.jar" >/dev/null 2>&1; then
    echo "Minecraft server is running! Stop it first?"
    read -r -p "[1] Stop server and continue  [2] Cancel: " ANS
    if [[ "$ANS" == "1" ]]; then
      [[ -x ./kill_server.sh ]] && ./kill_server.sh
      sleep 2
    else
      echo "Cancelled."
      exit 0
    fi
  fi

  echo "Downloading (only differences)..."
  "$RCLONE_BIN" copy "$REMOTE" "$SRC" "${EXCLUDES[@]}" --create-empty-src-dirs -P --stats-one-line
  echo "SUCCESS! Local server updated from $LABEL."

elif [[ "$CHOICE" == "2" ]]; then
  confirm_5s "About to UPLOAD local server → current/ on Drive.
Only different/missing files will be transferred."

  if ! pgrep -f "fabric-server-launch\.jar" >/dev/null 2>&1 && \
     ! pgrep -f "server-intermediary\.jar" >/dev/null 2>&1; then
    rm -f "$ROOT/server/world/session.lock" 2>/dev/null || true
  fi

  echo "Previewing upload/deletion plan..."
  "$RCLONE_BIN" sync "$SRC" "$CURRENT_PATH" "${EXCLUDES[@]}" --dry-run --create-empty-src-dirs -P --stats-one-line
  read -r -p "Apply this upload and remove Drive-only files shown above? [y/N]: " APPLY
  if [[ ! "$APPLY" =~ ^[Yy]$ ]]; then
    echo "Cancelled."
    exit 0
  fi
  echo "Uploading (only differences)..."
  "$RCLONE_BIN" sync "$SRC" "$CURRENT_PATH" "${EXCLUDES[@]}" --create-empty-src-dirs -P --stats-one-line
  log_event "current sync completed"
  echo "SUCCESS! current/ updated on Drive."
else
  echo "Invalid choice."
  exit 1
fi
