# PulseHub brand system

**Your tools, under control.** A modular control center for macOS.

The six rounded colored modules represent the independent utilities; the central white waveform represents a shared point of control. The native icon uses a light, softly shaded rounded-square tile. The artwork is a scalable, code-based adaptation of the approved concept, not a crop of the concept image.

| Token | Hex | Role |
|---|---|---|
| Deep Navy | #0B1E3A | Wordmark / primary text on light surfaces |
| Electric Blue | #0A84FF | Brand accent |
| Cyan | #22D3F6 | Display / module identity |
| Violet | #A78BFA | Developer / AI module identity |
| Mint | #34D399 | Active state / monitoring |
| Light Neutral | #F2F5FB | Light canvas |

Use native SF system typography; bold titles, semibold headings, regular body, monospaced figures and logs. Keep gradients in artwork, not operational surfaces. Use adaptive neutral surfaces, subtle 1pt borders, 8–14pt radii and native controls. On light surfaces, use darker variants for foreground accents and status text; never communicate status only by color. Dark mode follows the system appearance. The module palette is illustrative, not a health signal.

Build generates the PNG mark and all ten standard iconset files from assets/render-brand.swift and packages a PulseHub.icns before codesigning. No external design tools are required. The same mark is used in the launcher sidebar. This brand kit applies to PulseHub only, not the independent tool bundles.
