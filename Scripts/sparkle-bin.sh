#!/usr/bin/env bash
#
# Print the directory holding Sparkle's command-line tools (sign_update, generate_keys,
# generate_appcast), or fail with a hint. Shared by make-appcast.sh and release-mac.sh.
#
# Looked for, in order:
#   1. MURMUR_SPARKLE_BIN, if set (it must hold an executable sign_update).
#   2. SwiftPM's resolved Sparkle artifact under this checkout's .build/artifacts.
#   3. ~/Developer/SparkleTools, a copy that outlives any one checkout or worktree.

set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if [[ -n "${MURMUR_SPARKLE_BIN:-}" ]]; then
  if [[ -x "${MURMUR_SPARKLE_BIN}/sign_update" ]]; then
    echo "$MURMUR_SPARKLE_BIN"
    exit 0
  fi
  echo "error: MURMUR_SPARKLE_BIN=${MURMUR_SPARKLE_BIN} has no executable sign_update" >&2
  exit 1
fi

found="$(find "${ROOT}/.build/artifacts" -path '*Sparkle/bin/sign_update' -type f 2>/dev/null | head -1 || true)"
if [[ -n "$found" && -x "$found" ]]; then
  dirname "$found"
  exit 0
fi

if [[ -x "${HOME}/Developer/SparkleTools/sign_update" ]]; then
  echo "${HOME}/Developer/SparkleTools"
  exit 0
fi

echo "error: Sparkle's sign_update not found. Run 'swift package resolve', copy Sparkle's bin/ to" >&2
echo "       ~/Developer/SparkleTools, or set MURMUR_SPARKLE_BIN to the directory holding it." >&2
exit 1
