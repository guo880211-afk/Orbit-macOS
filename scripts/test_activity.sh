#!/bin/zsh
set -eu
cd "${0:A:h}/.."
out=$(mktemp -d "${TMPDIR:-/tmp}/board-tests.XXXXXXXX")
trap 'rm -f "$out/test"; rmdir "$out"' EXIT
mkdir -p build/module-cache
xcrun swiftc -module-cache-path "$PWD/build/module-cache" -target arm64-apple-macosx14.0 -lsqlite3 Monitor/ScopedAccess.swift Sources/{Models,MonitorChannel,MonitorProtocol,MonitorBridge,GrokBotActivity,CloudStatus,ProviderFeeds,GrokCloud,LocalAgents,ProcessAndSessionDetector}.swift Tests/{ActivityTests,CloudStatusTests,ProviderFeedsTests,ScopedAccessTests,BotListTests,MonitorChannelTests,MonitorProtocolTests}.swift -o "$out/test"
"$out/test"
