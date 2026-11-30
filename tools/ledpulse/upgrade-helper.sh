#!/bin/bash
# Explicit administrator action; replace only the protected executable.
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
umask 077
[[ $EUID -eq 0 ]] || { echo "Run via sudo" >&2; exit 1; }
[[ $(/usr/sbin/sysctl -n hw.model) == Mac18,5 ]] || { echo "Unsupported Mac model"; exit 1; }
base=/Library/PrivilegedHelperTools
helper=$base/com.daniele.ledpulse
state=/private/var/db/com.daniele.ledpulse
plist=/Library/LaunchDaemons/com.daniele.ledpulse.plist
rule=/private/etc/sudoers.d/com-daniele-ledpulse
src="$(cd "$(dirname "$0")" && pwd -P)/ledpulse-smc"
[[ -f "$src" && ! -L "$src" && -x "$src" ]] || { echo "Build LEDPulse first."; exit 1; }
for item in "$base" "$state" /Library/LaunchDaemons /private/etc/sudoers.d "$helper" "$plist" "$rule"; do
  [[ -e "$item" && ! -L "$item" && $(stat -f %u "$item") == 0 ]] || { echo "Missing or unsafe installation: $item"; exit 1; }
  perm=$(stat -f %Lp "$item")
  (( (8#$perm & 8#022) == 0 )) || { echo "Writable system path: $item"; exit 1; }
done
[[ -f "$helper" && -x "$helper" && -f "$plist" && -f "$rule" && -d "$state" ]] || exit 1
/usr/sbin/visudo -c
/usr/bin/plutil -lint "$plist"
tmp=$(/usr/bin/mktemp -d "$base/.ledpulse-upgrade.XXXXXX")
stopped=0
replaced=0
cleanup() {
  result=$?
  trap - EXIT
  if [[ $result != 0 && $stopped == 1 ]]; then
    /bin/launchctl bootout system/com.daniele.ledpulse 2>/dev/null || true
    if [[ $replaced == 1 ]]; then
      if ! /bin/mv -f "$tmp/old" "$helper"; then
        echo "Rollback failed. Backup retained at $tmp/old" >&2
        exit "$result"
      fi
    fi
    /bin/launchctl bootstrap system "$plist" || echo "Rollback daemon bootstrap failed" >&2
  fi
  /bin/rm -rf "$tmp"
  exit "$result"
}
trap cleanup EXIT
/usr/bin/install -o root -g wheel -m 0755 "$src" "$tmp/new"
"$tmp/new" self-test
"$tmp/new" led-status
/usr/bin/install -o root -g wheel -m 0755 "$helper" "$tmp/old"
if /bin/launchctl print system/com.daniele.ledpulse >/dev/null 2>&1; then
  /bin/launchctl bootout system/com.daniele.ledpulse
fi
stopped=1
/bin/mv -f "$tmp/new" "$helper"
replaced=1
/bin/launchctl bootstrap system "$plist"
echo "LEDPulse helper upgraded; existing authorization and policy preserved."
"$helper" led-policy
