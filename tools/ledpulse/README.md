# LEDPulse — AppleSMC discovery (experimental)

Independent MIT-licensed low-level Swift CLI. No LuxMini code or device profiles.
Uses the private AppleSMC IOKit protocol: 80-byte request, user client type 0,
selector 2; read bytes (5), enumerate key (8), metadata (9). The public
[Chromium SMC protocol definitions](https://chromium.googlesource.com/chromium/src/+/refs/tags/143.0.7473.1/components/power_metrics/smc_internal_types_mac.h)
and [SMCKit](https://github.com/beltex/SMCKit) document the interface.

## Build and run on macOS 13+

From the repository root:

```sh
make -C tools/ledpulse
tools/ledpulse/ledpulse-smc self-test
tools/ledpulse/ledpulse-smc discover > /tmp/ledpulse-discovery.json
cat /tmp/ledpulse-discovery.json
```

Discovery enumerates keys and returns **metadata only** for possible LED-related
names (L*, MSL*, LED/SIL substring); it can miss opaque keys and can include unrelated
keys. No bulk sensor values, serial numbers, or network requests. Inspect the JSON
locally before sharing. Explicit `info KEY` and `read KEY` are available for
specific keys; reads of sensitive keys should not be shared. Example:
`tools/ledpulse/ledpulse-smc read FNum`.

Discovery requires no sudo, no helper, no SIP changes and performs no firmware writes. Some devices or OS versions
may refuse even read access. An enumeration with nonzero indexErrors is incomplete.
Unknown types retain their raw hex rather than guessing a numeric interpretation.
The private protocol may change; hardware testing is required.

The next step is to identify and independently verify a model-specific LED profile
(including type, size, state semantics and restore procedure). Do not test by
writing guessed keys. Only then add a separate allowlisted write backend and a
privileged helper if required. The mock self-test is not evidence of hardware support.

## Experimental LED test (Mac18,5 only)

The historical [SMC key catalog](https://floe.github.io/smc_util/) identifies
LSOO as an on/off request, LSRB as return to automatic behavior and LSOF as
off-state feedback. The one-byte LSRB=1 request is an experimental assumption,
not a verified profile. No LuxMini code or profile data is used.

Run locally in front of the Mac, with the LED visibly on, not via CI or SSH:

    tools/ledpulse/ledpulse-smc led-status
    tools/ledpulse/ledpulse-smc led-test --confirm

The test verifies model, type, size and observed attributes, preflights restore, requests off, waits up to 5 seconds and attempts restore.
Ctrl-C and SIGTERM shorten the wait. Restore is attempted even after an
ambiguous off error. If automatic restore fails it attempts ON as fallback.
No guarantee against SIGKILL, crashes, firmware hangs, or power failure.
Manual recovery command:

    tools/ledpulse/ledpulse-smc led-restore --confirm

If the driver rejects writes, stop and report the exact error; do not disable
SIP or install a setuid helper. No root escalation is automatic. Persistent commands are documented below. Verify the physical LED before and after;
LSOF alone is not evidence that the actual light changed. Do not run during
hardware diagnostics or firmware recovery. Normal MenuMeter builds cannot
enable write commands, including with a runtime argument.

### Observed Mac18,5 / macOS 27.0.1 behavior
Unprivileged reads and enumeration of 2066 keys succeeded; the LED restore preflight returned IOKit 0xe00002c1 (kIOReturnNotPrivileged). The OFF request was not reached. A root-only local experiment may distinguish a normal administrator privilege requirement from an additional driver entitlement restriction; root is not guaranteed to work. Do not change SIP or attempt to bypass entitlement enforcement. A helper was subsequently installed and tested on the user's Mac.

## Persistent policy (Mac18,5)

The user confirmed the privileged temporary LED test worked. Persistent modes
are still a new feature requiring local validation.

    make -C tools/ledpulse install-helper
    sudo -n /Library/PrivilegedHelperTools/com.daniele.ledpulse led-set off
    sudo -n /Library/PrivilegedHelperTools/com.daniele.ledpulse led-set on
    sudo -n /Library/PrivilegedHelperTools/com.daniele.ledpulse led-set auto
    sudo -n /Library/PrivilegedHelperTools/com.daniele.ledpulse led-set night
    /Library/PrivilegedHelperTools/com.daniele.ledpulse led-policy

Install explicitly from a trusted checkout; administrator consent is required.
A root-owned executable and a sudoers rule authorize the installing account
for exactly the four fixed commands. No setuid or broad passwordless sudo.
This is not an XPC/SMAppService helper. A launchd system job checks every
60 seconds and at boot; night is 22:00–07:00 local time. No writes in auto mode
after the initial explicit restore. Reapplication after sleep/boot is best
effort and hardware/OS dependent. Check physical LED; LSOF is feedback only.
To remove (or before upgrading), run make -C tools/ledpulse uninstall-helper.
If restore fails, the grant and timer are removed but root helper remains for
manual recovery. No persistent service is installed by normal make test.

### Feedback correction and upgrade
On Mac18,5, the user observed physical LED switching even though immediate LSOF readings disagreed with the requested action (0 after OFF, 1 after RESTORE). LSOF is therefore diagnostic only: a successful transport/firmware result is reported as an accepted request, not proof of the physical state. A real SMC error still fails the command; failed policy changes attempt rollback. The temporary test restores after five seconds, with ON fallback only on a real restore command error. Automatic behavior itself is not independently confirmed. Forced On/Off (including Night's off window) are reasserted every 60 seconds; during Night's daytime window, restore is issued once per transition/boot when a boot session identifier is available. Auto does not perform periodic writes.

For an existing installation, use `make -C tools/ledpulse upgrade-helper` from the trusted checkout. It preserves the saved policy, existing sudoers rule and LaunchDaemon, replaces only the protected executable, and rolls it back if the new daemon cannot bootstrap. Run locally and verify the physical LED after switching modes. An administrator password is needed for the upgrade.

## Custom daily schedule
The existing `night` mode is displayed as Schedule in PulseHub. It uses local wall-clock time, inclusive start and exclusive end, including overnight intervals. Equal times are rejected; use Off or On instead. Default 22:00–07:00. Update an installed helper once with `make -C tools/ledpulse upgrade-helper` (administrator consent); this preserves the original authorized account and adds exactly one fixed sudoers command, no wildcard arguments. Set hours with `printf '23:15 08:30\n' | sudo -n /Library/PrivilegedHelperTools/com.daniele.ledpulse led-schedule` and activate with `sudo -n /Library/PrivilegedHelperTools/com.daniele.ledpulse led-set night`. Read with `/Library/PrivilegedHelperTools/com.daniele.ledpulse led-schedule-info`. Updates apply immediately if Night is active, otherwise save for later. The 60-second daemon interval makes transitions best effort, including after sleep. Auto remains Apple control outside any schedule.
