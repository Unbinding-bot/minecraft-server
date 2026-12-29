#!/usr/bin/env bash
set -e
cd "$(dirname "$0")"

RCLONE_DIR="./rclone"
RCLONE_BIN="$RCLONE_DIR/rclone"
REMOTE_BASE="gdrive:mc-server"
CURRENT_PATH="$REMOTE_BASE/current"
CHECK_DIR="$REMOTE_BASE/checkpoints"

EXCLUDES=(
  --exclude "logs/**"
  --exclude "crash-reports/**"
  --exclude "cache/**"
  --exclude "libraries/**"
  --exclude ".fabric/**"
  --exclude "squaremap/web/tiles/**"
  --exclude "*.zip"
  --exclude ".tmp_sync/**"
  --exclude "_prev_backup*/**"
  --exclude "runtime/**"
  --exclude "playit/**"
  --exclude "cloudflared/**"
  --exclude "rclone/**"
  --exclude "gdrive.env"
  --exclude ".git/**"
  --exclude "session.lock"
)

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
  cp "$EXTRACTED/rclone" "$RCLONE_BIN"
  chmod +x "$RCLONE_BIN"
  rm -rf "$TMP" "$EXTRACTED"
}

test_rclone_config() {
  if ! "$RCLONE_BIN" listremotes 2>/dev/null | grep -q "^gdrive:"; then
    echo "rclone remote 'gdrive' not found. Run: ./rclone/rclone config"
    exit 1
  fi
}

server_path() {
  if [[ -d "./server" ]]; then echo "./server"; else echo "."; fi
}

confirm_5s() {
  echo ""
  echo "$1"
  echo "Continuing in 5 seconds... (Ctrl+C to cancel)"
  sleep 5
}

selective_sync() {
  local direction source label file_list total page page_count first last command token start end i number
  local invalid files_from selected_count status answer
  local -a FILES TOKENS CHECKPOINTS
  declare -A SELECTED=()

  echo ""
  echo " [1] Download selected files"
  echo " [2] Upload selected files"
  read -r -p "Select direction: " direction

  if [[ "$direction" == "1" ]]; then
    echo ""
    echo " [1] current (latest live state)"
    echo " [2] Choose a checkpoint"
    read -r -p "Select source: " source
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
  total=${#FILES[@]}
  page=0
  page_count=25

  while true; do
    first=$((page * page_count))
    last=$((first + page_count))
    (( last > total )) && last=$total
    echo ""
    printf 'Files in %s (page %d, %d total; %d selected)\n' "$label" "$((page + 1))" "$total" "${#SELECTED[@]}"
    for ((i=first; i<last; i++)); do
      number=$((i + 1))
      if [[ -n "${SELECTED[$number]:-}" ]]; then
        printf ' [x] %d %s\n' "$number" "${FILES[$i]}"
      else
        printf ' [ ] %d %s\n' "$number" "${FILES[$i]}"
      fi
    done
    read -r -p "Toggle numbers/ranges (1,3-5), n=next, p=prev, a=all, c=clear, s=copy, q=cancel: " command

    case "${command,,}" in
      n)
        if (( last < total )); then page=$((page + 1)); else echo "Already on the last page."; fi
        ;;
      p)
        if (( page > 0 )); then page=$((page - 1)); else echo "Already on the first page."; fi
        ;;
      a)
        for ((i=1; i<=total; i++)); do SELECTED[$i]=1; done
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
      *)
        IFS=',' read -r -a TOKENS <<< "$command"
        invalid=0
        for token in "${TOKENS[@]}"; do
          if [[ "$token" =~ ^([0-9]+)(-([0-9]+))?$ ]]; then
            start=$((10#${BASH_REMATCH[1]}))
            end=$((10#${BASH_REMATCH[3]:-${BASH_REMATCH[1]}}))
            if (( start < 1 || end < start || end > total )); then
              invalid=1
              break
            fi
            for ((i=start; i<=end; i++)); do
              if [[ -n "${SELECTED[$i]:-}" ]]; then unset 'SELECTED[$i]'; else SELECTED[$i]=1; fi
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
  for ((i=0; i<total; i++)); do
    number=$((i + 1))
    if [[ -n "${SELECTED[$number]:-}" ]]; then printf '%s\n' "${FILES[$i]}" >> "$files_from"; fi
  done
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
echo "     MC-SERVER SYNC (rclone)"
echo "=================================================="
echo " [1] Download  (update local from Drive)"
echo " [2] Upload    (push local to Drive)"
echo " [3] Select files to copy"
echo "=================================================="
read -r -p "Select an option (1, 2, or 3): " CHOICE

ensure_rclone
test_rclone_config
SRC=$(server_path)

if [[ "$CHOICE" == "3" ]]; then
  selective_sync
elif [[ "$CHOICE" == "1" ]]; then
  echo ""
  echo "What do you want to download?"
  echo " [1] current (latest live state)"
  echo " [2] Choose a checkpoint"
  read -r -p "Choice: " SUB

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
    if [[ -z "${MAP[$PICK]}" ]]; then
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
    rm -f server/world/session.lock world/session.lock 2>/dev/null || true
  fi

  echo "Uploading (only differences)..."
  "$RCLONE_BIN" sync "$SRC" "$CURRENT_PATH" "${EXCLUDES[@]}" --create-empty-src-dirs -P --stats-one-line
  echo "SUCCESS! current/ updated on Drive."
else
  echo "Invalid choice."
  exit 1
fi
