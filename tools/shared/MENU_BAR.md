# Pulse menu-bar design contract

All menu-bar utilities use `PulseMenuBar` in `tools/shared/PulseUI.swift`.
Do not create NSStatusItems directly or assign arbitrary item lengths.

- Icon plus value: create with `PulseMenuBar.make()`, then call
  `PulseMenuBar.apply(item, symbol:label:)`. The renderer measures the actual
  label at each update, with 2 pt outer insets and 2 pt icon/text gap.
  It resizes only when measured width changes; digit-count changes can move
  adjacent extras. Do not pad numbers or reserve an invisible alert slot.
- Icon only: `PulseMenuBar.make()` and `applyIcon(item, symbol:)` or
  `applyIcon(item, image:)` for a custom logo. Its width is measured from the icon itself. Preserve an accessible label and tooltip.
- Multiple styled text runs: `apply(item, icon:title:)`.
- Independent semantic colors: `applyNativeTitle` or `applyMixed`.
  The shared passive drawing view avoids AppKit cell padding while preserving
  semantic colors, native button click handling and accessibility.
- Every native menu tool must include `$(PULSE_MENU_UI)` in its build recipe
  and dependency list. PulseHub fingerprints the shared source tree; refresh
  all affected tools after merging into main.
- macOS can impose additional spacing outside the status item. Do not change
  global user preferences or other applications' menu extras.

Run `make test-menubar-contract` to check the contract. CI discovers and
builds the menu tools on macOS. PulseHub is a desktop launcher.

## Single source of geometry

All width calculations use the same content-width function; template and colored rendering share the same layout/draw routine. LinkedIn's notification badge also inherits the shared inset via attachBadge. Icon-only items use the intrinsic image width plus the common insets; icon-plus-label items use the common icon slot. AppKit's own outer menu spacing and transparent pixels within custom icons are outside the contract. No per-tool padding constants are permitted. Run `make test-menubar-layout` on macOS to validate geometry and real status-item widths for all presentation modes.
