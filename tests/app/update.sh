#!/bin/bash
# An update from end to end, with the real app and nothing published: an old copy looks at a feed on this Mac,
# downloads the new version, checks it and replaces itself when it quits. And it must refuse a feed signed with
# another key, one that is not signed, and a download that was changed.
#   tests/app/update.sh [Macman.app]      (app/build.sh --no-install first). Its window is on screen for a while.
set -e
[ -n "$MACMAN_SCREEN" ] || MACMAN_SCREEN=1 exec lockf -k -t 300 "${TMPDIR:-/tmp}/macman-screen.lock" "$0" "$@"
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
APP="${1:-$ROOT/app/build/Macman.app}"; TOOLS="$ROOT/vendor/sparkle/bin"
[ -d "$APP" ] || { echo "no app at $APP: run app/build.sh --no-install"; exit 1; }
TMP="$(mktemp -d)"; TMP="$(cd "$TMP" && pwd -P)"
KINDS="good otherkey unsigned changed"
finish() {
  local code=$?; set +e
  exec 2>/dev/null
  [ -n "$WEBPID" ] && kill "$WEBPID"
  for k in $KINDS; do
    id="local.macman.update.$k"
    pkill -f "$TMP/$k/" ; defaults delete "$id" >/dev/null 2>&1
    /bin/rm -rf "$HOME/Library/Caches/$id" "$HOME/Library/Preferences/$id.plist" "$HOME/Library/HTTPStorages/$id"
  done
  sleep 0.5; /bin/rm -rf "$TMP"
  exit $code
}
trap finish EXIT
cat > "$TMP/key.swift" <<'S'
import CryptoKit
import Foundation
let k = Curve25519.Signing.PrivateKey()          // made for this test and gone with it
try! k.rawRepresentation.base64EncodedString().write(toFile: CommandLine.arguments[1], atomically: true, encoding: .utf8)
print(k.publicKey.rawRepresentation.base64EncodedString())
S
swiftc -o "$TMP/key" "$TMP/key.swift"
PUB=$("$TMP/key" "$TMP/key.txt"); "$TMP/key" "$TMP/other.txt" >/dev/null
PORT=$(/usr/bin/python3 -I -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
mkdir "$TMP/www"
/usr/bin/python3 -I -m http.server "$PORT" --bind 127.0.0.1 --directory "$TMP/www" > "$TMP/www.log" 2>&1 & WEBPID=$!

set_up() { # a kind of update: its two versions, and its feed
  local k=$1 id="local.macman.update.$1" plist sp p key="$TMP/key.txt"
  mkdir -p "$TMP/$k/new" "$TMP/$k/home/Library/Preferences" "$TMP/$k/home/Library/Application Support" "$TMP/www/$k"
  for v in 1 2; do
    local to="$TMP/$k/Macman.app"; [ $v = 2 ] && to="$TMP/$k/new/Macman.app"
    cp -Rc "$APP" "$to"; plist="$to/Contents/Info.plist"
    plutil -replace CFBundleIdentifier -string "$id" "$plist"
    plutil -replace CFBundleVersion -string $v "$plist"; plutil -replace CFBundleShortVersionString -string 0.0.$v "$plist"
    plutil -replace SUFeedURL -string "http://127.0.0.1:$PORT/$k/appcast.xml" "$plist"; plutil -replace SUPublicEDKey -string "$PUB" "$plist"
    plutil -replace NSAppTransportSecurity -json '{"NSAllowsLocalNetworking":true}' "$plist"
    # all with one signature, as in a release: Sparkle's pieces only talk to an app signed like them
    sp="$to/Contents/Frameworks/Sparkle.framework"
    for p in "$sp/Versions/B/XPCServices/Installer.xpc" "$sp/Versions/B/XPCServices/Downloader.xpc" "$sp/Versions/B/Autoupdate" "$sp/Versions/B/Updater.app" "$sp" "$to"; do
      codesign -f -s "${UPDATE_SIGN:--}" --preserve-metadata=entitlements,flags "$p" 2>/dev/null
    done
  done
  hdiutil create -volname "Macman $k" -srcfolder "$TMP/$k/new" -ov -format UDZO "$TMP/www/$k/Macman.dmg" >/dev/null 2>&1
  echo "- **New** in this version" > "$TMP/www/$k/Macman.md"
  [ $k = otherkey ] && key="$TMP/other.txt"
  "$TOOLS/generate_appcast" --ed-key-file "$key" --embed-release-notes --maximum-deltas 0 --download-url-prefix "http://127.0.0.1:$PORT/$k/" "$TMP/www/$k" > "$TMP/$k/appcast.log" 2>&1
  if [ $k = unsigned ]; then sed -i '' '/sparkle-signatures/,$d' "$TMP/www/$k/appcast.xml"; fi
  if [ $k = changed ]; then printf 'x' | dd of="$TMP/www/$k/Macman.dmg" bs=1 seek=4096 conv=notrunc 2>/dev/null; fi
}
pids=""; for k in $KINDS; do set_up $k & pids="$pids $!"; done; for p in $pids; do wait $p; done
grep -q "sparkle-signatures" "$TMP/www/good/appcast.xml" || { echo "the feed is not signed"; cat "$TMP/good/appcast.log"; exit 1; }

version() { plutil -extract CFBundleVersion raw "$TMP/$1/Macman.app/Contents/Info.plist" 2>/dev/null || true; }
run() { # opens the old version and leaves its pid
  local k=$1
  env -i HOME="$TMP/$k/home" CFFIXED_USER_HOME="$TMP/$k/home" PATH=/usr/bin:/bin:/usr/sbin:/sbin TMPDIR="${TMPDIR:-/tmp}" USER="$USER" MAC_CARE_CHILD=1 \
    "$TMP/$k/Macman.app/Contents/MacOS/MacCare" -islandEnabled NO -dictationEnabled NO -aiMode off \
    -SUHasLaunchedBefore YES -SUEnableAutomaticChecks YES -SUAutomaticallyUpdate YES > "$TMP/$k/out" 2>&1 &
  echo $! > "$TMP/$k/pid"
}
for k in $KINDS; do run $k; done
asked() { grep -c "GET /$1/$2" "$TMP/www.log" || true; }
bad=0
for _ in $(seq 1 60); do sleep 0.5; [ "$(asked good Macman.dmg)" -gt 0 ] && [ "$(asked otherkey appcast)" -gt 0 ] && [ "$(asked unsigned appcast)" -gt 0 ] && [ "$(asked changed Macman.dmg)" -gt 0 ] && break; done
sleep 8          # it checks what it downloaded and gets it ready
# not by asking: the welcome is open (without it done, no watchman is installed), and a sheet keeps an app from quitting
for k in $KINDS; do { kill "$(cat "$TMP/$k/pid")"; wait "$(cat "$TMP/$k/pid")"; } 2>/dev/null || true; done
for _ in $(seq 1 60); do sleep 0.5; [ "$(version good)" = 2 ] && break; done
sleep 3
say() { if [ "$1" = "$2" ]; then echo "✓ $3"; else echo "✗ $3 (version $1)"; bad=1; fi; }
say "$(version good)" 2 "a good update is installed when the app quits"
codesign --verify --deep --strict "$TMP/good/Macman.app" && echo "✓ and its signature is whole" || bad=1
say "$(version otherkey)" 1 "signed with another key: refused"
say "$(version unsigned)" 1 "a feed without signature: refused"
say "$(version changed)" 1 "a download that was changed: refused"
[ $bad = 0 ] || { [ -n "$KEEP_LOG" ] && log show --last 2m --style compact --predicate 'process == "MacCare" OR process == "Autoupdate" OR process == "Installer" OR process == "Downloader"' > "$KEEP_LOG" 2>/dev/null; tail -5 "$TMP/www.log"; tail -15 "$TMP/good/out"; }
[ $bad = 0 ] && echo "update: OK"
exit $bad
