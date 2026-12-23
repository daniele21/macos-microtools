# TunnelPulse

Small native macOS 13+ menu-bar utility for an existing OpenAI Secure MCP
Tunnel profile. Default profile: `pausio`. The tunnel and an optional local
service (e.g. Pausio Studio) are started independently; no Studio/video
management or new network service. The official `tunnel-client` is installed separately.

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
must use the same port as in the profile. Stop any other process running
that tunnel profile first.

### Optional: local service, decoupled from the tunnel

**Connetti** starts only the tunnel. The tunnel status (Connesso/amber) never
depends on the local service. Start Studio separately, before or after the
tunnel, or not at all.

In the popover choose **Servizio locale…** and enable **Gestisci il servizio
locale da TunnelPulse**. Then **Avvia servizio** checks/starts it on its own,
whether the tunnel is connected or not. Optionally enable **Avvia insieme al
tunnel** to restore one-click behavior: Connetti then waits for the service
and fails closed if it is not ready. This coupling is off by default and is
off for settings saved by earlier versions. For profile `pausio` the preset
is initially disabled and prefilled for `~/Projects/pausio`:

| Field | Preset |
| --- | --- |
| Executable | Absolute path to `~/Projects/pausio/.venv/bin/pausio` |
| Arguments (one per line) | `studio`, `--port`, `8765`, `--no-open` |
| Working directory | Absolute path to `~/Projects/pausio` |
| Local readiness URL | `http://127.0.0.1:8765/` |
| Response identity text | `Studio · Pausio` |

Change the paths if Pausio is installed elsewhere. The endpoint must match
the actual Studio port configured in the existing MCP profile
(`--studio-port`); choosing a different port requires updating both the
launch args and readiness URL and the profile. TunnelPulse intentionally
does not scan ports, adopt an unrelated service, parse credential-bearing
YAML, or rewrite the bridge profile. A conflicting identity or a readiness
timeout is reported on the service line (and blocks the tunnel only when
coupled) instead of guessing.

**Avvia servizio** (or a coupled Connetti): a bounded loopback HTTP GET
first checks the identity of the existing service. If ready, it is reused; if the connection is
refused, the configured executable is started once with literal arguments
and a restricted environment, then readiness is retried for up to 30 s
(starting the tunnel afterwards only when coupled). Other errors do not
authorize a launch. **Apri servizio** opens the configured local endpoint.
The service remains independent when disconnecting, restarting or quitting
TunnelPulse, even if the user cancels preparation. Its status is checked
every few seconds while the tunnel runs or after **Avvia servizio**; a lost
service is shown on its own line, does not degrade the tunnel and is not
automatically restarted. No launch on login.

**Arresta servizio** stops the service only on explicit, confirmed request.
It signals only processes of the current user whose argv is exactly the
configured executable plus arguments (allowing one leading interpreter
argument, as for shebang scripts such as the Pausio venv entry point). This
also covers a Studio started by an earlier TunnelPulse run or by hand with
the same command; a service started with different arguments is untouched.
SIGTERM first, SIGKILL after 5 s only if the same command still runs under
that PID. The tunnel stays connected.

Other profiles can configure their own absolute executable, args, working
directory, explicit loopback endpoint and nonempty identity marker. The
settings are stored locally per profile; do not put credentials in the
arguments or endpoint. No shell expansion, remote URLs, redirects, project
payload logging, or tunnel runtime API key passed to the service.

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
owned worker start/stop/restart/duplicate handling (the separately compiled
test guard uses a fixture-only lock, never the active user's lock). PulseHub discovery,
shared appearance and menu geometry contracts run in existing workflows.
Service tests use synthetic processes and an ephemeral loopback HTTP fixture:
opt-in, profile isolation, identity, bounded responses, no redirects,
launch-on-refusal, duplicate prevention, failures, cancellation, timeout,
working directory and credential isolation. They do not start an actual
Pausio instance or expose the machine to a remote tunnel.
Actual Mac mini menu, Keychain prompt and real account/connector call remain
manual integration checks.


### Optional dynamic service discovery
Set **File discovery locale** to an absolute, owner-private regular JSON file containing exactly {"version":1,"pid":123,"port":8767}. The producer writes it atomically, owns its lifecycle, and removes it on graceful shutdown. The port replaces only the port of the configured loopback endpoint; its path and identity marker still apply. A missing/stale descriptor permits launch; malformed or nonprivate files fail closed. No directory scanning, arbitrary URLs or commands from descriptors. Leave the field empty for previous fixed-port behavior. Existing profiles are not silently migrated. The Pausio preset for new profiles points to its private Studio service.json; update Pausio and restart Studio first, and remove the fixed MCP port from the tunnel profile once.

Startup timeout is adjustable from 10–180 seconds. **Log servizio locale** shows the launched PID, exit code and bounded 16 KiB in-memory output tail (local only; may include private service output). No tunnel/API credentials are added to the service environment. Disconnecting or quitting never stops the service; only **Arresta servizio** does.
