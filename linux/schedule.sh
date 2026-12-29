#!/usr/bin/env bash
set -e
cd "$(dirname "$0")"

# This script lives in <root>/linux/. The repo root is one level up.
LINUX_DIR="$(pwd -P)"
ROOT="$(dirname "$LINUX_DIR")"
SCHED_LOG="$ROOT/logs/scheduler.log"

echo "Choose automatic schedule:"
echo " [1] Checkpoint every 30 minutes"
echo " [2] Checkpoint every hour"
echo " [3] Checkpoint every 6 hours"
echo " [4] Restore current/ every 6 hours (disaster recovery)"
echo " [5] Remove all MC schedules"
read -r -p "Choice: " choice

BACKUP="$LINUX_DIR/backup.sh"
RESTORE="$LINUX_DIR/restore.sh"

case "$choice" in
  1) cron="*/30 * * * * \"$BACKUP\" checkpoint >> \"$SCHED_LOG\" 2>&1" ;;
  2) cron="0 * * * * \"$BACKUP\" checkpoint >> \"$SCHED_LOG\" 2>&1" ;;
  3) cron="0 */6 * * * \"$BACKUP\" checkpoint >> \"$SCHED_LOG\" 2>&1" ;;
  4) cron="0 */6 * * * \"$RESTORE\" current restore >> \"$SCHED_LOG\" 2>&1" ;;
  5)
    crontab -l 2>/dev/null | grep -vF "$BACKUP" | grep -vF "$RESTORE" | crontab - 2>/dev/null || true
    echo "Schedules removed."
    exit 0
    ;;
  *) echo "Invalid choice."; exit 1 ;;
esac

mkdir -p "$ROOT/logs"
tmp=$(mktemp)
crontab -l 2>/dev/null | grep -vF "$BACKUP" | grep -vF "$RESTORE" > "$tmp" || true
echo "$cron" >> "$tmp"
crontab "$tmp"
rm -f "$tmp"
echo "Schedule installed."
