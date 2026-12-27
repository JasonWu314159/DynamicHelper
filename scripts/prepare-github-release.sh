#!/bin/bash
# Build (or accept an existing signed Release .app), package and sign it,
# then generate Sparkle's signed appcast for a public GitHub Release.
# No tags, commits, uploads, credentials, or release publication are performed.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/scripts/sparkle-tools.sh"
PB=/usr/libexec/PlistBuddy

usage() { echo "Usage: $0 VERSION BUILD_NUMBER [PATH_TO_EXISTING_RELEASE_APP]" >&2; exit 2; }
[[ $# -ge 2 && $# -le 3 ]] || usage
VERSION="$1"
BUILD="$2"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$BUILD" =~ ^[1-9][0-9]*$ ]] || usage
OUT="$ROOT/dist/github/$VERSION"
[[ ! -e "$OUT" ]] || { echo "Output already exists: $OUT (refusing to overwrite a release)." >&2; exit 1; }

PUB="$("$PB" -c 'Print :SUPublicEDKey' "$ROOT/DynamicHelper/Info.plist")"
valid_public_key "$PUB" || { echo "First run scripts/configure-update-signing.sh." >&2; exit 1; }

if [[ $# == 3 ]]; then
    APP="$3"
else
    /usr/bin/xcodebuild -project "$ROOT/DynamicHelper.xcodeproj" -scheme DynamicHelper \
        -configuration Release -destination 'generic/platform=macOS' \
        -derivedDataPath "$ROOT/.build/release-build" \
        -clonedSourcePackagesDirPath "$ROOT/.build/release-packages" \
        MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD" build
    APP="$ROOT/.build/release-build/Build/Products/Release/DynamicHelper.app"
fi

BIN="$(find_sparkle_bin "$ROOT")"
[[ "$("$BIN/generate_keys" -p)" == "$PUB" ]] || {
    echo "The Keychain publisher key does not match DynamicHelper's embedded public key." >&2
    exit 1
}
[[ -d "$APP" && -f "$APP/Contents/Info.plist" ]] || { echo "Release app not found: $APP" >&2; exit 1; }
PLIST="$APP/Contents/Info.plist"
EXPECTED_FEED="https://github.com/JasonWu314159/DynamicHelper/releases/latest/download/appcast.xml"
[[ "$("$PB" -c 'Print :CFBundleIdentifier' "$PLIST")" == "com.jason.DynamicHelper" &&
   "$("$PB" -c 'Print :CFBundleShortVersionString' "$PLIST")" == "$VERSION" &&
   "$("$PB" -c 'Print :CFBundleVersion' "$PLIST")" == "$BUILD" &&
   "$("$PB" -c 'Print :SUPublicEDKey' "$PLIST")" == "$PUB" &&
   "$("$PB" -c 'Print :SUFeedURL' "$PLIST")" == "$EXPECTED_FEED" ]] || {
    echo "Built app's bundle ID, version, build, update key or feed is incorrect." >&2
    exit 1
}
[[ "$("$PB" -c 'Print :SURequireSignedFeed' "$PLIST")" == "true" &&
   "$("$PB" -c 'Print :SUVerifyUpdateBeforeExtraction' "$PLIST")" == "true" &&
   "$("$PB" -c 'Print :SURequireFeedBundleIdentifier' "$PLIST")" == "true" ]] || {
    echo "Built app does not require signed update feeds and archives." >&2
    exit 1
}
[[ -d "$APP/Contents/Frameworks/Sparkle.framework" ]] || { echo "Sparkle framework is missing." >&2; exit 1; }
/usr/bin/codesign --verify --deep --strict "$APP"

# Build the output in temporary storage first; do not produce a partially
# signed release directory if packaging or signature generation fails.
STAGING="$(/usr/bin/mktemp -d)"
trap 'rm -rf "$STAGING"' EXIT
ZIP="DynamicHelper-$VERSION.zip"
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$APP" "$STAGING/$ZIP"
PREFIX="https://github.com/JasonWu314159/DynamicHelper/releases/download/$VERSION/"
"$BIN/generate_appcast" --download-url-prefix "$PREFIX" "$STAGING"
FEED="$STAGING/appcast.xml"
[[ -s "$FEED" ]] || { echo "Sparkle did not generate appcast.xml." >&2; exit 1; }
/usr/bin/xmllint --noout "$FEED"
grep -q 'sparkle:edSignature' "$FEED" || { echo "Missing archive signature in appcast." >&2; exit 1; }
grep -Fq "$PREFIX$ZIP" "$FEED" || { echo "Incorrect asset URL in appcast." >&2; exit 1; }

mkdir -p "$(dirname "$OUT")"
mkdir "$OUT"
cp "$STAGING/$ZIP" "$FEED" "$OUT/"
echo "Prepared release assets at:"
echo "$OUT/$ZIP"
echo "$OUT/appcast.xml"
echo "Create a PUBLIC, stable GitHub Release with tag $VERSION (not v$VERSION). Upload BOTH files without editing the signed appcast."
echo "Ensure build $BUILD is greater than every previously distributed build."
