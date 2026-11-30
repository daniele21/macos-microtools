# PowerPulse energy cost

- Menu bar is unchanged; estimates live in the popover.
- Enter the variable electricity cost (including variable taxes, excluding fixed fees) and an optional calibration multiplier. Defaults: EUR 0.30/kWh and 1.0; these are illustrative, not a measured wall-power tariff or calibration.
- Observed cost = integrated Wh / 1000 × calibration × tariff. Days with no valid intervals are missing, not free energy. The 7/30-day windows include today. Only the active SMC source is shown; board and DC-input samples are never combined. Existing integration excludes gaps, session/source changes and intervals spanning midnight.
- The current tariff and calibration revalue all archived energy; historical billing rates are not stored. The 30-day and annual projections assume continuous 24/7 operation at the observed mean power over the last seven calendar days, not actual future billing.
- The 30-day aggregate is rebuilt from the existing JSONL archive on startup; only two days of raw samples are retained in memory. All files remain on disk. No network calls.
- Test: `make test-powerpulse` on macOS, then `make refresh-powerpulse`. Check the popover at narrow menu bar widths, light/dark mode, tariff edit and both history ranges.

## Proposed second phase: correlate with local LLM workloads

LLMPulse currently monitors provider quota snapshots, not local token generation. Quota changes cannot be converted into Mac energy per token. Keep the existing provider UI independent.

A local runtime adapter should emit versioned events with run ID, model/runtime, start/end timestamps, prompt/generated token counts (if known), status, and machine identity. Do not retain prompts or responses. Start with one instrumented local runtime and a command wrapper; later adapt other engines. Correlate on the same host only. PowerPulse is the source of energy readings, with no second sampler.

For each run, integrate the overlapping valid power intervals, report observed coverage and sensor source, and estimate incremental energy above a separately measured idle baseline. Gross system energy and incremental estimates must remain distinct. Do not attribute overlapping workloads individually unless independent attribution is available; report shared/ambiguous instead. No tokens means no per-token metric. No valid power coverage means no estimate. Preserve tariff/calibration metadata with derived results or explicitly revalue on display.

Start with gross Wh, estimated electricity cost, duration, coverage, and optional output tokens. Then add incremental Wh, J/output-token, Wh/1k output tokens, and throughput. Use a minimum coverage gate for benchmarks, exclude incomplete runs, and compare the same prompt, workload, hardware, quantization and runtime. Show a separate Local inference section in LLMPulse; do not imply that remote provider compute energy is measured.

This document is a proposal only; no LLMPulse runtime/UI code changes are included in phase one.
