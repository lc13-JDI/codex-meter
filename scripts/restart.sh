#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_PATH="$ROOT_DIR/build/Codex Meter.app"

if [ ! -d "$APP_PATH" ]; then
  "$ROOT_DIR/scripts/build-app.sh" >/dev/null
fi

# Finder reuses a running instance, so wait for this copy to finish quitting.
while read -r pid; do
  [ "$(ps -p "$pid" -o comm=)" = "$APP_PATH/Contents/MacOS/CodexMeter" ] || continue
  kill -TERM "$pid" 2>/dev/null || continue
  for ((attempt = 0; attempt < 50; attempt++)); do
    if ! kill -0 "$pid" 2>/dev/null; then break; fi
    sleep 0.1
  done
  if kill -0 "$pid" 2>/dev/null; then
    echo "Codex Meter is still quitting: $APP_PATH" >&2
    exit 1
  fi
done < <(pgrep -x CodexMeter)

# Open the bundle through Finder, including when this script runs inside an IDE.
open -a Finder "$APP_PATH"
