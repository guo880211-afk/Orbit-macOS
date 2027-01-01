#!/bin/zsh
# Only for an intentional monitor release. Never run during board updates.
set -eu
cd "${0:A:h}/.."
mkdir -p build/module-cache build/monitor-release
out="$(mktemp -d "$PWD/build/monitor-release/release.XXXXXXXX")"
app="$out/星轨监测 Orbit Monitor.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
xcrun swiftc -O -module-cache-path "$PWD/build/module-cache" -target arm64-apple-macosx14.0 \
  Sources/{MonitorProtocol,MonitorChannel,GrokBotActivity,CloudStatus}.swift \
  Monitor/{ScopedAccess,MonitorMain}.swift -o "$app/Contents/MacOS/OrbitMonitor"
cp Resources/MonitorInfo.plist "$app/Contents/Info.plist"
cp Resources/AppIcon.icns "$app/Contents/Resources/"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
codesign -dvvv "$app" 2>&1 | sed -n 's/^CDHash=//p' > "$out/Monitor.cdhash"
grep -Eq '^[a-f0-9]{40}$' "$out/Monitor.cdhash"
echo "$out"
