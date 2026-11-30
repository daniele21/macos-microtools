#!/bin/bash
# Explicit administrator install only. Never run from a background agent.
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
umask 022
[[ $EUID -eq 0 ]] || { echo "Run using sudo from your local account." >&2; exit 1; }
user=$(/usr/bin/id -un "${SUDO_UID:?Run via sudo from the authorized account}")
[[ "$user" =~ ^[a-zA-Z_][a-zA-Z0-9_-]*$ && "$user" != root ]] || exit 1
[[ $(/usr/sbin/sysctl -n hw.model) == Mac18,5 ]] || { echo "Unsupported Mac model"; exit 1; }
base=/Library/PrivilegedHelperTools
helper=$base/com.daniele.ledpulse
state=/private/var/db/com.daniele.ledpulse
plist=/Library/LaunchDaemons/com.daniele.ledpulse.plist
rule=/private/etc/sudoers.d/com-daniele-ledpulse
# Reject existing installations; explicit uninstall before upgrade.
for item in "$helper" "$state" "$plist" "$rule"; do
  [[ ! -e "$item" && ! -L "$item" ]] || { echo "Already installed or path exists: $item"; exit 1; }
done
src="$(cd "$(dirname "$0")" && pwd -P)/ledpulse-smc"
[[ -f "$src" && ! -L "$src" && -x "$src" ]] || { echo "Build LEDPulse first."; exit 1; }
for dir in "$base" /Library/LaunchDaemons /private/etc/sudoers.d; do
  [[ -d "$dir" && ! -L "$dir" && $(stat -f %u "$dir") == 0 ]] || { echo "Unsafe or missing system directory: $dir"; exit 1; }
  perm=$(stat -f %Lp "$dir")
  (( (8#$perm & 8#022) == 0 )) || { echo "Writable system directory: $dir"; exit 1; }
done
tmp=$(/usr/bin/mktemp -d /private/var/root/ledpulse.XXXXXX)
cleanup() {
  result=$?
  trap - EXIT
  if [[ $result != 0 ]]; then
    /bin/launchctl bootout system/com.daniele.ledpulse 2>/dev/null || true
    /bin/rm -f "$rule" "$plist" "$helper"
    /bin/rm -rf "$state"
  fi
  /bin/rm -rf "$tmp"
  exit "$result"
}
trap cleanup EXIT
# Only exact, fixed LED mode commands. No shells, wildcards, arbitrary keys,
# configuration paths, environment preservation or generic command execution.
printf '%s ALL=(root) NOPASSWD: %s led-set auto, %s led-set on, %s led-set off, %s led-set night, %s led-schedule\n' "$user" "$helper" "$helper" "$helper" "$helper" "$helper" > "$tmp/rule"
chmod 0440 "$tmp/rule"
/usr/sbin/visudo -cf "$tmp/rule"
/usr/bin/install -o root -g wheel -m 0755 "$src" "$helper"
"$helper" self-test
"$helper" led-status
/usr/bin/install -d -o root -g wheel -m 0755 "$state"
printf 'auto\n' > "$state/mode"
printf '22:00 07:00\n' > "$state/schedule"
cat > "$tmp/plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>com.daniele.ledpulse</string>
<key>ProgramArguments</key><array><string>/Library/PrivilegedHelperTools/com.daniele.ledpulse</string><string>led-tick</string></array>
<key>RunAtLoad</key><true/>
<key>StartInterval</key><integer>60</integer>
<key>StandardErrorPath</key><string>/var/log/com.daniele.ledpulse.log</string>
</dict></plist>
PLIST
/usr/bin/plutil -lint "$tmp/plist"
/usr/bin/install -o root -g wheel -m 0644 "$tmp/plist" "$plist"
/usr/bin/install -o root -g wheel -m 0440 "$tmp/rule" "$rule"
/usr/sbin/visudo -c
# Check the actual sudoers rule is included and usable without authentication.
/usr/bin/sudo -u "$user" /usr/bin/sudo -n -l "$helper" led-set auto >/dev/null
/bin/launchctl bootstrap system "$plist"
echo "Installed LEDPulse helper for $user. Default policy: auto (no hardware write)."
