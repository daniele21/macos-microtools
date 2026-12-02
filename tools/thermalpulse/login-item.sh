#!/bin/bash
# Per-user, login-only, idempotent LaunchAgent for ThermalPulse. No sudo.
set -euo pipefail

LABEL="com.daniele.thermalpulse"
APP="$HOME/.local/opt/ThermalPulse.app"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
DOMAIN="gui/$(id -u)"
SERVICE="$DOMAIN/$LABEL"

xml_escape() {
  printf '%s' "$1" | sed -e 's/\&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' -e 's/"/\&quot;/g' -e "s/'/\&apos;/g"
}

render_plist() {
  local escaped_app
  escaped_app="$(xml_escape "$APP/Contents/MacOS/ThermalPulse")"
  cat > "$1" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>$LABEL</string>
<key>ProgramArguments</key><array>
  <string>$escaped_app</string>
</array>
<key>RunAtLoad</key><true/>
<key>LimitLoadToSessionType</key><string>Aqua</string>
</dict></plist>
EOF
  plutil -lint "$1"
}

case "${1:-}" in
  enable)
    if [[ ! -x "$APP/Contents/MacOS/ThermalPulse" ]]; then
      echo "ThermalPulse not installed: $APP; run make install-thermalpulse first." >&2
      exit 2
    fi
    mkdir -p "$HOME/Library/LaunchAgents"
    tmp="$(mktemp "$PLIST.tmp.XXXXXX")"
    trap 'rm -f "$tmp"' EXIT
    render_plist "$tmp"
    chmod 600 "$tmp"
    mv -f "$tmp" "$PLIST"
    trap - EXIT
    launchctl bootout "$SERVICE" >/dev/null 2>&1 || true
    launchctl enable "$SERVICE"
    # A directly managed app must not be started a second time in this session.
    if /usr/bin/pgrep -u "$(id -u)" -x ThermalPulse >/dev/null 2>&1; then
      echo "ThermalPulse login configured; already running, will load at next login."
      exit 0
    fi
    if ! launchctl bootstrap "$DOMAIN" "$PLIST"; then
      echo "Plist installed but could not bootstrap in current GUI; retry after login." >&2
      exit 1
    fi
    echo "ThermalPulse will open in the menu bar at each GUI login."
    ;;
  disable)
    launchctl bootout "$SERVICE" >/dev/null 2>&1 || true
    rm -f "$PLIST"
    echo "ThermalPulse auto-start disabled; a launchd-managed instance is stopped."
    ;;
  status)
    if [[ ! -f "$PLIST" ]]; then echo "ThermalPulse login: disabled."; exit 1; fi
    if launchctl print "$SERVICE" >/dev/null 2>&1; then
      echo "ThermalPulse login: configured and loaded."
    else
      echo "ThermalPulse login: plist present but not loaded."
      exit 2
    fi
    ;;
  render)
    [[ $# -eq 2 ]] || { echo "Usage: $0 render PATH" >&2; exit 2; }
    render_plist "$2"
    ;;
  *)
    echo "Usage: $0 {enable|disable|status|render PATH}" >&2
    exit 2
    ;;
esac
