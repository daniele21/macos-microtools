#!/bin/bash
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
[[ $EUID -eq 0 ]] || { echo "Run via sudo"; exit 1; }
helper=/Library/PrivilegedHelperTools/com.daniele.ledpulse
plist=/Library/LaunchDaemons/com.daniele.ledpulse.plist
rule=/private/etc/sudoers.d/com-daniele-ledpulse
state=/private/var/db/com.daniele.ledpulse
# First revoke the unprivileged mode-change grant, then stop the timer.
rm -f "$rule"
if launchctl print system/com.daniele.ledpulse >/dev/null 2>&1; then
  launchctl bootout system/com.daniele.ledpulse
fi
# If restore fails, leave the protected helper and policy available for recovery.
if [[ -x "$helper" ]]; then "$helper" led-set auto; fi
rm -f "$plist" "$helper"
rm -rf "$state"
echo "LEDPulse helper removed; automatic LED mode restored if helper was installed."
