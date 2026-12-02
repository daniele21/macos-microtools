#!/bin/bash
# Per-user, login-only, idempotent LaunchAgent for WhatsPulse. No sudo.
set -euo pipefail

LABEL="com.daniele.whatspulse"
APP="$HOME/.local/opt/WhatsPulse.app"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
DOMAIN="gui/$(id -u)"
SERVICE="$DOMAIN/$LABEL"

xml_escape() {
  printf '%s' "$1" | sed -e 's/\&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' -e 's/"/\&quot;/g' -e "s/'/\&apos;/g"
}

render_plist() {
  local escaped_app
  escaped_app="$(xml_escape "$APP/Contents/MacOS/WhatsPulse")"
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
    if [[ ! -x "$APP/Contents/MacOS/WhatsPulse" ]]; then
      echo "WhatsPulse not installed: $APP; run make install-whatspulse first." >&2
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
    if /usr/bin/pgrep -u "$(id -u)" -x WhatsPulse >/dev/null 2>&1; then
      echo "WhatsPulse login configured; already running, will load at next login."
      exit 0
    fi
    if ! launchctl bootstrap "$DOMAIN" "$PLIST"; then
      echo "Plist installed but could not bootstrap in current GUI; retry after login." >&2
      exit 1
    fi
    echo "WhatsPulse will open in the menu bar at each GUI login."
    ;;
  disable)
    launchctl bootout "$SERVICE" >/dev/null 2>&1 || true
    rm -f "$PLIST"
    echo "WhatsPulse auto-start disabled; a launchd-managed instance is stopped."
    ;;
  status)
    if [[ ! -f "$PLIST" ]]; then echo "WhatsPulse login: disabled."; exit 1; fi
    if launchctl print "$SERVICE" >/dev/null 2>&1; then
      echo "WhatsPulse login: configured and loaded."
    else
      echo "WhatsPulse login: plist present but not loaded."
      exit 2
    fi
    ;;
  self-test)
    tmp="$(mktemp)"
    trap 'rm -f "$tmp"' EXIT
    render_plist "$tmp"
    assert_field() {
      local key="$1" expected="$2" actual
      actual="$(/usr/libexec/PlistBuddy -c "Print :$key" "$tmp")"
      if [[ "$actual" != "$expected" ]]; then
        printf 'LaunchAgent field %s: expected %s, got %s\n' "$key" "$expected" "$actual" >&2
        exit 1
      fi
    }
    assert_field Label "$LABEL"
    assert_field RunAtLoad true
    assert_field LimitLoadToSessionType Aqua
    assert_field ProgramArguments:0 "$APP/Contents/MacOS/WhatsPulse"
    if /usr/libexec/PlistBuddy -c "Print :ProgramArguments:1" "$tmp" >/dev/null 2>&1; then
      echo "Unexpected additional launch argument" >&2; exit 1
    fi
    echo "WhatsPulse login agent tests passed"
    ;;
  render)
    [[ $# -eq 2 ]] || { echo "Usage: $0 render PATH" >&2; exit 2; }
    render_plist "$2"
    ;;
  *)
    echo "Usage: $0 {enable|disable|status|self-test|render PATH}" >&2
    exit 2
    ;;
esac
