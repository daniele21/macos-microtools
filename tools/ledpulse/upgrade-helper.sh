#!/bin/bash
# Explicit administrator action; upgrade executable and exact-command authorization.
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
rule_replaced=0
cleanup() {
  result=$?
  trap - EXIT
  if [[ $result != 0 && $stopped == 1 ]]; then
    /bin/launchctl bootout system/com.daniele.ledpulse 2>/dev/null || true
    if [[ $rule_replaced == 1 ]]; then
      /usr/bin/install -o root -g wheel -m 0440 "$tmp/old-rule" "$rule" || echo "Authorization rollback failed" >&2
    fi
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
# Preserve the original authorized account; refuse hand-edited rules.
user=$(/usr/bin/awk 'NR==1 {print $1}' "$rule")
[[ "$user" =~ ^[a-zA-Z_][a-zA-Z0-9_-]*$ && "$user" != root ]] || exit 1
printf '%s ALL=(root) NOPASSWD: %s led-set auto, %s led-set on, %s led-set off, %s led-set night\n' "$user" "$helper" "$helper" "$helper" "$helper" > "$tmp/legacy-rule"
printf '%s ALL=(root) NOPASSWD: %s led-set auto, %s led-set on, %s led-set off, %s led-set night, %s led-schedule\n' "$user" "$helper" "$helper" "$helper" "$helper" "$helper" > "$tmp/new-rule"
if ! /usr/bin/cmp -s "$rule" "$tmp/legacy-rule" && ! /usr/bin/cmp -s "$rule" "$tmp/new-rule"; then
  echo "Unexpected sudoers rule; refusing to change authorization." >&2; exit 1
fi
/usr/bin/install -o root -g wheel -m 0440 "$rule" "$tmp/old-rule"
chmod 0440 "$tmp/new-rule"
/usr/sbin/visudo -cf "$tmp/new-rule"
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
/usr/bin/install -o root -g wheel -m 0440 "$tmp/new-rule" "$rule"
rule_replaced=1
/usr/sbin/visudo -c
/usr/bin/sudo -u "$user" /usr/bin/sudo -n -l "$helper" led-schedule >/dev/null
/bin/launchctl bootstrap system "$plist"
echo "LEDPulse helper upgraded; existing account and policy preserved; schedule command authorized."
"$helper" led-policy
