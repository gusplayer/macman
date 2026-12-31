#!/bin/bash
# Builds "Macman.app" (SwiftUI, no Xcode project needed) and installs it in ~/Applications.
# Usage: app/build.sh [--dev] [--no-install]
#   default: self-contained app — the engine (bin/, config, pricing) and a bundled Python go inside,
#            so it runs on any Mac without the repo or Apple's command line tools
#   --dev:   the app runs the engine straight from this repository (edits apply on reopen)
set -e
APP_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$APP_DIR/.." && pwd)"
BUILD="$APP_DIR/build"
BUNDLE="$BUILD/Macman.app"
VERSION=$(grep -oE 'VERSION = "[^"]+"' "$ROOT/bin/mcp_server.py" | cut -d'"' -f2)
BUILD_NUMBER=$(git -C "$ROOT" rev-list --count HEAD 2>/dev/null || echo 1)   # Sparkle compares this
source "$ROOT/release.conf"
# only a published build updates itself: one made here would be replaced by another signature, and lose its permissions
[ "$MC_RELEASE" = 1 ] || FEED_URL=""
[ -d "$ROOT/vendor/sparkle/Sparkle.framework" ] || "$ROOT/tools/fetch-sparkle.sh" >/dev/null

DEV=0; INSTALL=1
for a in "$@"; do case "$a" in --dev) DEV=1;; --no-install) INSTALL=0;; esac; done

rm -rf "$BUNDLE"
mkdir -p "$BUNDLE/Contents/MacOS" "$BUNDLE/Contents/Resources"

