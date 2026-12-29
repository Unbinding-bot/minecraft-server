#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

echo "[test] Bash syntax"
mkdir -p logs
REPORT="logs/windows-test-results.txt"
if [[ -z "${WINDOWS_TEST_REPORT:-}" ]]; then
  REPORT="logs/linux-test-results.txt"
fi
: > "$REPORT"
exec > >(tee -a "$REPORT") 2>&1
printf '[%(%Y-%m-%d %H:%M:%S)T] Linux test suite started\n' -1 >> "$REPORT"
echo "Test report: $REPORT"

for script in ./*.sh; do bash -n "$script"; done

echo "[test] Shared config"
source ./sync-config.sh
test "${SYNC_CONFIG[remote_base]}" = "gdrive:mc-server"
test "${#EXCLUDES[@]}" -eq 32

echo "[test] Missing server guard"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
for name in backup autosync sync restore; do
  mkdir -p "$tmp/$name"
  cp "./$name.sh" ./sync-config.sh ./sync.conf "$tmp/$name/"
  set +e
  if [[ "$name" == backup ]]; then
    output=$(cd "$tmp/$name" && bash ./backup.sh final 2>&1)
  else
    output=$(cd "$tmp/$name" && bash "./$name.sh" 2>&1)
  fi
  status=$?
  set -e
  test "$status" -ne 0
  grep -q "Required server folder is missing" <<<"$output"
done

echo "[test] Auto-sync uses copy and confirmation"
mkdir -p "$tmp/autosync/rclone" "$tmp/autosync/bin" "$tmp/autosync/server/world"
cp autosync.sh sync-config.sh sync.conf "$tmp/autosync/"
printf 'local save\n' > "$tmp/autosync/server/world/data.dat"
touch -d '2025-01-01' "$tmp/autosync/server/world/data.dat"
cat > "$tmp/autosync/rclone/rclone" <<'MOCK'
#!/usr/bin/env bash
case "$1" in
  listremotes) echo 'gdrive:' ;;
  lsjson) printf '[{"ModTime":"2020-01-01T00:00:00Z"}]\n' ;;
  copy) printf '%s\n' "$*" >> "$RCLONE_LOG" ;;
  sync) echo 'unexpected destructive sync' >&2; exit 99 ;;
esac
MOCK
printf '#!/bin/sh\nexit 1\n' > "$tmp/autosync/bin/pgrep"
chmod +x "$tmp/autosync/rclone/rclone" "$tmp/autosync/bin/pgrep"
export RCLONE_LOG="$tmp/autosync.log"
(cd "$tmp/autosync" && printf 'y\n' | PATH="$tmp/autosync/bin:$PATH" bash ./autosync.sh >/dev/null)
test "$(wc -l < "$RCLONE_LOG")" -eq 2
grep -q -- '--dry-run' "$RCLONE_LOG"
! grep -q 'unexpected destructive sync' "$RCLONE_LOG"

git diff --check

if command -v pwsh >/dev/null 2>&1; then
  echo "[test] Windows PowerShell test harness syntax"
  pwsh -NoProfile -ExecutionPolicy Bypass -File ./test-scripts.ps1 -SkipInteractive >/tmp/mc-windows-test.out 2>&1 || {
    cat /tmp/mc-windows-test.out
    exit 1
  }
else
  echo "[test] Windows PowerShell harness: SKIPPED (pwsh unavailable)"
fi

echo "All Linux script tests passed."
printf "[%s] Linux test suite finished with exit code 0\n" "$(date +%Y-%m-%d_%H:%M:%S)" >> "$REPORT"
