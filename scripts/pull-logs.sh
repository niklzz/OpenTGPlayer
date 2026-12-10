#!/bin/bash
# Takes OpenTGPlayer's logs (Library/Logs: app.log, tdlib.log and their previous files) and the app's crash
# reports off the iPhone into ios/logs/<date-time>/. The phone must be paired (cable or the same Wi-Fi).
# Usage: scripts/pull-logs.sh [device id or name]   (default: $IPHONE_ID; ids: xcrun devicectl list devices)
set -uo pipefail

DEVICE="${1:-${IPHONE_ID:?pass the device id or name, or set IPHONE_ID}}"
APP=com.opentgplayer.app
OUT="$(cd "$(dirname "$0")/.." && pwd)/logs/$(date +%Y%m%d-%H%M%S)"
mkdir -p "$OUT/crashes"

for name in app.log app.1.log tdlib.log tdlib.log.old; do
  xcrun devicectl device copy from --device "$DEVICE" --domain-type appDataContainer --domain-identifier "$APP" \
    --source "Library/Logs/$name" --destination "$OUT/$name" >/dev/null 2>&1 && echo "got $name"
done

# Bugs marked by shaking the phone (Core/BugReport.swift): screen.jpg, state.txt, note.txt and the logs at that moment.
xcrun devicectl device copy from --device "$DEVICE" --domain-type appDataContainer --domain-identifier "$APP" \
  --source "Library/Logs/bugs" --destination "$OUT/bugs" >/dev/null 2>&1 && echo "got $(ls "$OUT/bugs" | wc -l | tr -d ' ') bugs"

# Crash reports of every app; only ours are kept.
ALL="$OUT/.all-crashes"
if xcrun devicectl device copy from --device "$DEVICE" --domain-type systemCrashLogs --source . --destination "$ALL" >/dev/null 2>&1; then
  find "$ALL" -type f -iname '*OpenTGPlayer*' -exec cp {} "$OUT/crashes/" \;
  echo "got $(ls "$OUT/crashes" | wc -l | tr -d ' ') crash reports"
fi
rm -rf "$ALL"
echo "$OUT"
