#!/bin/bash
# Compiles and runs the Swift tests. Optional argument: a folder for pictures of the island.
set -e
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
OUT="$(mktemp -d)"
mkdir "$OUT/texts"
trap '/bin/rm -rf "$OUT"' EXIT
xcrun swiftc -swift-version 5 -j "$(sysctl -n hw.ncpu)" -D TESTING -emit-localized-strings -emit-localized-strings-path "$OUT/texts" -target "$(uname -m)-apple-macos14.0" -F "$ROOT/vendor/sparkle" -framework Sparkle \
  -Xlinker -rpath -Xlinker "$ROOT/vendor/sparkle" -o "$OUT/tests" \
  "$ROOT"/app/Shared/*.swift "$ROOT"/app/Sources/*.swift "$ROOT"/app/Dictation/{Controller,Engine,KeyMonitor,TextInserter}.swift "$ROOT"/tests/app/{main,english}.swift
/usr/bin/python3 -I "$ROOT/tools/l10n.py" check "$OUT/texts"
"$ROOT/app/Media/build.sh" "$OUT/libMacmanMedia.dylib"
# One at a time: these open real windows, and two runs on the same screen make each other fail
MACMAN_MEDIA="$OUT/libMacmanMedia.dylib" lockf -k -t 300 "${TMPDIR:-/tmp}/macman-screen.lock" "$OUT/tests" "$@"
