#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
RES="$ROOT/bin/PulseHub.app/Contents/Resources"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$RES" "$TMP/PulseHub.iconset"
/usr/bin/swift "$@" "$ROOT/tools/pulsehub/assets/render-brand.swift" "$TMP/PulseHub.iconset" "$RES/PulseHubMark.png"
/usr/bin/iconutil -c icns "$TMP/PulseHub.iconset" -o "$RES/PulseHub.icns"
test -s "$RES/PulseHubMark.png"
test -s "$RES/PulseHub.icns"
