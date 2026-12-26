#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"

if ! command -v x86_64-w64-mingw32-g++ >/dev/null 2>&1; then
  echo "x86_64-w64-mingw32-g++ not found."
  echo "Install on macOS via: brew install mingw-w64"
  exit 1
fi

mkdir -p build

x86_64-w64-mingw32-g++ -std=c++20 -O2 -s -Wall -Wextra \
  -ffunction-sections -fdata-sections -Wl,--gc-sections \
  -DUNICODE -D_UNICODE -DNOMINMAX -DWIN32_LEAN_AND_MEAN \
  -D_WIN32_WINNT=0x0A00 -DNTDDI_VERSION=0x0A000000 \
  -municode -static -static-libgcc -static-libstdc++ \
  -Isrc src/main.cpp \
  -o build/DynamicHelperRemote.exe \
  -liphlpapi -lws2_32 -ladvapi32 -luser32 -lgdi32 -lgdiplus -lshell32 -lole32 -luuid -lwtsapi32

echo "Built: $(pwd)/build/DynamicHelperRemote.exe"
