#!/usr/bin/env bash
set -euo pipefail
# This suite lives in <ROOT>/tests/. It mirrors the repo tree:
#   <fixture>/config/sync.conf
#   <fixture>/linux/<engine>.sh   (engines cd into linux/, source ./sync-config.sh)
#   <fixture>/linux/sync-config.sh (computes ROOT = parent of linux/, reads config/)
#   <fixture>/server, /rclone, /logs
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
LINUX="$ROOT/linux"
CONFIG="$ROOT/config/sync.conf"

echo "[test] Bash syntax"
REPORT="$ROOT/logs/windows-test-results.txt"
if [[ -z "${WINDOWS_TEST_REPORT:-}" ]]; then
  REPORT="$ROOT/logs/linux-test-results.txt"
fi
mkdir -p "$ROOT/logs"
: > "$REPORT"
exec > >(tee -a "$REPORT") 2>&1
printf '[%(%Y-%m-%d %H:%M:%S)T] Linux test suite started\n' -1 >> "$REPORT"
echo "Test report: $REPORT"

# Every shell script in the repo must be syntactically valid.
for script in "$LINUX"/*.sh "$ROOT/tests"/*.sh; do bash -n "$script"; done

# make_fixture <name>  -> creates a tree under $FX and echoes $FX/linux
FX=""
make_fixture() {
  FX="$(mktemp -d)"
  mkdir -p "$FX/linux" "$FX/config" "$FX/server/world" "$FX/rclone" "$FX/bin"
  cp "$LINUX/sync-config.sh" "$FX/linux/sync-config.sh"
  cp "$CONFIG" "$FX/config/sync.conf"
}

echo "[test] Shared config"
( cd "$LINUX" && source ./sync-config.sh
  test "${SYNC_CONFIG[remote_base]}" = "gdrive:mc-server"
  test "${#EXCLUDES[@]}" -eq 32
  test "$(int_setting backup.interval_minutes 10)" = "10"
  test "$(int_setting backup.retention_count 3)" = "3"
  test "$(int_setting startup.default_ram_gb 4)" = "4"
  test "$(int_setting map.web_port 8080)" = "8080"
  test "$(bool_setting startup.autosync true && echo on || echo off)" = "on"
  test "$(bool_setting startup.final_sync_prompt true && echo on || echo off)" = "on" )

echo "[test] Config validation rejects bad values"
make_fixture
for bad in "backup.interval_minutes=0" "backup.interval_minutes=abc" \
           "backup.retention_count=101" "startup.default_ram_gb=-4" \
           "startup.autosync=maybe" "map.web_port=70000"; do
  cp "$CONFIG" "$FX/config/sync.conf"
  echo "$bad" >> "$FX/config/sync.conf"
  set +e
  output=$(cd "$FX/linux" && bash -c 'source ./sync-config.sh' 2>&1)
  status=$?
  set -e
  test "$status" -ne 0
  grep -qE "must be (a whole number|between|true or false)" <<<"$output"
done
rm "$FX/config/sync.conf"

echo "[test] Defaults apply when optional settings are absent"
grep -vE '^(backup|startup|map)\.' "$CONFIG" > "$FX/config/sync.conf"
output=$(cd "$FX/linux" && bash -c 'source ./sync-config.sh && echo "$(int_setting backup.interval_minutes 10) $(bool_setting startup.autosync true && echo on || echo off)"')
test "$output" = "10 on"

echo "[test] Engines sync the whole server root"
for name in backup autosync sync restore; do
  grep -q 'SRC="\$ROOT"\|SRC="\$ROOT"   #' "$LINUX/$name.sh" || {
    echo "FAIL: $name.sh does not sync the whole root"; exit 1; }
  ! grep -q 'server_path' "$LINUX/$name.sh" || {
    echo "FAIL: $name.sh still scopes to server_path"; exit 1; }
done
echo "  engines scope: \$ROOT (whole folder)"

echo "[test] Missing server guard (preflight/status only)"
make_fixture
cp "$LINUX/status.sh" "$FX/linux/status.sh"
rm -rf "$FX/server"
set +e
output=$(cd "$FX/linux" && bash ./status.sh 2>&1)
status=$?
set -e
test "$status" -ne 0
grep -q "Required server folder is missing" <<<"$output"
rm -rf "$FX"

echo "[test] Auto-sync uses copy and confirmation"
make_fixture
cp "$LINUX/autosync.sh" "$FX/linux/autosync.sh"
printf 'local save\n' > "$FX/server/world/data.dat"
touch -d '2025-01-01' "$FX/server/world/data.dat"
cat > "$FX/rclone/rclone" <<'MOCK'
#!/usr/bin/env bash
case "$1" in
  listremotes) echo 'gdrive:' ;;
  lsjson) printf '[{"ModTime":"2020-01-01T00:00:00Z"}]\n' ;;
  copy) printf '%s\n' "$*" >> "$RCLONE_LOG" ;;
  sync) echo 'unexpected destructive sync' >&2; exit 99 ;;
esac
MOCK
printf '#!/bin/sh\nexit 1\n' > "$FX/bin/pgrep"
chmod +x "$FX/rclone/rclone" "$FX/bin/pgrep"
export RCLONE_LOG="$FX/autosync.log"
(cd "$FX/linux" && printf 'y\n' | PATH="$FX/bin:$PATH" bash ./autosync.sh >/dev/null)
test "$(wc -l < "$RCLONE_LOG")" -eq 2
grep -q -- '--dry-run' "$RCLONE_LOG"
! grep -q 'unexpected destructive sync' "$RCLONE_LOG"

echo "[test] restore.sh shows diffs when rclone check exits 1"
cp "$LINUX/restore.sh" "$FX/linux/restore.sh"
cat > "$FX/rclone/rclone" <<'MOCK'
#!/usr/bin/env bash
case "$1" in
  listremotes) echo 'gdrive:' ;;
  lsf) echo '2026-01-01_12-00/' ;;
  check)
    combined=""
    prev=""
    for a in "$@"; do
      [[ "$prev" == "--combined" ]] && combined="$a"
      prev="$a"
    done
    printf '* world/level.dat\n- oldsave.dat\n' > "$combined"
    exit 1 ;;
  *) exit 0 ;;
esac
MOCK
printf '#!/bin/sh\nexit 1\n' > "$FX/bin/pgrep"
chmod +x "$FX/rclone/rclone" "$FX/bin/pgrep"
out=$(cd "$FX/linux" && PATH="$FX/bin:$PATH" bash ./restore.sh <<< $'1\n1\n\n' 2>&1)
grep -q "Files that DIFFER" <<<"$out"
! grep -q "Could not compare" <<<"$out"

echo "[test] restore.sh reports real rclone errors"
cat > "$FX/rclone/rclone" <<'MOCK'
#!/usr/bin/env bash
case "$1" in
  listremotes) echo 'gdrive:' ;;
  lsf) echo '2026-01-01_12-00/' ;;
  check) exit 3 ;;
  *) exit 0 ;;
esac
MOCK
chmod +x "$FX/rclone/rclone"
out=$(cd "$FX/linux" && PATH="$FX/bin:$PATH" bash ./restore.sh <<< $'1\n1\n\n' 2>&1 || true)
grep -q "Could not compare" <<<"$out"

echo "[test] restore.sh is schedulable with arguments"
# Non-interactive: pick a checkpoint by index, restore, no server running.
cat > "$FX/rclone/rclone" <<'MOCK'
#!/usr/bin/env bash
case "$1" in
  listremotes) echo 'gdrive:' ;;
  lsf) echo '2026-01-01_12-00/' ;;
  copy) printf '%s\n' "$*" >> "$RCLONE_LOG" ;;
  *) exit 0 ;;
esac
MOCK
chmod +x "$FX/rclone/rclone"
export RCLONE_LOG="$FX/restore.log"
out=$(cd "$FX/linux" && PATH="$FX/bin:$PATH" bash ./restore.sh 1 restore 2>&1)
grep -q "SUCCESS! Restored" <<<"$out"
! grep -q "What do you want to do" <<<"$out"   # no interactive prompt

echo "[test] restore.sh refuses scheduled restore while server runs"
cat > "$FX/rclone/rclone" <<'MOCK'
#!/usr/bin/env bash
case "$1" in
  listremotes) echo 'gdrive:' ;;
  lsf) echo '2026-01-01_12-00/' ;;
  copy) exit 0 ;;
  *) exit 0 ;;
esac
MOCK
chmod +x "$FX/rclone/rclone"
printf '#!/bin/sh\nexit 0\n' > "$FX/bin/pgrep"   # pretend the server is running
chmod +x "$FX/bin/pgrep"
out=$(cd "$FX/linux" && PATH="$FX/bin:$PATH" bash ./restore.sh 1 restore 2>&1 || true)
grep -q "refusing to restore" <<<"$out"

rm -rf "$FX"

echo "[test] schedule.sh installs a quoted, escaped cron line"
make_fixture
cp "$LINUX/schedule.sh" "$FX/linux/schedule.sh"
# Neutralise crontab so the install is a no-op; capture what would be written.
cat > "$FX/bin/crontab" <<'MOCK'
#!/usr/bin/env bash
# crontab <file>  -> copy file to $CRONTAB_OUT; crontab -l -> nothing installed
if [[ "${1:-}" == "-l" ]]; then exit 1; fi
cat "$1" > "$CRONTAB_OUT"
MOCK
chmod +x "$FX/bin/crontab"
# crontab is called from the script on PATH; point PATH at our mock.
CRONTAB_OUT="$FX/crontab.txt"
export CRONTAB_OUT
out=$(cd "$FX/linux" && printf '1\n' | PATH="$FX/bin:$PATH" CRONTAB_OUT="$CRONTAB_OUT" bash -c 'source ./schedule.sh' 2>&1)
# Cron line must quote the install paths: <field> "…/backup.sh" checkpoint >> "…/scheduler.log" 2>&1
grep -qF 'backup.sh" checkpoint' "$CRONTAB_OUT"
grep -qF 'scheduler.log" 2>&1'  "$CRONTAB_OUT"
rm -rf "$FX"

git -C "$ROOT" diff --check

if command -v pwsh >/dev/null 2>&1; then
  echo "[test] Windows PowerShell test harness syntax"
  pwsh -NoProfile -ExecutionPolicy Bypass -File "$ROOT/tests/test-scripts.ps1" -SkipInteractive >/tmp/mc-windows-test.out 2>&1 || {
    cat /tmp/mc-windows-test.out
    exit 1
  }
else
  echo "[test] Windows PowerShell harness: SKIPPED (pwsh unavailable)"
fi

echo "All Linux script tests passed."
printf "[%s] Linux test suite completed\n" "$(date '+%Y-%m-%d %H:%M:%S')" >> "$REPORT"
