#!/bin/bash
# Launch once through LaunchServices; if it fails to produce a process, use the
# installed bundle executable directly in the current GUI session.
# WhatsPulse itself enforces a lifetime single-instance lock.
set -euo pipefail

app="${1:-$HOME/.local/opt/WhatsPulse.app}"
binary="$app/Contents/MacOS/WhatsPulse"
uid="$(/usr/bin/id -u)"
logdir="$HOME/Library/Logs/WhatsPulse"
log="$logdir/launch.log"
mkdir -p "$logdir"
[[ -x "$binary" ]] || { echo "WhatsPulse executable missing: $binary" >&2; exit 1; }

running() {
    /usr/bin/pgrep -u "$uid" -x WhatsPulse >/dev/null 2>&1
}
wait_running() {
    local attempt
    for ((attempt=0; attempt<$1; attempt++)); do
        if running; then
            sleep 2
            if running; then return 0; fi
        fi
        sleep 1
    done
    return 1
}
if running; then echo "WhatsPulse already running"; exit 0; fi
printf '\n[%s] Launch %s\n' "$(date -u +%FT%TZ)" "$app" >> "$log"
# Re-register the newly copied bundle if Apple's registration utility exists.
register="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
if [[ -x "$register" ]]; then "$register" -f "$app" >> "$log" 2>&1 || true; fi
if /usr/bin/open -a "$app" >> "$log" 2>&1; then
    echo "LaunchServices accepted WhatsPulse; checking process."
else
    echo "LaunchServices returned an error; checking whether WhatsPulse started."
fi
if wait_running 5; then echo "WhatsPulse running"; exit 0; fi
echo "LaunchServices did not produce a running process; launching bundle executable."
# No forced new instance. The lock also protects against a delayed open.
if ! running; then
    /usr/bin/nohup "$binary" >> "$log" 2>&1 </dev/null &
fi
if wait_running 10; then echo "WhatsPulse running (direct launch)"; exit 0; fi
echo "WhatsPulse did not stay running. See $log and ~/Library/Logs/DiagnosticReports." >&2
tail -n 25 "$log" >&2 || true
exit 1
