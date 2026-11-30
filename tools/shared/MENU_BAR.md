# Pulse menu-bar design contract

All menu-bar utilities use `PulseMenuBar` in `tools/shared/PulseUI.swift`.
Do not create NSStatusItems directly or assign arbitrary item lengths.

- Icon plus value: provide representative maximum-width labels to
  `PulseMenuBar.width`, create with `PulseMenuBar.make(width:)`, and render
  with `PulseMenuBar.apply`. The shared renderer owns the 2 pt outer inset,
  2 pt internal gap, font and icon geometry. Keep the reservation fixed during
  live updates.
- Icon only: `PulseMenuBar.makeIcon()` and `applyIcon` (or `applyImage`
  for a custom logo). Preserve an accessible label and tooltip.
- Multiple styled text runs: `width(attributed:)` and `image(icon:title:width:)`.
  Only a deliberate change of display density should resize an item.
- Independent semantic colors: `nativeWidth` and `applyNativeTitle` or
  `applyMixed` preserve AppKit's appearance handling. The system cell needs
  additional native insets; don't add local padding.
- Every native menu tool must include `$(PULSE_MENU_UI)` in its build recipe
  and dependency list. This includes new tools. PulseHub already fingerprints
  the shared source tree; changes become available for all installed tools
  after merging into main and refreshing through PulseHub.

Run `make test-menubar-contract` to check the contract. The CI job discovers
menu tools from source and builds them on macOS, so new menu tools are checked
without an explicit list. PulseHub is a desktop launcher, not a menu extra.
