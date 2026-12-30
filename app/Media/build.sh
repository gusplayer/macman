#!/bin/bash
# Compiles the library that reads what is playing. Usage: app/Media/build.sh <output.dylib>
# arm64e: the system's perl is, and an older macOS may refuse to load plain arm64 into it.
set -e
xcrun clang -fobjc-arc -Os -Wall -dynamiclib -fvisibility=hidden -mmacosx-version-min=14.0 -arch arm64 -arch arm64e -arch x86_64 \
  -framework Foundation -framework ImageIO -framework CoreGraphics -install_name "@rpath/$(basename "$1")" \
  -o "$1" "$(cd "$(dirname "$0")" && pwd)/MediaBridge.m"
