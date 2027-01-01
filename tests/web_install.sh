#!/bin/bash
# site/install.sh with a small app and a false `curl`: it installs, replaces, and refuses what it must. No network.
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap '/bin/rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/src/Macman.app/Contents/MacOS" "$T/apps"
fail() { echo "FALLO: $1"; cat "$T/out"; exit 1; }
plist() { printf '<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>%s</string><key>CFBundleExecutable</key><string>MacCare</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>' "$1"; }
plist io.github.gusplayer.mac-care > "$T/src/Macman.app/Contents/Info.plist"
cp /usr/bin/true "$T/src/Macman.app/Contents/MacOS/MacCare"
codesign --force --deep -s - "$T/src/Macman.app" 2>/dev/null
hdiutil create -quiet -volname MacmanTest -srcfolder "$T/src" -format UDZO "$T/good.dmg"
# curl … -o <file> <url>: copies the DMG
printf '#!/bin/bash\nwhile [ "$1" != -o ]; do shift; done\ncp "$FAKE" "$2"\n' > "$T/bin/curl"; chmod +x "$T/bin/curl"
sed -e 's/__VERSION__/9.9/' -e 's#__DOWNLOAD__#https://example.invalid/x.dmg#' -e "s/__SHA256__/$(shasum -a 256 "$T/good.dmg" | cut -d' ' -f1)/" "$ROOT/site/install.sh" > "$T/install.sh"
run() { PATH="$T/bin:$PATH" FAKE="$1" TMPDIR="$T" MACMAN_DIR="$T/apps" MACMAN_OPEN=0 bash < "${2:-$T/install.sh}" > "$T/out" 2>&1; }
clean() { [ -z "$(find "$T/apps" -name '.Macman-*')" ] && ! mount | grep -q "$T" || fail "$1 dejó restos"; }

run "$T/good.dmg" || fail "instalar"
codesign --verify "$T/apps/Macman.app" || fail "la app instalada no es la misma"; clean "instalar"
touch "$T/apps/Macman.app/old"
run "$T/good.dmg" || fail "reemplazar"
[ ! -e "$T/apps/Macman.app/old" ] || fail "no reemplazó la copia anterior"; clean "reemplazar"
touch "$T/apps/Macman.app/old"; { cat "$T/good.dmg"; echo x; } > "$T/bad.dmg"
run "$T/bad.dmg" && fail "aceptó una descarga cambiada"
[ -e "$T/apps/Macman.app/old" ] || fail "tocó la copia anterior"; clean "una descarga cambiada"
head -n $(($(wc -l < "$T/install.sh") - 1)) "$T/install.sh" > "$T/cut.sh"
run "$T/good.dmg" "$T/cut.sh" || true
[ -e "$T/apps/Macman.app/old" ] || fail "un script cortado hizo algo"
plist com.other.app > "$T/apps/Macman.app/Contents/Info.plist"
run "$T/good.dmg" && fail "reemplazó la copia de otro"
[ -e "$T/apps/Macman.app/old" ] || fail "tocó la copia de otro"; clean "la copia de otro"
echo "instalador: OK"
