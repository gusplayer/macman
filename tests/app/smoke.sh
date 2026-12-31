#!/bin/bash
# Opens the built app for real (app/build.sh --no-install first) and checks that its window and the island
# appear, that the engine answers and that nothing crashes: what the other tests cannot see.
# It is a copy with another identifier, an empty home and no onboarding done, so it installs no
# watchman and touches no real data. Its windows are on screen for a few seconds.
# SMOKE_SIGN=<identity>: the one the app was built with, to try it under the hardened runtime that Apple asks for.
set -e
# One at a time, and never with tests/app/run.sh: both use the screen
[ -n "$MACMAN_SCREEN" ] || MACMAN_SCREEN=1 exec lockf -k -t 300 "${TMPDIR:-/tmp}/macman-screen.lock" "$0" "$@"
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
APP="${1:-$ROOT/app/build/Macman.app}"
[ -d "$APP" ] || { echo "no app at $APP: run app/build.sh --no-install"; exit 1; }
TMP="$(mktemp -d)"
PID=""
finish() {
  local code=$?
  set +e
  if [ -n "$PID" ]; then { pkill -P "$PID"; kill "$PID"; wait "$PID"; } 2>/dev/null; fi
  /bin/rm -rf "$TMP"
  defaults delete "$ID" >/dev/null 2>&1
  /bin/rm -f "$HOME/Library/Preferences/$ID.plist"      # macOS keeps it here whatever the home
  exit $code
}
ID="local.macman.smoke"
trap finish EXIT
mkdir -p "$TMP/home/Library/Preferences" "$TMP/home/Library/Application Support"
cp -R "$APP" "$TMP/Smoke.app"
plutil -replace CFBundleIdentifier -string "$ID" "$TMP/Smoke.app/Contents/Info.plist"
codesign -f -s "${SMOKE_SIGN:--}" --preserve-metadata=entitlements,flags "$TMP/Smoke.app" 2>/dev/null
cat > "$TMP/windows.swift" <<'S'
import CoreGraphics
let pid = Int(CommandLine.arguments[1])!
func windows(_ o: CGWindowListOption) -> [[String: Any]] { CGWindowListCopyWindowInfo([o], kCGNullWindowID) as? [[String: Any]] ?? [] }
func isMain(_ w: [String: Any]) -> Bool {
    w[kCGWindowOwnerPID as String] as? Int == pid && w[kCGWindowLayer as String] as? Int == 0 && (w[kCGWindowBounds as String] as? [String: Double])?["Width"] ?? 0 >= 800
        && (w[kCGWindowBounds as String] as? [String: Double])?["Height"] ?? 0 >= 400
}
let list = windows(.optionOnScreenOnly)
// Over an app in full screen the island shows, but the main window opens in the desktop behind: it is there and
// not on screen. The layer of the Dock tells: it is on every desktop but those.
if !list.contains(where: isMain), !list.contains(where: { $0[kCGWindowOwnerName as String] as? String == "Dock" && $0[kCGWindowLayer as String] as? Int == 20 }), windows(.optionAll).contains(where: isMain) {
    print("main"); fputs("an app is in full screen, or the Mac is locked: the main window opened behind\n", stderr)
}
for w in list where w[kCGWindowOwnerPID as String] as? Int == pid {
    let b = w[kCGWindowBounds as String] as? [String: Double] ?? [:]
    let width = b["Width"] ?? 0, layer = w[kCGWindowLayer as String] as? Int ?? 0
    if isMain(w) { print("main") }
    if layer > 25 && width >= 150 && (b["Y"] ?? 99) < 1 { print("island") }
}
S
swiftc -o "$TMP/windows" "$TMP/windows.swift"
env -i HOME="$TMP/home" CFFIXED_USER_HOME="$TMP/home" PATH=/usr/bin:/bin:/usr/sbin:/sbin TMPDIR="$TMP" USER="$USER" MAC_CARE_CHILD=1 \
  "$TMP/Smoke.app/Contents/MacOS/MacCare" -islandEnabled YES -islandAlways YES -dictationEnabled NO -aiMode off > "$TMP/out" 2>&1 &
PID=$!
seen=""
for _ in $(seq 1 40); do
  sleep 0.5
  kill -0 "$PID" 2>/dev/null || { echo "the app closed by itself:"; tail -20 "$TMP/out"; PID=""; exit 1; }
  seen="$("$TMP/windows" "$PID" 2>"$TMP/where" | sort -u | tr '\n' ' ')"
  engine=no; pgrep -P "$PID" -f 'snapshot.py serve' >/dev/null && engine=yes
  [ "$seen" = "island main " ] && [ $engine = yes ] && break
done
sleep 3        # and it stays alive
kill -0 "$PID" 2>/dev/null || { echo "the app closed by itself:"; tail -20 "$TMP/out"; PID=""; exit 1; }
[ -e "$TMP/home/Library/LaunchAgents" ] && { echo "it installed a watchman without asking"; exit 1; }
[ "$seen" = "island main " ] && [ "$engine" = yes ] && { cat "$TMP/where"; echo "real app: OK"; exit 0; }
echo "windows: ${seen:-none} · engine: $engine"; tail -20 "$TMP/out"; exit 1
