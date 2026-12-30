#!/bin/bash
# Read-only health and disk report. Never deletes anything.
# Usage: scan.sh [health|disk|all]   (default: all)
source "$(dirname "$0")/lib.sh"
MODE="${1:-all}"
H="$HOME"

row() { printf '%-10s %-44s %s\n' "$(human "$2")" "$1" "$3"; }

health() {
  T "## Salud" "## Health"; echo
  local total used free
  read -r total used free <<<"$(df -k /System/Volumes/Data | awk 'NR==2{print $2, $3, $4}')"
  T "Disco:   $(human "$free") libres de $(human "$total") ($(( used * 100 / total ))% usado)" "Disk:    $(human "$free") free of $(human "$total") ($(( used * 100 / total ))% used)"; echo
  echo "RAM:     $(( $(sysctl -n hw.memsize) / 1073741824 )) GB, $(memory_pressure 2>/dev/null | awk -F': ' '/free percentage/{print $2}') $(T libre free)"
  echo "Swap:    $(sysctl -n vm.swapusage | awk -v of="$(T de of)" '{print $6 " " of " " $3}')"
  echo "$(T "Carga: " "Load:  ")  $(sysctl -n vm.loadavg | tr -d '{}' | xargs) ($(sysctl -n hw.ncpu) $(T núcleos cores))  ·  $(T encendido up): $(uptime | sed -E 's/.*up ([^,]+(, [0-9]+:[0-9]+)?).*/\1/')"
  pmset -g batt 2>/dev/null | awk -F'\t' -v b="$(T Batería Battery)" 'NR==2{print b ": " $2}'
  echo
  T "Procesos que más CPU usan:" "Processes using the most CPU:"; echo
  ps -Ao pcpu=,rss=,pid=,etime=,comm= -r | head -6 | awk '{c=$5; for(i=6;i<=NF;i++)c=c" "$i; n=split(c,a,"/"); printf "  %6.1f%%  %6.0f MB  pid %-6s %-12s %s\n",$1,$2/1024,$3,$4,a[n]}'
  echo
  T "Arranque automático (LaunchAgents de usuario y brew services encendidos):" "Starts by itself (user LaunchAgents and brew services that are on):"; echo
  ls "$H/Library/LaunchAgents" 2>/dev/null | sed 's/^/  /'
  brew services list 2>/dev/null | awk '$2=="started"{print "  brew: " $1}'
  echo
}

