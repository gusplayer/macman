#!/bin/bash
# Compiles and runs the Swift tests. Optional argument: a folder for pictures of the island.
set -e
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
OUT="$(mktemp -d)"
trap '/bin/rm -rf "$OUT"' EXIT
xcrun swiftc -swift-version 5 -D TESTING -target "$(uname -m)-apple-macos14.0" -F "$ROOT/vendor/sparkle" -framework Sparkle \
  -Xlinker -rpath -Xlinker "$ROOT/vendor/sparkle" -o "$OUT/tests" \
  "$ROOT"/app/Shared/*.swift "$ROOT"/app/Sources/*.swift "$ROOT"/app/Dictation/{Controller,Engine,KeyMonitor,TextInserter}.swift "$ROOT/tests/app/main.swift"
"$OUT/tests" "$@"
