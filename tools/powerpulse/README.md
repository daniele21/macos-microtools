# PowerPulse v0.1 — Mac energy monitor

Native macOS menu bar utility, focused on instantaneous power and original/aggregated history. Apple Silicon macOS 13+, no sudo, external packages, network or telemetry. Hardware validation is still required.

## Run

```sh
make test-powerpulse
make refresh-powerpulse
# Optional: start recording at every GUI login
make enable-powerpulse-login
```

The fixed-width menu bar shows the latest internal power reading in W, refreshed every 5 seconds. Click to open live power and history. Select the sensor explicitly, the rolling time window (5 min, 1 h, 24 h, 7 d, 30 d, 1 y) and resolution (raw, 1 min, 1 h, 1 d, 7 d or 30 d). The app uses coarser chart resolution for very long periods; raw CSV export always retains the selected period and original rows. Aggregation buckets are fixed epoch-aligned UTC durations, not calendar months.

History includes min, time-weighted average, sampled peak, integrated kWh, valid sample count and percentage of the selected period covered by valid adjacent samples. Missing values are not zero. Power between adjacent valid readings is approximated by trapezoidal integration. The app does not integrate across unavailable readings, process restarts, suspension or long gaps (>15 seconds), or clock jumps. Energy is attributed to the bucket containing the closing sample (edge granularity ~5 s). Peak is a sampled peak, not an instantaneous hardware maximum. All history is based on the selected source; the two sources are never summed or mixed. History records valid and missing readings while the app runs; it cannot measure while closed or asleep.

Local SQLite: `~/Library/Application Support/PowerPulse/power.sqlite3`. Both candidate sensor streams are stored at the original 5-second resolution with timestamps, nullable watts, covered seconds and energy Wh. No automatic deletion or downsampling. Aggregates are derived on demand, off the UI thread, not replacements for raw readings. Use the History folder button to locate the database and Export raw CSV for a readable export. The file grows over time; uninstall retains the history. No other micro-tool is changed. Auto-start is opt-in; use `make disable-powerpulse-login` to remove it.

## Measurement boundary

PSTR (internal total candidate) and PDTR (DC input candidate) are private SMC sensor keys. Their actual semantics, availability and response to load must be validated on the target Mac. Neither is guaranteed to report full AC power at the wall. A physical wall power meter is required for validated wall consumption. No guessing, component sums, silent fallback or privilege escalation. If the selected sensor returns no positive valid reading, the menu bar shows a dash. The app samples both candidate streams, but only displays one at a time.

## Hardware discovery (phase 0)

From the repository root:

```sh
make test-powerpulse-probe
make build-powerpulse-probe
./bin/powerpulse-probe --samples 5 --interval 1 > powerpulse-idle.json
```

Repeat while a normal existing build or local LLM inference is active:

```sh
./bin/powerpulse-probe --samples 5 --interval 1 > powerpulse-load.json
```

Share both JSON reports to determine which sensors respond under load. Do not start a synthetic stress test merely to collect a report. Default: 3 samples, 1 second apart. Range: 1–60 samples, 0.25–10 seconds per interval.

## Interpretation

- IOReport Energy Model: raw channel labels, units, interval deltas and calculated watts for recognized energy units. Channels may overlap (CPU aggregate versus clusters, for example); do not sum them indiscriminately.
- AppleSMC: PSTR (system-total candidate), PDTR (DC-input candidate), fan-count and RPM keys, selected temperature keys. The actual meanings and availability must be confirmed on each hardware model. No enumeration of arbitrary keys.
- Both PSTR and PDTR are internal readings, not necessarily AC wall draw. They are separate candidates, not additive. A wall meter is needed for actual AC energy validation.
- Missing or unsupported sensors have absent numeric values and an explicit status. A zero energy delta or zero watt sensor is marked zero_unverified; this may represent idle or a frozen/blocked counter.
- macOS 27 can expose Energy Model channels without updating them for unprivileged callers. Compare actual idle and load results. No attempt is made to bypass access controls or use a private entitlement.
- The discovery CLI is short-lived; the separate menu bar app persists only power readings. CLPC fallback, process attribution, fan control, temperature aggregation and cost calculation are out of scope.
- Reports contain model identifier and macOS version, but do not collect a serial number, username, process names or commands.

## Probe tests

`make test-powerpulse-probe` builds and executes deterministic tests for unit conversion, invalid values and SMC payload decoding. This does not certify private API behavior. Native Apple Silicon hardware validation is required separately. On a non-macOS machine the source can compile for its portable `--self-test` only.

## Technical references

- Apple OSS PowerManagement: https://github.com/apple-oss-distributions/PowerManagement
- IOReport compatibility and counter limitations: https://github.com/vladkens/macmon
- SMC protocol and type notes: https://github.com/omar16100/fanpro/blob/main/docs/smc_reference.md

The probe resolves private IOReport symbols at runtime; neither private ABI nor SMC keys have public stability guarantees. Only key-info and read commands are sent to AppleSMC.
