# ThermalPulse

Independent native menu bar monitor. CPU/GPU readings are the maximum valid discovered Apple Silicon SMC temperatures, not calibrated die-wide values. Missing readings are not zero. Fans show actual RPM; fanless systems are distinct from unavailable sensors. Read-only, no sudo. Samples every 5 seconds open / 15 seconds closed, with five-minute in-memory history and sample-weighted summaries. The details checkbox reveals sensor counts, fan range and history. No persistence or energy estimate.

`make test-thermalpulse && make refresh-thermalpulse` installs and opens it. Login is opt-in via PulseHub or `make enable-thermalpulse-login`.
