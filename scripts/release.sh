#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SKIP_NOTARIZE=0
VERSION_OVERRIDE=""

usage() {
    cat <<'EOF'
Usage: scripts/release.sh [--skip-notarize] [--version <X.Y.Z>]

Environment variables:
  CODESIGN_IDENTITY   Developer ID Application signing identity
                      (required unless --skip-notarize is passed)
  NOTARY_PROFILE      Keychain profile name created via:
                      xcrun notarytool store-credentials "<profile>" \
                        --apple-id "<email>" --team-id "<team>" --password "<app-specific-password>"
                      (required unless --skip-notarize is passed)

Examples:
  # Dry-run unsigned/ad-hoc DMG locally
  ./scripts/release.sh --skip-notarize

  # Full signed & notarized release DMG
  CODESIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
  NOTARY_PROFILE="dysplay-notary" \
  ./scripts/release.sh
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --skip-notarize)
            SKIP_NOTARIZE=1
            shift
            ;;
        --version)
            if [[ $# -lt 2 ]]; then
                echo "Missing value for --version" >&2
                exit 1
            fi
            VERSION_OVERRIDE="$2"
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Unknown argument: $1" >&2
            usage >&2
            exit 1
            ;;
    esac
done

IDENTITY="${CODESIGN_IDENTITY:--}"
NOTARY_PROFILE="${NOTARY_PROFILE:-}"

if [[ "$SKIP_NOTARIZE" -eq 0 ]]; then
    if [[ -z "$IDENTITY" || "$IDENTITY" == "-" ]]; then
        echo "Error: CODESIGN_IDENTITY must be set to a Developer ID Application certificate (or pass --skip-notarize)." >&2
        exit 1
    fi
    if [[ -z "$NOTARY_PROFILE" ]]; then
        echo "Error: NOTARY_PROFILE must be set to a notarytool keychain profile (or pass --skip-notarize)." >&2
        exit 1
    fi
fi

VERSION="$VERSION_OVERRIDE"
if [[ -z "$VERSION" ]]; then
    VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$ROOT_DIR/App/Info.plist")"
fi

export CODESIGN_IDENTITY="$IDENTITY"
"$ROOT_DIR/scripts/bundle-app.sh" --release

APP_DIR="$ROOT_DIR/build/Dysplay.app"
DMG_PATH="$ROOT_DIR/build/Dysplay-${VERSION}-arm64.dmg"

codesign --verify --deep --strict --verbose=2 "$APP_DIR"

if [[ "$SKIP_NOTARIZE" -eq 0 ]]; then
    SIGN_INFO="$(codesign -dvv "$APP_DIR" 2>&1)"
    if ! printf '%s\n' "$SIGN_INFO" | grep -q "Authority=Developer ID Application"; then
        echo "Error: $APP_DIR is not signed with a Developer ID Application certificate." >&2
        exit 1
    fi
fi

STAGING_DIR="$(mktemp -d "${TMPDIR:-/tmp}/dysplay-dmg.XXXXXX")"
cleanup() {
    rm -rf "$STAGING_DIR"
}
trap cleanup EXIT

ditto "$APP_DIR" "$STAGING_DIR/Dysplay.app"
ln -s /Applications "$STAGING_DIR/Applications"

rm -f "$DMG_PATH"
hdiutil create \
    -volname "Dysplay ${VERSION}" \
    -srcfolder "$STAGING_DIR" \
    -ov \
    -format UDZO \
    -imagekey zlib-level=9 \
    "$DMG_PATH"

if [[ "$IDENTITY" != "-" ]]; then
    codesign --force --sign "$IDENTITY" --timestamp "$DMG_PATH"
fi

if [[ "$SKIP_NOTARIZE" -eq 0 ]]; then
    xcrun notarytool submit "$DMG_PATH" \
        --keychain-profile "$NOTARY_PROFILE" \
        --wait
    xcrun stapler staple "$DMG_PATH"
    xcrun stapler validate "$DMG_PATH"
    spctl --assess --type open --context context:primary-signature -v "$DMG_PATH"
else
    echo "Skipped notarization (--skip-notarize)."
fi

SHA256="$(shasum -a 256 "$DMG_PATH" | awk '{print $1}')"
echo "Release DMG ready: $DMG_PATH"
echo "SHA-256: $SHA256"
