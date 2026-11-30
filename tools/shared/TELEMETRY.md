# PulseHub shared telemetry (schema 1)

All monitoring tools now publish bounded, content-free operational metrics to the same local archive:
`~/Library/Application Support/PulseHub/telemetry/<source>/YYYY-MM-DD.jsonl`.

A JSON line has schema (1), UTC ISO-8601 timestamp, source, numeric metrics, optional state, and optional sampler session ID. An absent metric is unavailable, not zero. Each stream has daily files, permission 0600; newly created directories use 0700. Writes are asynchronous, file-locked and append-only. A malformed row is skipped; a failure is logged without stopping a tool. No collector daemon, API, database or network dependency. No automatic deletion of past records. No backfill of earlier per-tool archives in this change.

## Producers

| Stream | Metric(s) | Cadence |
| --- | --- | --- |
| powerpulse | watts, SMC source, uptime, sampler session, tariff, calibration | existing 5 s samples |
| thermalpulse | CPU/GPU Celsius, maximum fan RPM | 5 s |
| menumeter | CPU/GPU percent, RAM total/used bytes | at most every 15 s |
| llmpulse-korgis | observed instance/process count, sum of ps CPU %, sum of RSS bytes, RSS share of physical RAM, global GPU utilization, presence state | 5 s and state changes |
| llmpulse-codex / claude / antigravity | indexed quota window used percentages (up to 32) | new observed snapshots |
| runnerpulse-local / remote | count of local/fresh snapshots; running/queued remote jobs | local at most 15 s, remote on refresh |
| portpulse | TCP/network listener counts | on scan, rate limited |
| displaypulse / displaypulse-screens | requested brightness percent and mode; screen count | events |
| linkedinpulse | coarse badge state | transitions and rate-limited repeats |
| whatspulse | unread indicator, availability | sampled, rate limited |
| terminalclip | copy attempt count (no clipboard or command content) | events |

No credentials, account names, process command lines, clipboard output, chat text, notification text, ports, addresses, or prompts/responses are persisted. Quota window indexes are snapshot-local; do not assume semantic identity across changed group ordering. Brightness is a request, not measured display power. A TerminalClip attempt is not proof of copy success.

## Korgis

Independent 26pt LLMPulse item. Passive `/bin/ps` sampling discovers direct `local-llm serve` or `korgis serve` and Python console-script invocation, recursively includes descendants, excludes unrelated llama-server processes. No Korgis API or repository changes. A process being present is not evidence that inference is currently generating. CPU is the macOS ps estimate (sum can exceed 100%); RSS may double-count shared pages. Detached workers and unrecognized launch modes are not guaranteed to be included. Verify recognition on the actual Mac.

The popover shows the latest five minutes of observed CPU, GPU and RAM samples and system energy during sampled process presence. The correlation reads bounded recent slices of the shared archive and intersects valid power intervals with consecutive Korgis-present observations; it does not interpolate long gaps, mix SMC sources or bridge PowerPulse sampler restarts. Cost uses matching tariff/calibration values on both power endpoints. The result is gross system energy, not an isolated Korgis cost; process presence includes idle. GPU is the maximum reported device utilization from the shared read-only IOKit GPU reader (system-wide, not attributable to Korgis). It is stored as gpu_system_percent, independently of process presence. RAM percentage is summed process RSS divided by physical RAM and may include shared pages. CPU uses summed ps percentages (100% per logical core). Missing readings remain absent. Token counts, inference boundaries, incremental energy and GPU-per-process are not claimed. A missing overlap is unavailable.

PulseHub's Telemetry button opens the common archive. A searchable/aggregated in-app historical dashboard and disk-space/retention settings are future work. Existing tool caches and PowerPulse raw history remain intact.

## Verification

Run `make test-pulse-telemetry`, then native `make test-llmpulse test-powerpulse test-thermalpulse test-menumeter test-runnerpulse test-portpulse test-displaypulse test-linkedinpulse test-terminalclip test-pulsehub` (see Makefile for supported targets). Refresh tools to activate their producers. Check the real Korgis process tree, native popover, light/dark mode, source gaps, and archive permissions. Tests cover matching, exclusion, multiple instances, append/read, invalid source, energy overlap, missing data and sampler restarts.
