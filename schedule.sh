#!/usr/bin/env bash
set -e
cd "$(dirname "$0")"

ROOT=$(pwd -P)
echo "Choose automatic checkpoint schedule:"
echo " [1] Every 30 minutes"
echo " [2] Every hour"
echo " [3] Every 6 hours"
echo " [4] Remove schedule"
read -r -p "Choice: " choice

case "$choice" in
  1) cron="*/30 * * * * \"$ROOT/backup.sh\" checkpoint >> \"$ROOT/logs/scheduler.log\" 2>&1" ;;
  2) cron="0 * * * * \"$ROOT/backup.sh\" checkpoint >> \"$ROOT/logs/scheduler.log\" 2>&1" ;;
  3) cron="0 */6 * * * \"$ROOT/backup.sh\" checkpoint >> \"$ROOT/logs/scheduler.log\" 2>&1" ;;
  4)
    crontab -l 2>/dev/null | grep -vF "$ROOT/backup.sh" | crontab - 2>/dev/null || true
    echo "Schedule removed."
    exit 0
    ;;
  *) echo "Invalid choice."; exit 1 ;;
esac

mkdir -p "$ROOT/logs"
tmp=$(mktemp)
crontab -l 2>/dev/null | grep -vF "$ROOT/backup.sh" > "$tmp" || true
echo "$cron" >> "$tmp"
crontab "$tmp"
rm -f "$tmp"
echo "Scheduled checkpoint installed."
