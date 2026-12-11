#!/bin/bash
# Builds "Hotwire.app" from source. Needs Xcode or the Command Line Tools
# (xcode-select --install). Pass --install to copy it to /Applications and launch it.
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release
BIN="$(swift build -c release --show-bin-path)/Hotwire"

APP="build/Hotwire.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Hotwire"
cp Resources/Info.plist "$APP/Contents/Info.plist"
# Ad-hoc signature: enough to run an app you built yourself. macOS asks for Keychain access
# again after each rebuild (it is a new binary to the Keychain); choose "Always Allow".
# Record where the sql/ folder lives, so the installed app finds it without any config.
/usr/libexec/PlistBuddy -c "Add :HotwireDefaultSQLDir string $(cd .. && pwd)/sql" "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
echo "Built $APP"

if [ "${1:-}" = "--install" ]; then
  pkill -x Hotwire 2>/dev/null || true
  rm -rf "/Applications/Hotwire.app"
  cp -R "$APP" /Applications/
  open "/Applications/Hotwire.app"
  echo "Installed to /Applications and launched."
fi
