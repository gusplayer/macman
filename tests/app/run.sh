#!/bin/bash
# Compiles and runs the Swift tests. Optional argument: a folder for pictures of the island and of the main window.
set -e
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
OUT="$(mktemp -d)"
mkdir "$OUT/texts"
trap '/bin/rm -rf "$OUT"' EXIT
# the player's library and the real helper that Claude Code runs, while the tests compile
"$ROOT/app/Media/build.sh" "$OUT/libMacmanMedia.dylib" & media=$!
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos14.0" -O -wmo -o "$OUT/macman-answer" "$ROOT"/app/Shared/*.swift "$ROOT"/app/Answer/*.swift & answer=$!
xcrun swiftc -swift-version 5 -j "$(sysctl -n hw.ncpu)" -D TESTING -emit-localized-strings -emit-localized-strings-path "$OUT/texts" -target "$(uname -m)-apple-macos14.0" -F "$ROOT/vendor/sparkle" -framework Sparkle \
  -Xlinker -rpath -Xlinker "$ROOT/vendor/sparkle" -o "$OUT/tests" \
  "$ROOT"/app/Shared/*.swift "$ROOT"/app/Sources/*.swift "$ROOT"/app/Dictation/{Controller,Engine,KeyMonitor,TextInserter}.swift "$ROOT"/tests/app/{main,english,homescreen,panel,updates,talk,notice}.swift
wait $media; wait $answer
/usr/bin/python3 -I "$ROOT/tools/l10n.py" check "$OUT/texts"
# signed as this test's own: they check each other
codesign --force -s - --identifier tests "$OUT/tests" 2>/dev/null
codesign --force -s - --identifier tests.answer "$OUT/macman-answer" 2>/dev/null
# One at a time: these open real windows, and two runs on the same screen make each other fail
MACMAN_MEDIA="$OUT/libMacmanMedia.dylib" MACMAN_ANSWER="$OUT/macman-answer" MACMAN_ROOT="$ROOT" lockf -k -t 300 "${TMPDIR:-/tmp}/macman-screen.lock" "$OUT/tests" "$@"
if [ -d "${1:-}" ]; then lockf -k -t 300 "${TMPDIR:-/tmp}/macman-screen.lock" "$OUT/tests" --app "$1"; fi
