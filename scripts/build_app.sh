#!/bin/zsh
set -euo pipefail

SCRIPT_DIR="${0:A:h}"
PROJECT_DIR="${SCRIPT_DIR:h}"
BUILD_DIR="${PROJECT_DIR}/build"
APP_NAME="AIStatusMiniBoard"
APP_BUNDLE="${BUILD_DIR}/星轨 Orbit.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"

mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"

echo "==> Compiling ${APP_NAME} (arm64-apple-macosx14.0, -O)..."
xcrun swiftc \
    -O -module-cache-path "$BUILD_DIR/module-cache" \
    -target arm64-apple-macosx14.0 \
    -framework AppKit \
    -framework SwiftUI \
    -framework Combine \
    -framework ServiceManagement \
    -lsqlite3 \
    "${PROJECT_DIR}/Sources/Models.swift" \
    "$PROJECT_DIR/Sources/MonitorProtocol.swift" \
    "$PROJECT_DIR/Sources/MonitorChannel.swift" \
    "${PROJECT_DIR}/Sources/MonitorBridge.swift" \
    "${PROJECT_DIR}/Sources/GrokCloud.swift" \
    "${PROJECT_DIR}/Sources/ProviderFeeds.swift" \
    "${PROJECT_DIR}/Sources/LocalAgents.swift" \
    "${PROJECT_DIR}/Sources/ProcessAndSessionDetector.swift" \
    "${PROJECT_DIR}/Sources/MonitorViewModel.swift" \
    "${PROJECT_DIR}/Sources/LaunchAtLoginManager.swift" \
    "${PROJECT_DIR}/Sources/FloatingPanel.swift" \
    "${PROJECT_DIR}/Sources/BoardView.swift" \
    "${PROJECT_DIR}/Sources/AppMain.swift" \
    -o "${MACOS_DIR}/${APP_NAME}"

cp "${PROJECT_DIR}/Resources/Info.plist" "${CONTENTS_DIR}/Info.plist"
if [[ -f "${PROJECT_DIR}/Resources/AppIcon.icns" ]]; then
    cp "${PROJECT_DIR}/Resources/AppIcon.icns" "${RESOURCES_DIR}/AppIcon.icns"
fi
grep -Eq '^[a-f0-9]{40}$' "$PROJECT_DIR/Resources/Monitor.cdhash"
cp "$PROJECT_DIR/Resources/Monitor.cdhash" "$RESOURCES_DIR/Monitor.cdhash"
codesign --force --sign - "${APP_BUNDLE}"
codesign --verify --deep --strict "${APP_BUNDLE}"

echo "==> Built and verified successfully: ${APP_BUNDLE}"
