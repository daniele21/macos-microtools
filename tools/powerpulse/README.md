# PowerPulse (experimental)

Native read-only AppleSMC monitor, no sudo. Samples every five seconds while running. PSTR is the reported internal system/board estimate; PDTR is a DC-input fallback, never merged with PSTR. Neither is a validated wall AC meter. Zero/invalid/unavailable readings appear as missing. Compare with a physical energy meter before using for billing. Raw timestamped JSONL is retained under `~/Library/Application Support/PowerPulse/samples/` (one file per local day); UI shows the last hour raw, today's Wh/observed mean and seven days of daily summaries for the current source. Trapezoidal integration only across observed intervals <=12s in the same process session, source and local day; no integration over sleep, restart, source changes, or missing samples. Cross-midnight intervals are deliberately excluded. No automatic deletion or tariff estimate. Stop the app to stop collection. Hardware support and calibration remain to be verified.

`make test-powerpulse && make refresh-powerpulse`. Opt-in login via PulseHub or `make enable-powerpulse-login`. 

Community references: https://github.com/sebhildebrandt/macos-smc/blob/main/docs/smc-keys.md and https://github.com/metaspartan/mactop.
