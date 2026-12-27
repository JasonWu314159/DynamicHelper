#!/bin/bash
# One-time publisher setup. Sparkle stores the private signing key in macOS
# Keychain; only the public 32-byte Ed25519 key is written to the project.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/scripts/sparkle-tools.sh"
BIN="$(find_sparkle_bin "$ROOT")"
PLIST="$ROOT/DynamicHelper/Info.plist"
PB=/usr/libexec/PlistBuddy

existing="$("$PB" -c 'Print :SUPublicEDKey' "$PLIST" 2>/dev/null || true)"
if [[ -n "$existing" ]]; then
    valid_public_key "$existing" || { echo "Invalid configured public key; stop rather than rotate it." >&2; exit 1; }
    key="$("$BIN/generate_keys" -p)"
    [[ "$key" == "$existing" ]] || {
        echo "Keychain public key differs from the existing publisher key. Restore the original key; do not rotate automatically." >&2
        exit 1
    }
    echo "Update signing is already configured and matches your Keychain."
    exit 0
fi

echo "Sparkle may ask to access/generate its signing key in your login Keychain."
echo "If your Keychain already has a Sparkle publisher key, its public key will be reused."
"$BIN/generate_keys"
key="$("$BIN/generate_keys" -p)"
valid_public_key "$key" || { echo "Sparkle did not return a valid public key." >&2; exit 1; }
"$PB" -c "Set :SUPublicEDKey $key" "$PLIST"
/usr/bin/plutil -lint "$PLIST"
echo "Configured DynamicHelper's update public key. You may commit Info.plist."
echo "Never export or commit the private signing key. Keep a secure backup."