# Spanish and English, in both apps. The Spanish table repeats each key: without it, macOS would look
# for a missing text in the development region, English.
languages() { # a bundle's Resources
  cp -R "$APP_DIR/Resources/"*.lproj "$1/"
  /usr/bin/python3 -I "$ROOT/tools/l10n.py" spanish > "$1/es.lproj/Localizable.strings"
  plutil -lint -s "$1"/*.lproj/*.strings
}
languages "$BUNDLE/Contents/Resources"

if [ $DEV = 0 ]; then
  echo "→ motor y Python dentro de la app"
  [ -x "$ROOT/vendor/python/bin/python3" ] && [ -x "$ROOT/vendor/python-x86_64/bin/python3" ] || "$ROOT/tools/fetch-python.sh"
  CORE="$BUNDLE/Contents/Resources/core"
  mkdir -p "$CORE"
  rsync -a --exclude '__pycache__' "$ROOT/bin" "$ROOT/launchd" "$ROOT/extension" "$CORE/"
  cp "$ROOT/config.sh" "$ROOT/pricing.json" "$CORE/"
  rsync -a --exclude __pycache__ "$ROOT/vendor/python" "$ROOT/vendor/python-x86_64" "$BUNDLE/Contents/Resources/"
  # what the engine never imports (checked with -X importtime on every command); ~3 MB per tree
  for py in python python-x86_64; do
    L="$BUNDLE/Contents/Resources/$py/lib/python3.12"
    rm -rf "$L"/{asyncio,email,http,unittest,sqlite3,xmlrpc,wsgiref,curses,dbm,tomllib,venv,zoneinfo,turtle.py,_pydecimal.py,pydoc.py}
    rm -f "$L"/lib-dynload/{_crypt,_dbm,_gdbm,_curses,_curses_panel,_sqlite3}*.so
    strip -x "$BUNDLE/Contents/Resources/$py/bin/python3.12"   # symbols only: ~2 MB each
  done
  # The stdlib goes in as bytecode only, zipped (lib/python312.zip is on Python's default path):
  # 7 MB of sources → 3 MB, faster imports, and nothing for Python to write into the signed bundle.
  # Hashes are never re-checked at run time. Bytecode is the same on both architectures.
  L="$BUNDLE/Contents/Resources/python/lib/python3.12"
  (cd "$L" && "$ROOT/vendor/python/bin/python3" -I -m compileall -b -f -q -j 0 --invalidation-mode unchecked-hash \
      -x 'site-packages|lib-dynload' . >/dev/null
   rm -f ../python312.zip && zip -qr -9 ../python312.zip . -i '*.pyc' -x 'lib-dynload/*' -x 'site-packages/*')
  for py in python python-x86_64; do
    L="$BUNDLE/Contents/Resources/$py/lib/python3.12"
    [ "$py" = python ] || cp "$BUNDLE/Contents/Resources/python/lib/python312.zip" "$L/../"
    # keep os.py: it is how Python finds its home
    find "$L" -path "$L/lib-dynload" -prune -o -path "$L/site-packages" -prune -o \( -name '*.py' -o -name '*.pyc' \) -type f \
      ! -path "$L/os.py" -print0 | xargs -0 rm -f
    find "$L" -type d -empty -delete
  done
  # -s: without it each file carries the full path of this folder, with the user's name in it
  "$ROOT/vendor/python/bin/python3" -I -m compileall -f -q -s "$CORE" --invalidation-mode unchecked-hash "$CORE/bin" >/dev/null
fi

echo "→ compilando (Apple Silicon + Intel)"
mkdir -p "$BUNDLE/Contents/Frameworks"
rsync -a "$ROOT/vendor/sparkle/Sparkle.framework" "$BUNDLE/Contents/Frameworks/"
# the six compilations are independent: at the same time, each with its own exit status
compile_app() {
  xcrun swiftc -swift-version 5 -parse-as-library -target $1-apple-macos14.0 -Osize -wmo -Xlinker -dead_strip \
    -F "$ROOT/vendor/sparkle" -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
    -o "$BUILD/MacCare-$1" "$APP_DIR"/Shared/*.swift "$APP_DIR"/Sources/*.swift
}
compile_helper() {
  xcrun swiftc -swift-version 5 -target $1-apple-macos14.0 -Osize -wmo -Xlinker -dead_strip \
    -o "$BUILD/MacCareDictation-$1" "$APP_DIR"/Shared/*.swift "$APP_DIR"/Dictation/*.swift
}
compile_answer() {
  xcrun swiftc -swift-version 5 -target $1-apple-macos14.0 -Osize -wmo -Xlinker -dead_strip \
    -o "$BUILD/macman-answer-$1" "$APP_DIR"/Shared/*.swift "$APP_DIR"/Answer/*.swift
}
rm -f "$BUILD"/MacCare-{arm64,x86_64} "$BUILD"/MacCareDictation-{arm64,x86_64} "$BUILD"/macman-answer-{arm64,x86_64}
PIDS=""
for arch in arm64 x86_64; do
  compile_app $arch & PIDS="$PIDS $!"
  compile_helper $arch & PIDS="$PIDS $!"
  compile_answer $arch & PIDS="$PIDS $!"
done
for p in $PIDS; do wait $p; done   # set -e: any failure stops the build
lipo -create -output "$BUNDLE/Contents/MacOS/MacCare" "$BUILD/MacCare-arm64" "$BUILD/MacCare-x86_64"
strip -x "$BUNDLE/Contents/MacOS/MacCare"   # 8.8 → ~3 MB

# Reads what is playing for the island; loaded by the system's perl, never by the app
"$APP_DIR/Media/build.sh" "$BUNDLE/Contents/Frameworks/libMacmanMedia.dylib"

# Dictation helper: its own app, the only one that gets the Microphone and Accessibility permissions
# Macman runs a copy of it from its state folder, never from here (see HelperInstall.swift)
HELPER="$BUNDLE/Contents/Helpers/Macman Dictado.app"
mkdir -p "$HELPER/Contents/MacOS" "$HELPER/Contents/Resources"
languages "$HELPER/Contents/Resources"
lipo -create -output "$HELPER/Contents/MacOS/MacCareDictation" "$BUILD/MacCareDictation-arm64" "$BUILD/MacCareDictation-x86_64"
strip -x "$HELPER/Contents/MacOS/MacCareDictation"
cat > "$HELPER/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key><string>en</string>
	<key>CFBundleLocalizations</key><array><string>en</string><string>es</string></array>
	<key>CFBundleName</key><string>Macman Dictado</string>
	<key>CFBundleDisplayName</key><string>Macman Dictado</string>
	<key>CFBundleIdentifier</key><string>io.github.gusplayer.mac-care.dictation</string>
	<key>CFBundleExecutable</key><string>MacCareDictation</string>
	<key>CFBundleIconFile</key><string>AppIcon</string>
	<key>CFBundlePackageType</key><string>APPL</string>
	<key>CFBundleShortVersionString</key><string>${VERSION}</string>
	<key>CFBundleVersion</key><string>${BUILD_NUMBER}</string>
	<key>LSMinimumSystemVersion</key><string>14.0</string>
	<key>LSUIElement</key><true/>
	<key>NSMicrophoneUsageDescription</key><string>Para escribir lo que dictas mientras mantienes pulsada la tecla. El audio se transcribe en tu Mac y no se guarda.</string>
	<key>NSSpeechRecognitionUsageDescription</key><string>Para convertir en texto lo que dictas, sin enviarlo a internet.</string>
</dict>
</plist>
PLIST

# What Claude Code runs to ask through the island (app/Answer). Also used from a copy in the state folder
ANSWER="$BUNDLE/Contents/Helpers/macman-answer"
lipo -create -output "$ANSWER" "$BUILD/macman-answer-arm64" "$BUILD/macman-answer-x86_64"
strip -x "$ANSWER"

echo "→ ícono"
ICONSET="$BUILD/AppIcon.iconset"
rm -rf "$ICONSET"; mkdir -p "$ICONSET"
xcrun swift "$APP_DIR/make-icon.swift" "$BUILD/icon-1024.png"
for s in 16 32 128 256 512; do
  sips -z $s $s "$BUILD/icon-1024.png" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) "$BUILD/icon-1024.png" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$BUNDLE/Contents/Resources/AppIcon.icns"
cp "$BUNDLE/Contents/Resources/AppIcon.icns" "$HELPER/Contents/Resources/"

DEV_ROOT_KEY=""
[ $DEV = 1 ] && DEV_ROOT_KEY="	<key>MacCareRoot</key><string>${ROOT}</string>"
cat > "$BUNDLE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key><string>en</string>
	<key>CFBundleLocalizations</key><array><string>en</string><string>es</string></array>
	<key>CFBundleName</key><string>Macman</string>
	<key>CFBundleDisplayName</key><string>Macman</string>
	<key>CFBundleIdentifier</key><string>io.github.gusplayer.mac-care</string>
	<key>CFBundleExecutable</key><string>MacCare</string>
	<key>CFBundleIconFile</key><string>AppIcon</string>
	<key>CFBundlePackageType</key><string>APPL</string>
	<key>CFBundleShortVersionString</key><string>${VERSION}</string>
	<key>CFBundleVersion</key><string>${BUILD_NUMBER}</string>
	<key>SUFeedURL</key><string>${FEED_URL}</string>
	<key>SUPublicEDKey</key><string>${SPARKLE_PUBLIC_KEY}</string>
	<key>SUEnableAutomaticChecks</key><true/>
	<key>SUScheduledCheckInterval</key><integer>86400</integer>
	<key>SUAllowsAutomaticUpdates</key><true/>
	<key>SURequireSignedFeed</key><true/>
	<key>SUVerifyUpdateBeforeExtraction</key><true/>
	<key>LSMinimumSystemVersion</key><string>14.0</string>
	<key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
	<key>NSHighResolutionCapable</key><true/>
	<key>NSAppleEventsUsageDescription</key><string>Para ver en la isla el video de YouTube que tienes abierto en el navegador, para llevarte a la pestaña de tu sesión en la terminal, y para apagar o reiniciar el Mac cuando lo pides.</string>
${DEV_ROOT_KEY}
</dict>
</plist>
PLIST

# Local builds: sign with the developer's own "Apple Development" certificate when there is one. An
# ad-hoc signature changes with every build, and macOS then treats the app as new and asks for every
# permission (folders, notifications…) again; a certificate keeps its identity across builds.
# MC_LOCAL_SIGN=- forces ad-hoc; MC_LOCAL_SIGN=<sha1> picks another identity.
LOCAL_ID="${MC_LOCAL_SIGN:-$(security find-identity -v -p codesigning 2>/dev/null | awk '/"Apple Development/{print $2}' | sort | head -1)}"
[ "$LOCAL_ID" = "-" ] && LOCAL_ID=""
if [ -n "$SIGN_ID" ]; then echo "→ firma ($SIGN_ID)"; elif [ -n "$LOCAL_ID" ]; then echo "→ firma (local, certificado de desarrollo ${LOCAL_ID:0:8}…)"; else echo "→ firma (local ad-hoc)"; fi
# a real Developer ID signature needs a secure timestamp (notarization requires it)
# The hardened runtime (required for notarization) only lets the app load libraries signed by the
# same team, so it is used only with a real Developer ID; a local ad-hoc build goes without it.
TS="--timestamp=none"; RT=""
[ -n "$SIGN_ID" ] && { TS="--timestamp"; RT="--options runtime"; }
sign() { codesign --force $RT $TS -s "${SIGN_ID:-${LOCAL_ID:--}}" "$@" 2>&1 | grep -v ': replacing existing signature$' >&2 || true; }
# nested executables first (the bundled Python and its extension modules), then the app
# Sparkle's own helpers (Autoupdate, Updater.app, XPC services) are signed by --deep below
if [ -d "$BUNDLE/Contents/Resources/python" ]; then
  find "$BUNDLE/Contents/Resources/python" "$BUNDLE/Contents/Resources/python-x86_64" -type f \( -name '*.so' -o -name '*.dylib' -o -perm -u+x \) -print0 |
    while IFS= read -r -d '' f; do
      if file "$f" | grep -q Mach-O; then
        ent=""; case "$f" in */bin/python3*) ent="--entitlements $APP_DIR/python.entitlements";; esac
        sign $ent "$f"
      fi
    done
