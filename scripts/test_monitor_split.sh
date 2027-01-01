#!/bin/zsh
# Exercise the ordinary board upgrade without launching anything or changing any grants.
set -euo pipefail
cd "${0:A:h}/.."
monitor="${1:-/Applications/星轨监测 Orbit Monitor.app}"
board="build/星轨 Orbit.app"
pin=$(cat Resources/Monitor.cdhash)
[[ "$pin" =~ '^[a-f0-9]{40}$' ]]
verify_monitor() {
    codesign --verify --strict -R="identifier \"com.yuan.OrbitMonitor\" and cdhash H\"$pin\"" "$monitor"
    shasum -a 256 "$monitor/Contents/MacOS/OrbitMonitor" "$monitor/Contents/Info.plist" "$monitor/Contents/_CodeSignature/CodeResources"
}
before=$(verify_monitor)
./scripts/build_app.sh
cmp Resources/Monitor.cdhash "$board/Contents/Resources/Monitor.cdhash"
[[ "$before" == "$(verify_monitor)" ]]
boardSymbols=$(nm -u "$board/Contents/MacOS/AIStatusMiniBoard")
monitorSymbols=$(nm -u "$monitor/Contents/MacOS/OrbitMonitor")
if grep -Eq '_(AX|kAX)' <<<"$boardSymbols"; then
    echo "Unexpected accessibility symbols in board" >&2
    exit 1
fi
grep -q '_AXIsProcessTrustedWithOptions' <<<"$monitorSymbols"
if grep -Eq '_AX(UIElement(PerformAction|SetAttributeValue|PostKeyboardEvent)|MakeProcessTrusted)' <<<"$monitorSymbols"; then
    echo "Unexpected accessibility write access" >&2
    exit 1
fi
echo "Independent monitor unchanged. Board has no AX calls."
