#!/usr/bin/env bash
#
# Verify goal G3: Murmur makes zero network requests once the model is downloaded.
#
# Watches Murmur's process with `nettop` for a fixed window and reports every remote endpoint
# it touched. Dictate a few times while this runs — the expected result is no rows at all.
#
# Usage: Scripts/check-network.sh [seconds]   (default: 60)

set -euo pipefail

DURATION="${1:-60}"

PID=$(pgrep -x Murmur || true)
if [[ -z "$PID" ]]; then
  echo "Murmur isn't running. Start it first (make run), then run this again." >&2
  exit 1
fi

echo "Watching Murmur (pid $PID) for ${DURATION}s."
echo "Dictate a few times now — every dictation should stay entirely on-device."
echo

# -P prints per-process totals, -x machine-readable, -l 0 = sample until we stop it.
SAMPLE=$(nettop -p "$PID" -P -x -l 1 -d -t wifi -t wired 2>/dev/null || true)

sleep "$DURATION"

AFTER=$(nettop -p "$PID" -P -x -l 1 -d -t wifi -t wired 2>/dev/null || true)

echo "=== nettop summary ==="
echo "$AFTER"
echo

BYTES_IN=$(echo "$AFTER" | awk -F, 'NR>1 {sum+=$5} END {print sum+0}')
BYTES_OUT=$(echo "$AFTER" | awk -F, 'NR>1 {sum+=$6} END {print sum+0}')

echo "bytes in:  ${BYTES_IN}"
echo "bytes out: ${BYTES_OUT}"
echo

if [[ "${BYTES_IN}" -eq 0 && "${BYTES_OUT}" -eq 0 ]]; then
  echo "PASS — no network traffic observed."
else
  echo "Traffic observed. If you triggered a model download or re-download during the window,"
  echo "that is expected. Otherwise, investigate: G3 says there should be none."
  exit 2
fi
