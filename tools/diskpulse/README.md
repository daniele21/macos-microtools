# DiskPulse

A native, manually launched macOS 13+ disk review utility. Open with PulseHub or `open ~/.local/opt/DiskPulse.app`. It has a passive icon in the menu bar, styled through PulseAppearance; left-click to open the analysis window, right-click to quit. Closing the window cancels any in-flight scan and leaves only the idle shortcut. Quit DiskPulse to remove the icon and process. No login agent, disk monitoring, appearance polling, network use, scheduled scans or automatic deletion. Install does not start the app.

- Choose a folder (home by default; choose Downloads for a narrower/faster scan). Scan or stop explicitly.
- Summary and folder breakdown update progressively, with searchable, sortable large-file results and a selected-file inspector.
- The scanner reads metadata, not content, on one utility-priority queue. It retains the largest 5,000 matching entries (100 MB logical or allocated minimum), and aggregates smaller entries by top-level folders. The bounded snapshot is saved as private local JSON on completion. The previous scan is backed up before replacement; a cancelled scan restores prior results. Export original scan, import a saved scan and restore previous scan are available from the menu. No persistent database or background index is needed.
- Directory symlinks, separate mounted volumes, Trash and standard cloud storage directories are skipped. Unavailable entries are counted, not silently reported as scanned. Full Disk Access may be needed for protected directories; no elevation is requested.
- Results show logical and allocated bytes separately, with creation, modification and optional access metadata. Access date is not a reliable last-used signal. Allocated totals are approximate and may include shared/hard-linked blocks (or logical fallback when allocated size is unavailable); nothing guarantees reclaimable bytes.
- Finder reveal works for selected rows. Trash is opt-in; completed saved scans can be used without rescanning. Selected files are checked immediately before confirmation and again immediately before moving to Trash, with specific reasons when blocked. System/application data and selected sensitive locations are excluded. DiskPulse never empties Trash. The original scan remains intact; a separate review log tracks successful moves. Repeated actions do not require a complete scan.
- Overview displays original aggregate occupied-space totals by top-level folder and category/containing-folder breakdowns of the remaining retained large files. Click a row to drill into the existing results. Older-file totals are based on modification date, not last use. Coverage is limited by the original scan.
- This release uses scoped direct scans rather than Spotlight, so it avoids dependence on index coverage. It doesn't yet detect duplicates or track historical growth.

## Development

```sh
make test-diskpulse
make test-pulsehub
make install-diskpulse
open ~/.local/opt/DiskPulse.app
```

The scanner tests use temporary fixture files, not personal data. Native UI build needs macOS/Swift CLT. Validate normal and dark appearance, resize, keyboard multi-selection, cancel, empty results and denied folders on a Mac. Installing does not start the app.
