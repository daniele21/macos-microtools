# PulseHub

A regular desktop app (Dock and Spotlight, no menu-bar item) for managing the six tools on main.

```sh
make test-pulsehub
make refresh-pulsehub
```

Installed at ~/Applications/PulseHub.app. Requires macOS 13+ and Command Line Tools for local builds. Choose a trusted repository checkout in the sidebar (default ~/Projects/macos-microtools). Install/Rebuild compiles that checkout, not a remote release. No automatic git pull or branch switch. Existing tool paths are preserved (~/.local/opt and ~/.local/bin). Updates build first, stage the artifact, verify bundle identity/signature, and preserve the previous install if replacement fails. A running tool is restarted after replacement; a stopped tool stays stopped. Start/Stop/Restart target the exact installed executable path, never a generic process name. Closing PulseHub does not intentionally stop the tools.

Login switches represent configured plist presence, not successful login execution. Newly enabled agents launch at the next GUI login; existing agents are preserved. Disabling an already-loaded direct-executable agent may stop that process. The RunnerPulse observer is not managed by the launcher. TerminalClip's shell integration and other tools' external dependencies are not configured by PulseHub.

This MVP does not support GitHub release downloads, automatic version comparison, uninstall, update-all, centralized settings, or tools that remain on other feature branches. Rebuild uses the source revision already checked out. Bundle installs outside the repository's standard paths are not managed. The launcher has no background service and only polls while open.

For native testing, run the commands above and exercise install/start/stop/restart/login on a disposable account or test tool. The registry test never changes installed tools.

Brand guidelines and asset generation: [BRAND.md](BRAND.md).
Quit the launcher before running `make refresh-pulsehub`.
