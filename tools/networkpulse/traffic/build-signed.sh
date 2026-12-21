#!/bin/bash
# The standard build stays ad-hoc signed and never contains a system extension.
set -euo pipefail
[[ $(uname -s) == Darwin ]] || { echo 'Signed traffic control requires macOS' >&2; exit 1; }
: "${NETWORKPULSE_SIGN_ID:?Developer ID Application signing identity required}"
: "${NETWORKPULSE_TEAM_ID:?Apple Developer team ID required}"
: "${NETWORKPULSE_APP_PROFILE:?Host Developer ID provisioning profile required}"
: "${NETWORKPULSE_EXTENSION_PROFILE:?Provider Developer ID provisioning profile required}"
[[ "$NETWORKPULSE_TEAM_ID" =~ ^[A-Z0-9]{10}$ ]] || { echo 'Invalid team ID' >&2; exit 1; }
[[ -f "$NETWORKPULSE_APP_PROFILE" && -f "$NETWORKPULSE_EXTENSION_PROFILE" ]] || { echo 'Provisioning profile missing' >&2; exit 1; }
base=tools/networkpulse/traffic
out=bin/NetworkPulseTraffic/NetworkPulse.app
# Stage separately from the normal PulseHub artifact. Never overwrite an installed app.
mkdir -p bin/NetworkPulseTraffic
stage=$(mktemp -d bin/NetworkPulseTraffic/.stage.XXXXXX)
trap 'rm -rf "$stage"' EXIT
app="$stage/NetworkPulse.app"
provider="$app/Contents/Library/SystemExtensions/com.daniele.networkpulse.traffic.systemextension"
ditto bin/NetworkPulse.app "$app"
mkdir -p "$provider/Contents/MacOS"
cp bin/networkpulse-traffic-provider "$provider/Contents/MacOS/TrafficProvider"
sed "s/TEAM_ID/$NETWORKPULSE_TEAM_ID/g" "$base/Info.plist" > "$provider/Contents/Info.plist"
cp "$NETWORKPULSE_EXTENSION_PROFILE" "$provider/Contents/embedded.provisionprofile"
cp "$NETWORKPULSE_APP_PROFILE" "$app/Contents/embedded.provisionprofile"
plutil -lint "$provider/Contents/Info.plist"
codesign --force --options runtime --timestamp --entitlements "$base/provider.entitlements" --sign "$NETWORKPULSE_SIGN_ID" "$provider"
codesign --force --options runtime --timestamp --entitlements "$base/host.entitlements" --sign "$NETWORKPULSE_SIGN_ID" "$app"
codesign --verify --deep --strict "$app"
rm -rf "$out"; mv "$app" "$out"
echo "Signed bundle built at $out; install manually under /Applications and explicitly authorize in NetworkPulse. Not notarized."
