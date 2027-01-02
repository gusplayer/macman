#!/bin/bash
# Installs Macman, or replaces an older copy:   curl -fsSL https://gusplayer.github.io/macman/install.sh | bash
# No sudo. It downloads the release from GitHub, checks it against the SHA-256 written here when the version was
# built, copies the app to Applications and opens it. tools/release.sh fills in the three values.
# MACMAN_DIR=<folder>: install there.   MACMAN_OPEN=0: do not open it.
set -euo pipefail
VERSION="1.3.1"; URL="https://github.com/gusplayer/macman/releases/download/v1.3.1/Macman-1.3.1.dmg"; SHA="345988be3d27310f6b4376716188e8742ef84504e5a44792e61add5a462385fe"
ID="io.github.gusplayer.mac-care"

case "$(defaults read -g AppleLanguages 2>/dev/null | sed -n 2p)" in *es*) ES=1;; *) ES=0;; esac
say() { if [ $ES = 1 ]; then echo "$1"; else echo "$2"; fi; }
no() { echo "✗ $(say "$1" "$2")" >&2; exit 1; }
id_of() { /usr/bin/plutil -extract CFBundleIdentifier raw "$1/Contents/Info.plist" 2>/dev/null || true; }

TMP=""; MOUNTED=0; NEW=""
finish() {
  if [ $MOUNTED = 1 ]; then hdiutil detach -quiet "$TMP/dmg" || hdiutil detach -quiet -force "$TMP/dmg" || true; fi
  if [ -n "$NEW" ]; then /bin/rm -rf "$NEW"; fi
  if [ -n "$TMP" ]; then /bin/rm -rf "$TMP"; fi
}

# all of it inside a function: a download cut in half runs nothing
main() {
  [ "$(uname)" = Darwin ] || no "Macman es solo para Mac" "Macman is only for the Mac"
  [ "$(sw_vers -productVersion | cut -d. -f1)" -ge 14 ] || no "Macman necesita macOS 14 o posterior" "Macman needs macOS 14 or later"

  local dir="${MACMAN_DIR:-}" app old
  if [ -z "$dir" ]; then
    dir=/Applications
    if [ ! -w "$dir" ] || { [ -d "$HOME/Applications/Macman.app" ] && [ ! -d "$dir/Macman.app" ]; }; then dir="$HOME/Applications"; fi
  fi
  mkdir -p "$dir"
  app="$dir/Macman.app"
  if [ -e "$app" ] && [ "$(id_of "$app")" != "$ID" ]; then
    no "$app es otra copia, compilada a mano: quítala antes" "$app is another copy, built by hand: remove it first"
  fi

  trap finish EXIT
  TMP="$(mktemp -d)"
  say "Descargando Macman ${VERSION}…" "Downloading Macman ${VERSION}…"
  curl -fL --proto '=https' --proto-redir '=https' --retry 3 --progress-bar -o "$TMP/Macman.dmg" "$URL" || no "no se pudo descargar" "the download failed"
  [ "$(shasum -a 256 "$TMP/Macman.dmg" | cut -d' ' -f1)" = "$SHA" ] || no "la descarga no es la publicada: no se instala nada" "the download is not the published one: nothing was installed"

  mkdir "$TMP/dmg"
  hdiutil attach -quiet -nobrowse -readonly -mountpoint "$TMP/dmg" "$TMP/Macman.dmg" || no "no se pudo abrir la descarga" "the download could not be opened"
  MOUNTED=1
  codesign --verify --deep --strict "$TMP/dmg/Macman.app" && [ "$(id_of "$TMP/dmg/Macman.app")" = "$ID" ] || no "la app está dañada" "the app is damaged"

  # next to its place first: the old copy stays until the new one is complete
  NEW="$dir/.Macman-$$.app"
  ditto "$TMP/dmg/Macman.app" "$NEW" || no "no se pudo copiar a $dir" "it could not be copied to $dir"
  if [ -d "$app" ]; then
    pkill -f "^$app/Contents/MacOS/MacCare" || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -f "^$app/Contents/MacOS/MacCare" >/dev/null || break; sleep 0.3; done
    old="$TMP/old.app"
    mv "$app" "$old" || no "macOS no dejó reemplazar la copia anterior: muévela a la Papelera y repite" "macOS did not allow replacing the old copy: move it to the Trash and try again"
    mv "$NEW" "$app" || { mv "$old" "$app"; no "no se pudo reemplazar: queda la copia anterior" "it could not be replaced: the old copy stays"; }
  else
    mv "$NEW" "$app"
  fi
  NEW=""
  say "✓ Macman $VERSION instalada en $dir" "✓ Macman $VERSION installed in $dir"
  if [ "${MACMAN_OPEN:-1}" = 1 ]; then open "$app"; fi
}
main
