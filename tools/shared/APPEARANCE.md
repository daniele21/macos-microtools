# Pulse appearance

PulseHub is the single editor for menu-bar presentation. Preferences are per user, stored atomically at `~/Library/Application Support/PulseHub/appearance.json` (schema version 1), separate from the source checkout, build output, and installed apps. No cloud synchronization. Restarting, updating or closing the launcher does not delete settings.

All production items register stable IDs using `PulseMenuBar.make(id: "tool-id")`; multi-item tools use a stable suffix. The renderer caches each original payload, applies the preset or individual override, and redraws after a distributed notification or the five-second reconciliation. Native defaults preserve the prior AppKit path; custom styles reuse the same sizing and passive rendering view. The notification badge stays above the view.

The editor shows illustrative sample values, not telemetry. Applying a preset leaves complete per-item overrides intact. Use preset removes an override; Reset all restores native. Corrupt or unsupported settings are not silently replaced by the editor. Existing clients retain their last valid preferences until a valid file is available.

New tools use a stable ID matching their discovered directory, and get generic preset support; add a shared item descriptor for richer sample previews or multiple items. Semantic live threshold configuration is not part of this first implementation. Native status highlights, wallpaper-dependent contrast, icon substitution, badge placement, and custom rendering should be checked on the actual macOS menu bar.
