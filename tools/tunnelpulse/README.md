# TunnelPulse

Small native macOS 13+ menu-bar utility for an existing OpenAI Secure MCP
Tunnel profile. Default profile: `pausio`. No Studio/video management or
new network service. The official `tunnel-client` is installed separately.

## Install from PulseHub

After TunnelPulse reaches main, **Sync main → Install → Start** in PulseHub.
Appearance, install/update receipts, start/stop and optional login launch
use the same ecosystem contracts as the other Pulse apps. The login item
opens TunnelPulse disconnected. Use its own popover to connect the tunnel.

For development from a checkout:

```bash
make test-tunnelpulse
make install-tunnelpulse
open "$HOME/.local/opt/TunnelPulse.app"
```

Other targets: `make refresh-tunnelpulse`, `make enable-tunnelpulse-login`,
`make status-tunnelpulse-login`, `make disable-tunnelpulse-login`,
`make uninstall-tunnelpulse`. This is opt-in, independent of aggregate
installation.

## Configure Pausio

Install the official full [tunnel-client](https://github.com/openai/tunnel-client/releases)
and configure the existing secure named profile per the
[OpenAI guide](https://developers.openai.com/api/docs/guides/secure-mcp-tunnels).
Use Pausio's local stdio MCP bridge as the target, not Studio HTTP. Studio
should already be running with the same port as in the profile. Stop any
other process running that tunnel profile first.

TunnelPulse discovers the installed client's `run --help` options at launch.
Older clients (including 0.0.20, which does not recognize `--admin-ui.enabled`)
do not receive unsupported optional UI flags. A client without the required
profile, loopback listener or private health URL options fails closed with
an explicit compatibility message. Detailed health status or the official
dashboard may be unavailable on older releases; unknown status stays amber.

In the popover open **Impostazioni…** and set the absolute client binary path
and profile name. Optionally enter the restricted runtime key in Keychain.
Leave the field blank to retain the saved value or use the profile's own
credential reference. The Keychain service remains compatible with the
previous standalone Pausio Tunnel prototype; macOS may request permission
again. No admin API key is needed. Click **Connetti**. A profile change
requires disconnecting first.

## Status and safety

TunnelPulse starts the official foreground client with an ephemeral loopback
health listener and a private URL file. It polls the documented
[health snapshot](https://github.com/openai/tunnel-client/blob/master/docs/health.md)
every three seconds only while the managed client runs. Connected requires
live, ready, zero consecutive failures and a successful observed control-plane
poll in the last 120 seconds. Unverified/unknown/stale status stays amber;
connected is not proof of an actual ChatGPT tool call. Use the official
local dashboard for live logs, or safe bounded in-memory lifecycle diagnostics.
No raw client stdout or credentials are recorded. No connection is activated
automatically, including PulseHub restarts and login launch.

A separately signed helper in Contents/Helpers owns the client with a per-user
lock compatible with the earlier prototype. The UI holds its stdin pipe:
when stopped by PulseHub, normal Quit, or a UI crash, EOF stops the owned
tunnel. A different helper executable path ensures PulseHub's exact app-path
process matching never kills the guard before its shutdown logic executes.
Unrelated processes are not adopted or killed. Restarting via PulseHub
reopens the utility; restart the actual tunnel from its own popover.

## Validation

Native macOS CI verifies the app and nested helper signatures, synthetic
health schema, strict loopback URL parsing, runtime-only credentials and
owned worker start/stop/restart/duplicate handling. PulseHub discovery,
shared appearance and menu geometry contracts run in existing workflows.
Actual Mac mini menu, Keychain prompt and real account/connector call remain
manual integration checks.
