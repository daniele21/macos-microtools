# PulseHub — main catalog

PulseHub is a normal desktop application. Its source of truth is the remote main branch of daniele21/macos-microtools. It keeps an isolated checkout in ~/Library/Application Support/PulseHub/main-source; it never pulls, changes branches, or writes to your developer checkout. Git and Command Line Tools are required. If the repository requires authentication, configure Git credentials in macOS first; interactive terminal prompts are disabled.

The catalog checks main on launch, every five minutes while open, and with Sync main. New conventional app tools appear without a PulseHub rebuild: add tools/<id>/Info.plist with CFBundlePackageType APPL, CFBundleExecutable matching the bundle name, a unique CFBundleIdentifier, and a root Makefile build-<id> target producing bin/<Name>.app. MenuMeter and TerminalClip retain their historical layouts. Optional tools/<id>/pulsehub.json supports detail, symbol (SF Symbol), and loginLabel. Experimental one-shot CLIs or tools without this build contract are intentionally not offered as installable services. PulseHub excludes itself. No separate manually maintained list of applications.

Updates are detected by the Git tree of the tool, shared sources, and the root Makefile; shared/Makefile changes conservatively flag all tracked installs. A receipt records the fingerprint and executable file metadata on successful install/rebuild. Previously installed or externally replaced executables are untracked until rebuilt by PulseHub. Sync updates the catalog, not running binaries; use Update or Rebuild to install deliberately. Build before stopping, preserve prior running state, and verify bundle identity/signature. Offline, the last verified main checkout can be used, with visible status. Failed initial sync blocks installation. No auto-update while closed, no self-updater for the PulseHub binary.

Install locally from the launcher branch until its PR is merged:
```sh
make test-pulsehub && make refresh-pulsehub
```
Quit PulseHub before refreshing its binary. Login switches configure the next GUI login; existing agents are preserved. The RunnerPulse observer is not managed. External dependencies and TerminalClip shell integration are not installed automatically. See [BRAND.md](BRAND.md).

## LEDPulse
Install the protected helper once from the LEDPulse branch with `make -C tools/ledpulse install-helper`. The separate card reads its configured policy from the root-owned state file and changes it using four fixed `sudo -n` commands. It never prompts for or stores a password, executes checkout code as root, or claims physical LED state. Auto / On / Off / Night (22:00–07:00). ThermalPulse remains in MenuMeter. See PR #34 for the LEDPulse backend.

LEDPulse Schedule: edit Off at / Restore at (HH:mm), Save, then select Schedule. The card detects the schedule-capable helper; old installations retain the fixed interval until upgraded. Auto still returns LED control to Apple. Upgrade from the LEDPulse development branch as documented in PR #34. No GUI authentication prompt or automatic privileged installation.

The schedule editor uses Combine @Published properties instead of SwiftUI @State macros, preserving Command Line Tools-only builds. Periodic refresh does not reset unsaved edits.
