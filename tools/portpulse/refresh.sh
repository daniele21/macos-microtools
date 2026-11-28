#!/bin/bash
set -euo pipefail
APP="$HOME/.local/opt/PortPulse.app"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
case "${1:-}" in
  stop)
    uid="$(id -u)"
    /usr/bin/pkill -x -u "$uid" PortPulse 2>/dev/null || true
    for ((i=0; i<20; i++)); do
      if ! /usr/bin/pgrep -x -u "$uid" PortPulse >/dev/null 2>&1; then exit 0; fi
      sleep 0.25
    done
    if /usr/bin/pgrep -x -u "$uid" PortPulse >/dev/null 2>&1; then
      echo "PortPulse did not stop; close it and retry." >&2
      exit 1
    fi
    ;;
  start)
    if [[ ! -x "$APP/Contents/MacOS/PortPulse" ]]; then
      echo "PortPulse executable missing: $APP" >&2; exit 1
    fi
    if [[ -x "$LSREGISTER" ]]; then
      "$LSREGISTER" -f "$APP" || echo "Warning: Launch Services registration failed" >&2
    fi
    if ! /usr/bin/open -n "$APP"; then
      sleep 1
      if ! /usr/bin/open -n "$APP"; then
        echo "PortPulse installed but could not launch. macOS: $(sw_vers -productVersion)" >&2
        echo "Bundle minimum: $(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$APP/Contents/Info.plist")" >&2
        echo "Inspect executable: $APP/Contents/MacOS/PortPulse" >&2
        exit 1
      fi
    fi
    ;;
  *) echo "Usage: $0 {stop|start}" >&2; exit 2 ;;
esac
