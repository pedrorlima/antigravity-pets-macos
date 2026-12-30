#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_PATH="$SCRIPT_DIR/build/AntigravityPets.app"

is_agy_running() {
  pgrep -f "/Applications/Antigravity.app/Contents/MacOS/Antigravity" >/dev/null 2>&1 \
    || pgrep -f "/Applications/Antigravity IDE.app/Contents/MacOS/Electron" >/dev/null 2>&1
}

if is_agy_running; then
  if [ -d "$APP_PATH" ] && ! pgrep -x "AntigravityPets" >/dev/null 2>&1; then
    open -g "$APP_PATH"
  fi
fi
