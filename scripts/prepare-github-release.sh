#!/bin/bash
# Build (or accept an existing signed Release .app), package and sign it,
# then generate Sparkle's signed appcast for a public GitHub Release.
# After successful packaging, sync the app target version in Xcode.
# No tags, commits, uploads, credentials, or release publication are performed.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/scripts/sparkle-tools.sh"
PB=/usr/libexec/PlistBuddy
PROJECT="$ROOT/DynamicHelper.xcodeproj/project.pbxproj"
VERSION_SYNC="$ROOT/scripts/sync-release-version.py"

usage() { echo "Usage: $0 [--dry-run] VERSION [BUILD_NUMBER [PATH_TO_EXISTING_RELEASE_APP]]" >&2; exit 2; }
DRY_RUN=false
if [[ "${1:-}" == "--dry-run" ]]; then
    DRY_RUN=true
    shift
fi
[[ $# -ge 1 && $# -le 3 ]] || usage
VERSION="$1"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || usage
if [[ $# == 1 ]]; then
    BUILD="$(python3 "$VERSION_SYNC" next "$PROJECT" "$VERSION")"
else
    BUILD="$2"
fi
[[ "$BUILD" =~ ^[1-9][0-9]*$ ]] || usage
OUT="$ROOT/dist/github/$VERSION"
[[ ! -e "$OUT" ]] || { echo "Output already exists: $OUT (refusing to overwrite a release)." >&2; exit 1; }

python3 "$VERSION_SYNC" check "$PROJECT" "$VERSION" "$BUILD"
echo "Preparing DynamicHelper $VERSION (build $BUILD)."
if [[ "$DRY_RUN" == "true" ]]; then
    echo "Dry run: no build, signing, files or project changes performed."
    exit 0
fi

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
[[ "$("$PB" -c 'Print :SUAllowsAutomaticUpdates' "$PLIST")" == "false" ]] || {
    echo "Built app must require user confirmation before downloading updates." >&2
    exit 1
}
[[ -d "$APP/Contents/Frameworks/Sparkle.framework" ]] || { echo "Sparkle framework is missing." >&2; exit 1; }
# Finder/File Provider can attach FinderInfo or resource forks to copied XPC
# bundles, which macOS refuses during strict signature validation. Clean only
# these prohibited attributes on a temporary copy; never modify the original
# app, its signed files, quarantine attributes, or signing requirements.
STAGING="$(/usr/bin/mktemp -d)"
trap 'rm -rf "$STAGING"' EXIT
CLEAN_APP="$STAGING/DynamicHelper.app"
ARCHIVES="$STAGING/archives"
mkdir "$ARCHIVES"
/usr/bin/ditto "$APP" "$CLEAN_APP"
echo "Removing prohibited FinderInfo/resource fork metadata from the packaging copy…"
/usr/bin/xattr -rd com.apple.FinderInfo "$CLEAN_APP"
/usr/bin/xattr -rd com.apple.ResourceFork "$CLEAN_APP"
/usr/bin/codesign --verify --deep --strict "$CLEAN_APP"

# Build the output in temporary storage first; do not produce a partially
# signed release directory if packaging or signature generation fails.
ZIP="DynamicHelper-$VERSION.zip"
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$CLEAN_APP" "$ARCHIVES/$ZIP"
PREFIX="https://github.com/JasonWu314159/DynamicHelper/releases/download/$VERSION/"
"$BIN/generate_appcast" --download-url-prefix "$PREFIX" "$ARCHIVES"
FEED="$ARCHIVES/appcast.xml"
[[ -s "$FEED" ]] || { echo "Sparkle did not generate appcast.xml." >&2; exit 1; }
/usr/bin/xmllint --noout "$FEED"
grep -q 'sparkle:edSignature' "$FEED" || { echo "Missing archive signature in appcast." >&2; exit 1; }
grep -Fq "$PREFIX$ZIP" "$FEED" || { echo "Incorrect asset URL in appcast." >&2; exit 1; }

mkdir -p "$(dirname "$OUT")"
mkdir "$OUT"
if ! cp "$ARCHIVES/$ZIP" "$FEED" "$OUT/" ||
   ! python3 "$VERSION_SYNC" write "$PROJECT" "$VERSION" "$BUILD"; then
    # Remove only this invocation's outputs so a failed sync can be retried.
    rm -f "$OUT/$ZIP" "$OUT/appcast.xml"
    rmdir "$OUT"
    echo "Release preparation failed; no new release assets were retained." >&2
    exit 1
fi
echo "Prepared release assets at:"
echo "$OUT/$ZIP"
echo "$OUT/appcast.xml"
echo "Create a PUBLIC, stable GitHub Release with tag $VERSION (not v$VERSION). Upload BOTH files without editing the signed appcast."
echo "Remember to commit the updated Xcode project version and verify the build is newer than any previously distributed release."
