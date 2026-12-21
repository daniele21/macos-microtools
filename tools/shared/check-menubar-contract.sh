#!/bin/bash
# Every menu-bar tool must use the shared design system and compile its source.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
shared=tools/shared/PulseUI.swift
appearance=tools/shared/PulseAppearance.swift
files=()
while IFS= read -r path; do files+=("$path"); done < <(git ls-files 'tools/*.swift')
failed=0
ids=()
for path in "${files[@]}"; do
    # Shared implementation and its native tests are not independent menu tools.
    [[ "$path" == "$shared" || "$path" == "$appearance" || "$path" == tools/shared/tests/* ]] && continue
    if grep -nE '\.statusItem[[:space:]]*\(|PulseMenuBar\.(resize|applyImage|makeIcon)[[:space:]]*\(|(status|statusItem|item|korgisItem)\.length[[:space:]]*=[^=]' "$path"; then
        echo "ERROR: $path bypasses the shared menu-bar width policy." >&2
        failed=1
    fi
    if grep -nE '(statusItem|status|item|korgisItem)\??\.button\??\.(title|attributedTitle|image|imagePosition|imageScaling|alignment)[[:space:]]*=[^=]' "$path"; then
        echo "ERROR: $path sets status content outside the shared renderer." >&2
        failed=1
    fi
    if grep -qE 'PulseMenuBar\.make[[:space:]]*\(' "$path"; then
        if grep -nE 'PulseMenuBar\.make[[:space:]]*\(' "$path" | grep -vE 'PulseMenuBar\.make\(id: "|let menuContractItem = PulseMenuBar\.make\(\)' ; then
            echo "ERROR: $path creates a production item without an appearance ID." >&2
            failed=1
        fi
        if ! grep -qE 'PulseMenuBar\.apply(Icon|Mixed|NativeTitle)?[[:space:]]*\(' "$path"; then
            echo "ERROR: $path creates a menu item but does not use a content-fitting renderer." >&2
            failed=1
        fi
        id="${path#tools/}"; id="${id%%/*}"
        case " ${ids[*]-} " in *" $id "*) ;; *) ids+=("$id");; esac
    fi
done
expected=(diskpulse displaypulse linkedinpulse llmpulse menumeter networkpulse portpulse powerpulse runnerpulse terminalclip thermalpulse tunnelpulse whatspulse)
for id in "${expected[@]}"; do
    case " ${ids[*]-} " in *" $id "*) ;; *) echo "ERROR: $id missing shared menu renderer" >&2; failed=1 ;; esac
done
for id in "${ids[@]}"; do
    target="build-$id"
    [[ "$id" != terminalclip ]] || target=bin/TerminalClip.app/Contents/MacOS/TerminalClip
    if ! plan="$(make -n -B "$target" 2>&1)"; then
        echo "ERROR: $target has no usable build recipe" >&2; failed=1; continue
    fi
    if ! grep -Fq "$shared" <<< "$plan" || ! grep -Fq "$appearance" <<< "$plan"; then
        echo "ERROR: $target does not compile $shared" >&2; failed=1
    fi
done
[[ "$failed" == 0 ]] || exit 1
echo "Shared menu-bar contract verified for ${#ids[@]} tools: ${ids[*]}"
if [[ "${1:-}" == "--build" ]]; then
    [[ "$(uname -s)" == Darwin ]] || { echo "Native builds require macOS" >&2; exit 1; }
    for id in "${ids[@]}"; do
        target="build-$id"
        [[ "$id" != terminalclip ]] || target=bin/TerminalClip.app/Contents/MacOS/TerminalClip
        make "$target"
    done
fi
