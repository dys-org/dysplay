#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIGURATION="debug"

if [[ "${1:-}" == "--release" || "${1:-}" == "release" ]]; then
    CONFIGURATION="release"
elif [[ "${1:-}" == "--debug" || "${1:-}" == "debug" || -z "${1:-}" ]]; then
    CONFIGURATION="debug"
else
    echo "Usage: $0 [--debug|--release]" >&2
    exit 1
fi

if [[ -z "${SDKROOT:-}" && -d "/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk" ]]; then
    export SDKROOT="/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk"
fi

SWIFT_FLAGS=(--arch arm64)
if [[ "${SWIFT_DISABLE_SANDBOX:-0}" == "1" ]]; then
    SWIFT_FLAGS+=(--disable-sandbox)
fi

swift build "${SWIFT_FLAGS[@]+"${SWIFT_FLAGS[@]}"}" --package-path "$ROOT_DIR" -c "$CONFIGURATION" --product DysplayApp
BIN_DIR="$(swift build "${SWIFT_FLAGS[@]+"${SWIFT_FLAGS[@]}"}" --package-path "$ROOT_DIR" -c "$CONFIGURATION" --show-bin-path)"
EXECUTABLE="$BIN_DIR/DysplayApp"

APP_DIR="$ROOT_DIR/build/Dysplay.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$EXECUTABLE" "$MACOS_DIR/DysplayApp"
cp "$ROOT_DIR/App/Info.plist" "$CONTENTS_DIR/Info.plist"
if [[ -f "$ROOT_DIR/App/AppIcon.icns" ]]; then
    cp "$ROOT_DIR/App/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"
fi

IDENTITY="${CODESIGN_IDENTITY:--}"
CODESIGN_ARGS=(--force --sign "$IDENTITY" --entitlements "$ROOT_DIR/App/Dysplay.entitlements")
if [[ "$IDENTITY" == "-" ]]; then
    CODESIGN_ARGS+=(--timestamp=none)
else
    CODESIGN_ARGS+=(--options runtime --timestamp)
fi

codesign "${CODESIGN_ARGS[@]}" "$APP_DIR"

echo "Bundled $APP_DIR ($CONFIGURATION)"
