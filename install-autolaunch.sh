#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
LAUNCHER_SCRIPT="$ROOT_DIR/launcher.sh"
APP_BUNDLE="$ROOT_DIR/build/AntigravityPets.app"
LABEL="com.local.antigravity-pets-macos-launcher"
PLIST_PATH="$HOME/Library/LaunchAgents/$LABEL.plist"
GUI_DOMAIN="gui/$(id -u)"

if [ "${1:-}" = "--uninstall" ]; then
  echo "Removing $LABEL..."
  launchctl bootout "$GUI_DOMAIN/$LABEL" 2>/dev/null || true
  rm -f "$PLIST_PATH"
  echo "Uninstalled auto-launch agent."
  exit 0
fi

if [ ! -d "$APP_BUNDLE" ]; then
  echo "App bundle not found at $APP_BUNDLE — building first..."
  "$ROOT_DIR/build.sh"
fi

chmod +x "$LAUNCHER_SCRIPT"
mkdir -p "$HOME/Library/LaunchAgents"

cat > "$PLIST_PATH" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>/bin/bash</string>
    <string>$LAUNCHER_SCRIPT</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>StartInterval</key>
  <integer>5</integer>
  <key>StandardOutPath</key>
  <string>/dev/null</string>
  <key>StandardErrorPath</key>
  <string>/dev/null</string>
</dict>
</plist>
PLIST

launchctl bootout "$GUI_DOMAIN/$LABEL" 2>/dev/null || true
launchctl bootstrap "$GUI_DOMAIN" "$PLIST_PATH"

echo "Installed and started $LABEL ($PLIST_PATH)."
echo "Antigravity Pets will now launch whenever Antigravity or Antigravity IDE opens,"
echo "and quit automatically when both are closed."
echo ""
echo "To remove it later:"
echo "  ./install-autolaunch.sh --uninstall"
