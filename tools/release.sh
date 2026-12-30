#!/bin/bash
# Builds a distributable DMG.
#
#   SIGN_ID="Developer ID Application: Nombre (TEAMID)" NOTARY_PROFILE=perfil tools/release.sh
#   tools/release.sh --test        DMG de prueba (firma local, sin dominio): no publicar
#   tools/release.sh --unsigned    DMG sin notarizar para una "pre-release" de GitHub: macOS la bloquea hasta
#                                  «Abrir igualmente» y no se actualiza sola. Sin appcast ni landing
#
# Without SIGN_ID it makes an ad-hoc signed DMG for testing: macOS will warn on first open
# (right click → Open). With SIGN_ID + NOTARY_PROFILE it signs with the hardened runtime,
# notarizes with Apple and staples the ticket, so it opens with no warnings on any Mac.
# One-time setup of the profile:  xcrun notarytool store-credentials perfil --apple-id … --team-id …
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION=$(grep -oE 'VERSION = "[^"]+"' "$ROOT/bin/mcp_server.py" | cut -d'"' -f2)
source "$ROOT/release.conf"
WEB="$ROOT/dist/web"                       # upload this folder as-is next to the landing page
APP="$ROOT/app/build/Macman.app"
DMG="$ROOT/dist/MacCare-$VERSION.dmg"

UNSIGNED=0
if [ "$1" = "--unsigned" ]; then
  # always ad-hoc: a development certificate would publish its owner's name inside the app
  UNSIGNED=1; SIGN_ID=""; NOTARY_PROFILE=""; export MC_LOCAL_SIGN=-
  DMG="$ROOT/dist/Macman-$VERSION.dmg"
fi

# a public release must be signed by a Developer ID, notarized, and point at a real feed
if [ "$1" != "--test" ] && [ $UNSIGNED = 0 ]; then
  case "$FEED_URL" in *REPLACE-WITH-DOMAIN*) echo "✗ release.conf no tiene dominio (usa --test para un DMG de prueba)"; exit 1;; esac
  { [ -n "$SIGN_ID" ] && [ -n "$NOTARY_PROFILE" ]; } || { echo "✗ falta SIGN_ID y NOTARY_PROFILE (usa --test para un DMG de prueba)"; exit 1; }
fi
"$ROOT/tests/run.sh" >/dev/null && echo "✓ tests"
SIGN_ID="$SIGN_ID" "$ROOT/app/build.sh" --no-install
codesign --verify --deep --strict "$APP" && echo "✓ firma de la app"
# nothing inside may say who built it (compiled files like to keep the folder they came from)
if LC_ALL=C grep -rqaF "$HOME" "$APP"; then echo "✗ la app lleva dentro la ruta $HOME:"; LC_ALL=C grep -rlaF "$HOME" "$APP" | head; exit 1; fi

STAGE="$(mktemp -d)"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
mkdir -p "$ROOT/dist"
rm -f "$DMG"
hdiutil create -volname "Macman $VERSION" -srcfolder "$STAGE" -ov -format ULMO "$DMG" >/dev/null   # lzma: ~25% smaller than UDZO
rm -rf "$STAGE"
[ -n "$SIGN_ID" ] && codesign --force --timestamp -s "$SIGN_ID" "$DMG"

if [ -n "$SIGN_ID" ] && [ -n "$NOTARY_PROFILE" ]; then
  xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$DMG"
  spctl -a -t open --context context:primary-signature -v "$DMG" && echo "✓ notarizado"
else
  echo "⚠ sin Developer ID / notarización: DMG solo para pruebas (macOS avisará al abrir)"
fi
if [ $UNSIGNED = 1 ]; then
  codesign -dv "$APP" 2>&1 | grep -q '^Signature=adhoc' || { echo "✗ la firma no es ad-hoc: no lo publiques"; exit 1; }
  (cd "$ROOT/dist" && shasum -a 256 "$(basename "$DMG")" | tee "$(basename "$DMG").sha256")
  du -h "$DMG"
  exit 0
fi

# Static update feed: Sparkle's generate_appcast signs each DMG with the EdDSA key from the
# Keychain and writes appcast.xml. Release notes come from the top section of CHANGELOG.md.
mkdir -p "$WEB/download"
cp "$DMG" "$WEB/download/"

NOTES="$WEB/download/MacCare-$VERSION.html"
python3 - "$ROOT/CHANGELOG.md" "$NOTES" <<'PY'
import html, re, sys
text = open(sys.argv[1]).read()
first = re.split(r"\n## ", text.split("\n## ", 1)[1])[0]
title, _, body = first.partition("\n")
items = [html.escape(l[2:].strip()) for l in body.splitlines() if l.startswith("- ")]
open(sys.argv[2], "w").write("<h2>%s</h2><ul>%s</ul>" % (html.escape(title), "".join("<li>%s</li>" % i for i in items)))
PY
# private key: the backup file if present (works without a Keychain prompt), else the Keychain
KEYARGS=(--account "$SPARKLE_ACCOUNT")
[ -f "${ED_KEY_FILE:=$HOME/.mac-care-release/sparkle-private-key.txt}" ] && KEYARGS=(--ed-key-file "$ED_KEY_FILE")
"$ROOT/vendor/sparkle/bin/generate_appcast" "${KEYARGS[@]}" \
  --download-url-prefix "$DOWNLOAD_BASE/" -o "$WEB/appcast.xml" "$WEB/download"
cp "$DMG" "$WEB/MacCare-latest.dmg"   # the landing's Download button (outside the feed folder)
sed "s/__VERSION__/$VERSION/g" "$ROOT/site/index.html" > "$WEB/index.html"   # the landing itself
grep -q "sparkle:edSignature" "$WEB/appcast.xml" && echo "✓ appcast.xml firmado ($WEB)"
case "$FEED_URL" in *REPLACE-WITH-DOMAIN*) echo "⚠ release.conf aún no tiene el dominio: las apps no buscarán actualizaciones hasta que lo tenga";; esac
shasum -a 256 "$DMG" | tee "$DMG.sha256"
du -h "$DMG"