fi
# Sparkle ships signed by its own team: re-sign its pieces, inside-out, as its docs describe
SP="$BUNDLE/Contents/Frameworks/Sparkle.framework/Versions/B"
sign "$SP/XPCServices/Installer.xpc"
sign --preserve-metadata=entitlements "$SP/XPCServices/Downloader.xpc"
sign "$SP/Autoupdate"
sign "$SP/Updater.app"
sign "$BUNDLE/Contents/Frameworks/Sparkle.framework"
sign "$BUNDLE/Contents/Frameworks/libMacmanMedia.dylib"
sign --entitlements "$APP_DIR/dictation.entitlements" "$HELPER"
sign --identifier io.github.gusplayer.mac-care.answer "$ANSWER"      # each end checks the other by its identifier
sign --entitlements "$APP_DIR/app.entitlements" "$BUNDLE"

if [ $INSTALL = 1 ]; then
  mkdir -p "$HOME/Applications"
  pkill -x MacCare 2>/dev/null || true
  pkill -x MacCareDictation 2>/dev/null || true
  # the copy from before the rename has the same bundle id: two of them confuse macOS
  rm -rf "$HOME/Applications/Macman.app" "$HOME/Applications/Mac Care.app" "$BUILD/Mac Care.app"
  cp -R "$BUNDLE" "$HOME/Applications/"
  echo "instalada: ~/Applications/Macman.app"
fi
