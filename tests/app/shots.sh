#!/bin/bash
# The pictures of the public README and the landing: the real island, in English, with made-up data. Nothing on screen.
#   tests/app/shots.sh [folder]        default: site/
set -e
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TO="${1:-$ROOT/site}"
OUT="$(mktemp -d)"; trap '/bin/rm -rf "$OUT"; defaults delete local.macman.shots >/dev/null 2>&1 || true' EXIT
B="$OUT/Shots.app/Contents"; mkdir -p "$B/MacOS" "$B/Resources"
cp -R "$ROOT/app/Resources/"*.lproj "$B/Resources/"
/usr/bin/python3 -I "$ROOT/tools/l10n.py" spanish > "$B/Resources/es.lproj/Localizable.strings"
printf '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>local.macman.shots</string><key>CFBundleExecutable</key><string>Shots</string><key>CFBundlePackageType</key><string>APPL</string><key>CFBundleDevelopmentRegion</key><string>en</string><key>CFBundleLocalizations</key><array><string>en</string><string>es</string></array></dict></plist>' > "$B/Info.plist"
xcrun swiftc -swift-version 5 -j "$(sysctl -n hw.ncpu)" -D TESTING -D SHOTS -target "$(uname -m)-apple-macos14.0" -F "$ROOT/vendor/sparkle" -framework Sparkle \
  -Xlinker -rpath -Xlinker "$ROOT/vendor/sparkle" -o "$B/MacOS/Shots" \
  "$ROOT"/app/Shared/*.swift "$ROOT"/app/Sources/*.swift "$ROOT"/app/Dictation/{Controller,Engine,KeyMonitor,TextInserter}.swift "$ROOT"/tests/app/{main,english,shots}.swift
codesign --force -s - "$OUT/Shots.app" 2>/dev/null
"$B/MacOS/Shots" --shots "$TO" -AppleLanguages "(en)" -AppleLocale en_US
