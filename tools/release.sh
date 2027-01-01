#!/bin/bash
# Builds a version to publish: the DMG and, in dist/web/, the landing and the signed update feed.
#
#   SIGN_ID="Developer ID Application: Nombre (TEAMID)" NOTARY_PROFILE=perfil tools/release.sh
#   tools/release.sh --unsigned    sin Developer ID, para una "pre-release" de GitHub: macOS la bloquea la primera vez
#                                  hasta «Abrir igualmente»; desde entonces se actualiza sola
#   tools/release.sh --test        DMG de prueba con la firma de este Mac: no publicar
#
# Run it in the clone of the public repo, from the commit that will be published (its identifier and its number of
# commits go inside). Nothing leaves this Mac: tools/publish.sh does that.
# With SIGN_ID + NOTARY_PROFILE it signs with the hardened runtime, notarizes with Apple and staples the ticket, so it
# opens with no warnings on any Mac. One-time setup:  xcrun notarytool store-credentials perfil --apple-id … --team-id …
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION=$(grep -oE 'VERSION = "[^"]+"' "$ROOT/bin/mcp_server.py" | cut -d'"' -f2)
source "$ROOT/release.conf"
DIST="$ROOT/dist"
WEB="$DIST/web"
APP="$ROOT/app/build/Macman.app"
DMG="$DIST/Macman-$VERSION.dmg"

MODE=signed
case "$1" in --unsigned) MODE=unsigned;; --test) MODE=test; DMG="$DIST/Macman-$VERSION-test.dmg";; "") ;; *) echo "?? $1"; exit 1;; esac
export MC_RELEASE=1
case $MODE in
  signed) { [ -n "$SIGN_ID" ] && [ -n "$NOTARY_PROFILE" ]; } || { echo "✗ falta SIGN_ID y NOTARY_PROFILE (o usa --unsigned, o --test)"; exit 1; };;
  # always ad-hoc: a development certificate would publish its owner's name inside the app
  unsigned) SIGN_ID=""; NOTARY_PROFILE=""; export MC_LOCAL_SIGN=-;;
  test) SIGN_ID=""; NOTARY_PROFILE=""; MC_RELEASE=0;;
esac

# the notes of this version: its section of the changelog
notes() {
  /usr/bin/python3 -I - "$ROOT/CHANGELOG.md" "$VERSION" <<'PY'
import re, sys
text, version = open(sys.argv[1], encoding="utf-8").read(), sys.argv[2]
found = re.search(r"^## %s\b[^\n]*\n(.*?)(?=^## |\Z)" % re.escape(version), text, re.S | re.M)
if not found:
    sys.exit("✗ CHANGELOG.md has no section «## %s»" % version)
if re.search(r"\]\((?!https?://)", found.group(1)):
    sys.exit("✗ the notes of %s have a link that only works inside the repo" % version)
print(found.group(1).strip())
PY
}
[ $MODE = test ] || { [ -z "$(git -C "$ROOT" status --porcelain)" ] || { echo "✗ hay cambios sin commit: la versión sale de un commit"; exit 1; }; notes >/dev/null; }

"$ROOT/tests/run.sh" >/dev/null || { echo "✗ las pruebas del motor fallan: tests/run.sh"; exit 1; }
echo "✓ tests"
SIGN_ID="$SIGN_ID" "$ROOT/app/build.sh" --no-install
codesign --verify --deep --strict "$APP" && echo "✓ firma de la app"
# nothing inside may say who built it (compiled files like to keep the folder they came from)
if LC_ALL=C grep -rqaF "$HOME" "$APP"; then echo "✗ la app lleva dentro la ruta $HOME:"; LC_ALL=C grep -rlaF "$HOME" "$APP" | head; exit 1; fi
if [ $MODE = unsigned ]; then codesign -dv "$APP" 2>&1 | grep -q '^Signature=adhoc' || { echo "✗ la firma no es ad-hoc: no lo publiques"; exit 1; }; fi

STAGE="$(mktemp -d)"
trap '/bin/rm -rf "$STAGE"' EXIT
mkdir "$STAGE/dmg" "$STAGE/feed"
cp -R "$APP" "$STAGE/dmg/"
ln -s /Applications "$STAGE/dmg/Applications"
mkdir -p "$DIST"
rm -f "$DMG"
hdiutil create -volname "Macman $VERSION" -srcfolder "$STAGE/dmg" -ov -format ULMO "$DMG" >/dev/null   # lzma: ~25% smaller than UDZO

if [ $MODE = signed ]; then
  codesign --force --timestamp -s "$SIGN_ID" "$DMG"
  xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$DMG"
  spctl -a -t open --context context:primary-signature -v "$DMG" && echo "✓ notarizado"
else
  echo "⚠ sin Developer ID: macOS avisará al abrirla la primera vez"
fi
(cd "$DIST" && shasum -a 256 "$(basename "$DMG")" | tee "$(basename "$DMG").sha256")
du -h "$DMG"
[ $MODE = test ] && exit 0

# The feed, with only this version: Sparkle's generate_appcast signs the DMG, its notes and the feed itself.
# Private key: the backup file if present (works without a Keychain prompt), else the Keychain.
cp "$DMG" "$STAGE/feed/"
notes > "$STAGE/feed/Macman-$VERSION.md"
KEYARGS=(--account "$SPARKLE_ACCOUNT")
[ -f "${ED_KEY_FILE:=$HOME/.mac-care-release/sparkle-private-key.txt}" ] && KEYARGS=(--ed-key-file "$ED_KEY_FILE")
rm -rf "$WEB"; mkdir -p "$WEB"
"$ROOT/vendor/sparkle/bin/generate_appcast" "${KEYARGS[@]}" --embed-release-notes --maximum-deltas 0 \
  --download-url-prefix "$DOWNLOAD_BASE/v$VERSION/" --link "${FEED_URL%/*}/" -o "$WEB/appcast.xml" "$STAGE/feed"
cp -R "$ROOT/site/" "$WEB/"
sed -i '' -e "s/__VERSION__/$VERSION/g" -e "s#__DOWNLOAD__#$DOWNLOAD_BASE/v$VERSION/Macman-$VERSION.dmg#g" \
  -e "s/__SHA256__/$(cut -d' ' -f1 "$DMG.sha256")/g" "$WEB/index.html" "$WEB/install.sh"
if grep -qE '__[A-Z0-9]+__' "$WEB/index.html" "$WEB/install.sh"; then echo "✗ la web quedó con valores sin rellenar"; exit 1; fi
bash -n "$WEB/install.sh"
# the installer only accepts the app with this identifier: another one would refuse every download
grep -qxF "ID=\"$(plutil -extract CFBundleIdentifier raw "$APP/Contents/Info.plist")\"" "$WEB/install.sh" || { echo "✗ el instalador espera otro identificador"; exit 1; }
if [ $MODE = signed ]; then sed -i '' '/<!-- unsigned -->/,/<!-- \/unsigned -->/d' "$WEB/index.html"; fi
touch "$WEB/.nojekyll"
echo $MODE > "$DIST/mode"
grep -q "sparkle:edSignature" "$WEB/appcast.xml" && grep -q "sparkle-signatures" "$WEB/appcast.xml" || { echo "✗ el appcast no quedó firmado"; exit 1; }
echo "✓ lista: $DMG y $WEB. Para publicarla: tools/publish.sh"
