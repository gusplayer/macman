#!/bin/bash
# Publishes what tools/release.sh built. Without --yes it only checks and says what it would do.
#
#   tools/publish.sh          checks
#   tools/publish.sh --yes    pushes main, makes the GitHub release, and then the landing and the update feed
#
# In that order: the feed is what installed apps read, so it goes last, once its download is really there.
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; cd "$ROOT"
source release.conf
VERSION=$(grep -oE 'VERSION = "[^"]+"' bin/mcp_server.py | cut -d'"' -f2)
TAG="v$VERSION"; DMG="dist/Macman-$VERSION.dmg"; WEB="dist/web"
SLUG=$(git remote get-url origin | sed -E 's#^(git@github.com:|https://github.com/)##; s#\.git$##')
URL="$DOWNLOAD_BASE/$TAG/Macman-$VERSION.dmg"
MODE=$(cat dist/mode 2>/dev/null || true)
no() { echo "✗ $1"; exit 1; }

[ -f "$DMG" ] && [ -f "$WEB/appcast.xml" ] || no "falta la versión $VERSION: tools/release.sh"
[ -z "$(git status --porcelain)" ] || no "hay cambios sin commit"
[ "$DOWNLOAD_BASE" = "https://github.com/$SLUG/releases/download" ] || no "release.conf no apunta a $SLUG"
(cd dist && shasum -a 256 -c "Macman-$VERSION.dmg.sha256" >/dev/null) || no "el DMG cambió después de construirse"
grep -qF "url=\"$URL\"" "$WEB/appcast.xml" || no "el appcast no apunta a $URL"
grep -qF "URL=\"$URL\"; SHA=\"$(cut -d' ' -f1 "$DMG.sha256")\"" "$WEB/install.sh" || no "el instalador no apunta a este DMG"
grep -q "<sparkle:version>$(git rev-list --count HEAD)</sparkle:version>" "$WEB/appcast.xml" || no "la versión no salió de este commit: repite tools/release.sh"
git fetch -q origin
git merge-base --is-ancestor origin/main HEAD || no "origin/main tiene algo que aquí falta"
gh release view "$TAG" -R "$SLUG" >/dev/null 2>&1 && no "$TAG ya existe: sube VERSION"
echo "✓ $SLUG $TAG ($MODE), $(git rev-list --count origin/main..HEAD) commits nuevos, $(du -h "$DMG" | cut -f1 | tr -d ' ')"
[ "$1" = "--yes" ] || { echo "Todo en orden. Para publicarla: tools/publish.sh --yes"; exit 0; }

TMP="$(mktemp -d)"; trap '/bin/rm -rf "$TMP"' EXIT
git push -q origin HEAD:main && echo "✓ código"

{ awk -v v="$VERSION" '/^## /{on=($2==v); next} on' CHANGELOG.md
  echo; echo "## Install"; echo
  echo "In Terminal: \`curl -fsSL ${FEED_URL%/*}/install.sh | bash\`. It checks the download, puts Macman in Applications and opens it."
  echo; echo "Or by hand:"; echo
  echo "1. Download \`Macman-$VERSION.dmg\`, open it and drag **Macman** to Applications. If you have an older version, quit it first and replace it."
  if [ "$MODE" = unsigned ]; then
    echo "2. Open Macman. **macOS will block it**, because this version is not signed with an Apple Developer ID or notarized. Close the warning."
    echo "3. Go to **System Settings → Privacy & Security**, scroll down and click **Open Anyway**."
    echo; echo "Only do this for a copy downloaded from this page. You can check it with \`shasum -a 256 Macman-$VERSION.dmg\` against the \`.sha256\` file, or [build it yourself](https://github.com/$SLUG#install)."
  else echo "2. Open Macman."; fi
  echo; echo "From this version on it updates itself: it looks once a day and checks the signature before installing. Older versions do not, so install this one by hand."
} > "$TMP/notes.md"
KIND=(); [ "$MODE" = unsigned ] && KIND=(--prerelease)
gh release create "$TAG" "$DMG" "$DMG.sha256" -R "$SLUG" --target "$(git rev-parse HEAD)" --title "Macman $VERSION" --notes-file "$TMP/notes.md" "${KIND[@]}"
curl -sfL --retry 5 --retry-all-errors -o "$TMP/check.dmg" "$URL" && cmp -s "$TMP/check.dmg" "$DMG" || no "la descarga publicada no es la que se construyó: el appcast NO se ha subido"
echo "✓ descarga"

# the landing and the feed, in their own branch: one commit per version
git clone -q --branch gh-pages --single-branch "$(git remote get-url origin)" "$TMP/pages" 2>/dev/null || { git init -q -b gh-pages "$TMP/pages"; git -C "$TMP/pages" remote add origin "$(git remote get-url origin)"; }
find "$TMP/pages" -mindepth 1 -maxdepth 1 ! -name .git -exec /bin/rm -rf {} +
cp -R "$WEB/" "$TMP/pages/"
( cd "$TMP/pages"
  git config user.name "$(git -C "$ROOT" config user.name)"; git config user.email "$(git -C "$ROOT" config user.email)"
  find . -path ./.git -prune -o -type f -print0 | xargs -0 git add -f --
  git commit -qm "Macman $VERSION" && git push -q origin gh-pages )
gh api "repos/$SLUG/pages" >/dev/null 2>&1 || gh api -X POST "repos/$SLUG/pages" -f "source[branch]=gh-pages" -f "source[path]=/" >/dev/null
echo "  esperando a GitHub Pages…"
for _ in $(seq 1 60); do
  curl -sf "$FEED_URL?$RANDOM" -o "$TMP/feed.xml" && cmp -s "$TMP/feed.xml" "$WEB/appcast.xml" && { echo "✓ publicada: ${FEED_URL%/*}/"; exit 0; }
  sleep 5
done
no "GitHub Pages aún no sirve la versión nueva: revisa https://github.com/$SLUG/actions"
