# Pulse modular monitoring rollout

SystemPulse owns resource contention and process attribution; ThermalPulse owns sensor readings and cooling; PowerPulse will own explicitly scoped energy measurements and persistent history. PowerPulse now has an experimental read-only SMC PSTR/PDTR implementation; physical measurement validation remains open. Do not equate SoC power with wall power. PulseHub remains install/update/login management, not a sensor daemon. Shared native UI tokens and read-only SMC infrastructure are reused. Validate all three menubar modes with 0/100/missing values, overview sizing, resource navigation, process row expansion, thermal sensor availability and fanless readings on physical Mac. No automatic migration to running ThermalPulse; opt in independently.

## PowerPulse follow-up

1. Inventory hardware-supported read-only sources, compare against an external wall power meter, document whether the signal covers SoC, system or AC input.
2. Record timestamped watts and source, explicit gaps across sleep and unavailable samples; integrate watt-hours only over observed intervals. No extrapolation across gaps.
3. Persist raw samples plus hourly/day aggregates locally with retention, export and coverage. Provide instant watts, today Wh, history and optional tariff estimate. Keep source scope in each view.
4. Experimental bundle, login, build, CI and PulseHub discovery are implemented; validate source on real hardware before stable release. No invented measurements.
