#!/bin/bash
# Sourced by the release helpers. Use this project's resolved Sparkle, never
# tools from another application's DerivedData directory.
set -euo pipefail
find_sparkle_bin() {
    local root="$1" candidate
    if [[ -n "${SPARKLE_BIN_DIR:-}" ]]; then
        candidate="$SPARKLE_BIN_DIR"
        [[ -x "$candidate/generate_keys" && -x "$candidate/generate_appcast" ]] || {
            echo "SPARKLE_BIN_DIR must contain generate_keys and generate_appcast." >&2
            return 1
        }
        printf '%s\n' "$candidate"
        return
    fi
    shopt -s nullglob
    for candidate in "$root"/.build/release-packages/artifacts/sparkle/Sparkle/bin \
        "$HOME"/Library/Developer/Xcode/DerivedData/DynamicHelper-*/SourcePackages/artifacts/sparkle/Sparkle/bin; do
        if [[ -x "$candidate/generate_keys" && -x "$candidate/generate_appcast" ]]; then
            printf '%s\n' "$candidate"
            return
        fi
    done
    echo "Resolve Sparkle in DynamicHelper.xcodeproj using Xcode first, or set SPARKLE_BIN_DIR to the resolved Sparkle bin directory." >&2
    return 1
}

valid_public_key() {
    [[ "${1:-}" =~ ^[A-Za-z0-9+/]{43}=$ ]]
}