disk() {
  T "## Se puede limpiar sin perder datos  (clean.sh <categoría>)" "## Can be cleaned without losing data  (clean.sh <category>)"; echo
  local k
  k=0; for d in "$H"/Library/Caches/*; do b=$(basename "$d"); skip=0; for c in "${KEEP_CACHES[@]}"; do [ "$b" = "$c" ] && skip=1; done; [ $skip = 0 ] && k=$((k + $(size_kb "$d"))); done
  k=$((k + $(size_kb "$H/Library/Application Support/Claude/Cache") + $(size_kb "$H/Library/Application Support/Claude/Code Cache")))
  row "caches      $(T "cachés de apps y navegadores" "app and browser caches")" "$k"
  k=$(( $(size_kb "$H/Library/Developer/Xcode/DerivedData") + $(size_kb "$H/Library/Developer/Xcode/iOS DeviceSupport") ))
  row "xcode       DerivedData + iOS DeviceSupport" "$k"
  k=$(( $(size_kb "$H/.npm/_cacache") + $(size_kb "$H/Library/Caches/Yarn") + $(size_kb "$H/.bun/install/cache") + $(size_kb "$H/.gradle/caches") + $(size_kb "$(brew --cache 2>/dev/null)") ))
  row "pkg         npm/yarn/bun/gradle/brew (+ pnpm prune)" "$k"
  k=0; while IFS= read -r d; do is_excluded "$d/" || k=$((k + $(size_kb "$d"))); done < <(find "${DEV_ROOTS[@]}" -maxdepth 5 -type d -name .turbo -prune 2>/dev/null; find "${DEV_ROOTS[@]}" -maxdepth 5 -type d \( -name .next -o -path '*/android/app/build' \) -prune -mtime +"$STALE_BUILD_DAYS" 2>/dev/null)
  row "builds      $(T ".turbo, .next y builds Android viejos" ".turbo, .next and old Android builds")" "$k"
  k=0; n=0; while IFS= read -r d; do is_excluded "$d/" || { k=$((k + $(size_kb "$d"))); n=$((n+1)); }; done < <(find "${DEV_ROOTS[@]}" -maxdepth 5 -type d \( -name node_modules -o -name Pods \) -prune -mtime +"$STALE_DEPS_DAYS" 2>/dev/null)
  row "deps        $(T "node_modules/Pods sin tocar ${STALE_DEPS_DAYS}d" "node_modules/Pods untouched for ${STALE_DEPS_DAYS}d")" "$k" "($n $(T carpetas folders))"
  k=0; [ "$MC_FDA" = 1 ] && while IFS= read -r f; do k=$((k + $(size_kb "$f"))); done < <(find "$H/Downloads" -maxdepth 1 \( -name '*.dmg' -o -name '*.pkg' -o -name '*.crdownload' -o -name '*.download' \) 2>/dev/null)
  row "installers  $(T ".dmg/.pkg/descargas a medias en Downloads" ".dmg/.pkg/unfinished downloads in Downloads")" "$k"
  echo
  T "## Revisar con el usuario (son datos o cuesta recuperarlos)" "## Ask the user first (it is data, or hard to get back)"; echo
  row "$(T "Simuladores iOS (datos)" "iOS simulators (data)")" "$(size_kb "$H/Library/Developer/CoreSimulator/Devices")" "xcrun simctl erase all"
  row "$(T "Runtimes iOS del sistema" "System iOS runtimes")" "$(size_kb /Library/Developer/CoreSimulator/Volumes)" "xcrun simctl runtime list"
  row "$(T "Emuladores Android (AVD)" "Android emulators (AVD)")" "$(size_kb "$H/.android/avd")" "$(ls "$H/.android/avd" 2>/dev/null | grep -c '\.avd$') AVDs"
  row "Android SDK (system-images, ndk)" "$(size_kb "$H/Library/Android/sdk")" ""
  row "$(T "Postgres de Homebrew" "Homebrew Postgres")" "$(size_kb "$BREW_PREFIX"/var/postgresql@17)" "$(T bases databases): psql -l"
  if [ "$MC_FDA" = 1 ]; then   # protected folders: only with Full Disk Access (no prompts)
    row "Docker.raw" "$(size_kb "$H/Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw")" "docker system df -v"
    row "$(T Fototeca "Photo library")" "$(size_kb "$H/Pictures/Photos Library.photoslibrary")" "$(T "Optimizar almacenamiento en iCloud" "Optimize Mac Storage in iCloud")"
    row "Downloads ($(T todo all))" "$(size_kb "$H/Downloads")" ""
  else
    T "  (Escritorio, Documentos, Descargas, Fotos y Docker sin medir: falta Acceso total al disco)" "  (Desktop, Documents, Downloads, Photos and Docker not measured: Full Disk Access is missing)"; echo
  fi
  row "$(T "App Claude" "Claude app"): vm_bundles" "$(size_kb "$H/Library/Application Support/Claude/vm_bundles")" "$(T "se re-descarga" "downloads again")"
  echo
  T "Mayores en ~/Library/Application Support:" "Largest in ~/Library/Application Support:"; echo
  du -sk "$H/Library/Application Support"/* 2>/dev/null | sort -rn | head -6 | while read -r s p; do row "  $(basename "$p")" "$s"; done
  echo
}

case "$MODE" in
  health) health;;
  disk) disk;;
  *) health; disk;;
esac
