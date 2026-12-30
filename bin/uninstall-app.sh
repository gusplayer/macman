#!/bin/bash
# Lists (default) or removes an app and every trace it leaves in the user Library.
# Usage: uninstall-app.sh "<App Name>" [--yes]
# Leftovers are matched by the app's exact bundle id (com.foo.App, com.foo.App.*, TEAMID.com.foo.App)
# and folders named exactly like the app — never by substring, so "Arc" can't take "Archive Utility".
# Root-owned leftovers (/Library/LaunchDaemons, PrivilegedHelperTools) are only printed,
# with the sudo command the user must run themselves.
source "$(dirname "$0")/lib.sh"
H="$HOME"
NAME="$1"; YES="$2"
[ -n "$NAME" ] || { echo "$(T "uso: uninstall-app.sh \"Nombre App\"" "usage: uninstall-app.sh \"App Name\"") [--yes]"; exit 1; }
case "$NAME" in *[/\*\?\[\]]*|.|..) echo "$(T "Nombre no válido" "Invalid name"): $NAME"; exit 1;; esac
APP=""
for d in /Applications "$H/Applications"; do [ -d "$d/$NAME.app" ] && { APP="$d/$NAME.app"; break; }; done
[ -n "$APP" ] || { T "No encuentro $NAME.app en /Applications ni en ~/Applications." "$NAME.app is not in /Applications or ~/Applications."; echo; exit 1; }
ID=$(defaults read "$APP/Contents/Info" CFBundleIdentifier 2>/dev/null)
case "$ID" in *.*) ;; *) T "No pude leer el identificador de $APP: no borro restos a ciegas." "Could not read the identifier of $APP: leftovers are never deleted blindly."; echo; exit 1;; esac

echo "App: $APP  ($ID)"
TARGETS=("$APP")
for base in "Application Support" Caches Preferences Containers "Group Containers" HTTPStorages WebKit \
            "Application Scripts" "Saved Application State" Logs LaunchAgents Cookies; do
  while IFS= read -r p; do TARGETS+=("$p"); done < <(
    find "$H/Library/$base" -mindepth 1 -maxdepth 1 \( -name "$ID" -o -name "$ID.*" -o -name "*.$ID" \
      -o -name "*.$ID.*" -o -name "$NAME" \) 2>/dev/null)
done

for p in "${TARGETS[@]}"; do echo "  $(human "$(size_kb "$p")")  $p"; done
ROOT=$(ls -d /Library/LaunchDaemons/"$ID"* /Library/LaunchAgents/"$ID"* /Library/PrivilegedHelperTools/"$ID"* 2>/dev/null | sort -u)
[ -n "$ROOT" ] && { T "Requiere sudo (el usuario lo corre con !):" "Needs sudo (the user runs it with !):"; echo; echo "$ROOT" | sed 's/^/  /'; }

[ "$YES" = "--yes" ] || { T "(solo listado; agrega --yes para borrar)" "(list only; add --yes to delete)"; echo; exit 0; }

osascript -e 'on run a' -e 'tell application id (item 1 of a) to quit' -e 'end run' "$ID" >/dev/null 2>&1
for plist in "$H"/Library/LaunchAgents/"$ID".plist "$H"/Library/LaunchAgents/"$ID".*.plist; do
  [ -f "$plist" ] && launchctl bootout "gui/$(id -u)" "$plist" 2>/dev/null
done
launchctl list | awk -v k="$ID" '$3==k || index($3, k ".")==1 {print $3}' | while read -r l; do launchctl remove "$l" 2>/dev/null; done
# processes running from inside the bundle (exact path prefix, not a regex)
ps -Ao pid=,comm= | while read -r pid path; do case "$path" in "$APP"/*) kill "$pid" 2>/dev/null;; esac; done
for p in "${TARGETS[@]}"; do
  case "$p" in /Applications/*.app|"$H"/Applications/*.app) rm -rf -- "$p" && log "rm $p";; *) safe_rm "$p";; esac
done
[ -n "$ROOT" ] && echo "! sudo rm -rf $(echo "$ROOT" | tr '\n' ' ')"
T "Listo." "Done."; echo
