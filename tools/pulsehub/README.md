# PulseHub — main catalog

PulseHub is a normal desktop application. Its source of truth is the remote main branch of daniele21/macos-microtools. It keeps an isolated checkout in ~/Library/Application Support/PulseHub/main-source; it never pulls, changes branches, or writes to your developer checkout. Git and Command Line Tools are required. If the repository requires authentication, configure Git credentials in macOS first; interactive terminal prompts are disabled.

The catalog checks main on launch, every five minutes while open, and with Sync main. New conventional app tools appear without a PulseHub rebuild: add tools/<id>/Info.plist with CFBundlePackageType APPL, CFBundleExecutable matching the bundle name, a unique CFBundleIdentifier, and a root Makefile build-<id> target producing bin/<Name>.app. MenuMeter and TerminalClip retain their historical layouts. Optional tools/<id>/pulsehub.json supports detail, symbol (SF Symbol), and loginLabel. Experimental one-shot CLIs or tools without this build contract are intentionally not offered as installable services. PulseHub excludes itself. No separate manually maintained list of applications.

Updates are detected by the Git tree of the tool, shared sources, and the root Makefile; shared/Makefile changes conservatively flag all tracked installs. A receipt records the fingerprint and executable file metadata on successful install/rebuild. Previously installed or externally replaced executables are untracked until rebuilt by PulseHub. Sync updates the catalog, not running binaries; use Update or Rebuild to install deliberately. Build before stopping, preserve prior running state, and verify bundle identity/signature. Offline, the last verified main checkout can be used, with visible status. Failed initial sync blocks installation. Closing or hiding the window keeps PulseHub running as an accessory app without a Dock icon; catalog checks continue every five minutes. Reopen PulseHub from Finder, Spotlight or `open ~/Applications/PulseHub.app` to restore the window and Dock icon. Quit explicitly with Command-Q to end background monitoring (the individual tools keep running). No auto-update while the process is quit, and no self-updater for the PulseHub binary. Sync never installs tool updates automatically.

Install locally from main:
```sh
make test-pulsehub && make refresh-pulsehub
```
Quit PulseHub before refreshing its binary. Login switches configure the next GUI login; existing agents are preserved. The RunnerPulse observer is not managed. External dependencies and TerminalClip shell integration are not installed automatically. See [BRAND.md](BRAND.md).

## LEDPulse
Install the protected helper once from the LEDPulse branch with `make -C tools/ledpulse install-helper`. The separate card reads its configured policy from the root-owned state file and changes it using four fixed `sudo -n` commands. It never prompts for or stores a password, executes checkout code as root, or claims physical LED state. Auto / On / Off / Night (22:00–07:00). SystemPulse retains the menumeter binary identity; ThermalPulse is an independent opt-in app. See PR #34 for the LEDPulse backend.

## Social tools
LinkedInPulse and WhatsPulse are discovered from main using the standard build contract. Install, start, stop, update and configure launch at login from their cards. Their WebKit sessions and notification settings remain independent; PulseHub does not read messages or credentials. WhatsPulse remains opt-in, and live badge delivery depends on the sites and WebKit.
