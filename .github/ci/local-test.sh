#!/usr/bin/env bash
# Full native validation lane, equivalent to the source macOS build/test workflows.
# Called only from the private central runner for an owner-reviewed exact SHA.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
[[ "$(uname -s)" == Darwin && "$(uname -m)" == arm64 ]] || {
  echo "This lane requires Apple Silicon macOS" >&2; exit 2;
}
[[ "${SOURCE_SHA:-}" =~ ^[0-9a-f]{40}$ && "$(git rev-parse HEAD)" == "$SOURCE_SHA" ]] || {
  echo "Missing or mismatched reviewed source SHA" >&2; exit 2;
}
for cmd in make swiftc xcrun codesign plutil python3 sips ditto; do
  command -v "$cmd" >/dev/null || { echo "Missing prerequisite: $cmd" >&2; exit 127; }
done
xcrun --show-sdk-version
swiftc --version
umask 077
stage="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/microtools-ci.XXXXXX")"
trap 'rm -rf -- "$stage"' EXIT
mkdir -p "$stage/home"
# Avoid writes to the live user's installed apps, configuration and preferences.
export HOME="$stage/home"
export CFFIXED_USER_HOME="$HOME"
export XDG_CONFIG_HOME="$HOME/.config"
export XDG_CACHE_HOME="$HOME/.cache"
export XDG_DATA_HOME="$HOME/.local/share"
# Do not install global tooling or run refresh/login/launchd targets.
echo "::group::TunnelPulse, PulseHub and common contracts"
make test-tunnelpulse test-pulsehub test-macos-target test-menubar-contract test-menubar-layout test-pulse-appearance
echo "::endgroup::"
echo "::group::Native utilities"
make test-llmpulse test-portpulse test-menumeter build-menumeter test-thermalpulse test-powerpulse test-diskpulse test-networkpulse test-displaypulse test-runnerpulse test-terminalclip
echo "::endgroup::"
echo "::group::Bundle and installation checks (temporary HOME only)"
plutil -lint bin/LLMPulse.app/Contents/Info.plist
test -x bin/LLMPulse.app/Contents/MacOS/LLMPulse
codesign --verify bin/LLMPulse.app
xcrun vtool -show-build bin/LLMPulse.app/Contents/MacOS/LLMPulse
xcrun vtool -show-build bin/LLMPulse.app/Contents/MacOS/LLMPulseIngest
test -x bin/menumeter
plutil -lint bin/DisplayPulse.app/Contents/Info.plist
test -x bin/DisplayPulse.app/Contents/MacOS/DisplayPulse
test -s bin/DisplayPulse.app/Contents/Resources/DisplayPulse.icns
test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIconFile' bin/DisplayPulse.app/Contents/Info.plist)" = DisplayPulse.icns
if [[ -d /Library/Developer/CommandLineTools/SDKs ]]; then
  DEVELOPER_DIR=/Library/Developer/CommandLineTools xcrun --show-sdk-version
  DEVELOPER_DIR=/Library/Developer/CommandLineTools make -B build-runnerpulse
else
  echo "::notice::Standalone CLT SDK absent; macro guard still enforced."
fi
make HOME="$stage/home" install-runnerpulse install-terminalclip
for app in RunnerPulse TerminalClip; do
  test -x "$stage/home/.local/opt/$app.app/Contents/MacOS/$app"
  plutil -lint "$stage/home/.local/opt/$app.app/Contents/Info.plist"
done
echo "::endgroup::"
echo "::group::Cross-tool build and synthetic UI snapshot"
bash tools/shared/check-menubar-contract.sh --build
bin/LLMPulse.app/Contents/MacOS/LLMPulse --test-menu-layout
# PortPulse renders synthetic sample rows, never a live desktop capture.
bin/PortPulse.app/Contents/MacOS/PortPulse --ui-snapshot "$stage/portpulse-ui.png"
test -s "$stage/portpulse-ui.png"
sips -g pixelWidth -g pixelHeight "$stage/portpulse-ui.png"
# A private central artifact is optional; the local render and validation are mandatory.
mkdir -p ci-artifacts/macos-microtools
cp "$stage/portpulse-ui.png" ci-artifacts/macos-microtools/portpulse-ui.png
echo "::endgroup::"
echo "MACOS_MICROTOOLS_NATIVE_CI_PASS source=$SOURCE_SHA"
