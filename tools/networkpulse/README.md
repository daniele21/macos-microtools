# NetworkPulse

A local, passive macOS 13+ network monitor. NetworkPulse answers how much the Mac sends and receives, which visible applications are active, and which remote endpoints are connected. PortPulse remains responsible for listening ports and service control. NetworkPulse is not a firewall, a packet sniffer, or a router-wide monitor.

## Build and launch

```sh
make test-networkpulse
make refresh-networkpulse
# Optional GUI login launch (no sudo):
make enable-networkpulse-login
make status-networkpulse-login
```

`make install-networkpulse` installs without launching. `make uninstall-networkpulse` disables login launch and removes the app, retaining history. PulseHub discovers this tool via `Info.plist`, `pulsehub.json` and `build-networkpulse`; its main-only catalog will show it after the PR is merged and **Sync main** is used. It is intentionally opt-in rather than part of the aggregate installation. Appearance and menu item sizing are inherited from PulseAppearance and PulseUI; the traffic color rule uses decimal MB/s (download + upload).

To restore the hidden menu while the process is running, reopen the installed app or run:

```sh
"$HOME/.local/opt/NetworkPulse.app/Contents/MacOS/NetworkPulse" --show-menu
```

Monitoring continues in the background while hidden; quitting or stopping in PulseHub stops collection. History recording can be paused independently.

## Stable compact menu item

The default menu displays download and upload stacked in two fixed-width, monospaced rows (B/K/M/G are decimal bytes per second; larger units are supported). The live values never resize the menu item, including zero and unavailable readings. The shared PulseUI renderer reserves a text slot and applies the same padding, color rules and appearance scale as other tools; the explicit icon-only and icon+value appearance modes may use different widths, while the optional single-row combined display uses the same reserved text width. Repeated samples within any one configuration preserve the width. Full rates with units remain in the tooltip and popover.

## Monitoring model

- Interface counters are sampled independently of UI visibility. Physical-interface totals avoid adding VPN tunnel traffic a second time; virtual interfaces and loopback are not a second source of total bytes. Individual interface measurements remain useful for troubleshooting.
- Process counters from the system are an attribution view, not a second independent total. Processes can disappear between samples; some system, VPN, virtual machine or container traffic may not be visible or attributable. Do not interpret missing data as zero traffic or treat process counters as an exact accounting match for interface counters.
- Connection metadata is collected passively, on demand while browsing connections. Local/remote classification indicates address scope, not firewall reachability. No DNS requests, payload collection, root access, packet capture, or transmission to third parties.
- Sleep, wake, counter reset, interface changes and first observations require a new baseline. Rates are measured over elapsed time; history records actual observed byte deltas, not extrapolated rates. No reconstruction of traffic when the app was stopped/asleep.
- Data is local and can reveal application usage. History is kept under `~/Library/Application Support/NetworkPulse/`; endpoint addresses are live-only. Quit the app before deleting its data directory if you wish to erase historical data.

### Collectors and retention

| Source | Cadence | Notes |
| --- | --- | --- |
| `getifaddrs` + `NET_RT_IFLIST2` link counters | 1 s | Physical total uses `en*` / `pdp_ip*` naming; tunnels and virtual links remain separate. 64-bit counters are preferred; if unavailable, 32-bit Darwin counter wraps are estimated only when plausible. Multiple wraps or a reset mimicking a wrap cannot be recovered. |
| `/usr/bin/nettop -P -L 1 -n -x -J bytes_in,bytes_out` | 2 s | Cumulative process counters; libproc lifetime checks protect against PID reuse, app bundle helpers are grouped where possible. Short-lived processes may be missed. |
| `/usr/sbin/lsof -nP -iTCP -iUDP -FpcfPnT` | 5 s while Connections is visible | Numeric and connected TCP/UDP endpoints; unconnected listeners are covered by PortPulse. Best-effort permissions, no DNS. |
| Local SQLite database | Background | Minute buckets ~7 days, hour buckets ~90 days, day buckets ~365 days, with UTC-aligned tier boundaries. |

Byte deltas are attributed to the bucket containing the sample endpoint. Historical totals choose disjoint retained tiers to avoid double counting. Range boundaries can include a partial bucket; missing buckets are unknown, not measured zero. SQLite uses WAL with `synchronous=NORMAL`, so a power failure may lose recent commits. The database is user-private and does not store remote endpoint addresses or packet payloads.

## Validation on a real Mac

```sh
make test-networkpulse test-menubar-contract test-menubar-layout test-pulse-appearance test-pulsehub
make refresh-networkpulse
```

Validate with a known local transfer (e.g. a file copied to another machine): compare upload/download direction and magnitude with Activity Monitor, compare per-app rows, switch Wi-Fi/Ethernet, connect and disconnect a VPN, sleep/wake, and confirm the graph marks unavailable samples rather than producing a false spike. Open Network Explorer, inspect remote connections and history, hide the menu item, then reopen the app and confirm history continued to advance. Verify persistence after quit/relaunch and appearance settings from PulseHub.

For performance, use Activity Monitor or `top -l 6 -s 10 -pid $(pgrep -x NetworkPulse)` (ignore the first sample). Measure idle and during a transfer with the popover closed, then with Connections open. Include child `nettop`/`lsof` processes when measuring overhead; app-only CPU is not total collector cost. Initial goals: mean idle CPU below 0.5%, memory below 40 MB; these are targets, not verified claims. Inspect Energy impact on the actual hardware. The test target runs a native collector smoke on macOS, but it does not prove attribution precision or these performance goals.
