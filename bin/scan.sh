#!/bin/bash
# Read-only health and disk report. Never deletes anything.
# Usage: scan.sh [health|disk|all]   (default: all)
source "$(dirname "$0")/lib.sh"
MODE="${1:-all}"
H="$HOME"

row() { printf '%-10s %-44s %s\n' "$(human "$2")" "$1" "$3"; }

health() {
  echo "## Salud"
  local total used free
  read -r total used free <<<"$(df -k /System/Volumes/Data | awk 'NR==2{print $2, $3, $4}')"
  echo "Disco:   $(human "$free") libres de $(human "$total") ($(( used * 100 / total ))% usado)"
  echo "RAM:     $(( $(sysctl -n hw.memsize) / 1073741824 )) GB, $(memory_pressure 2>/dev/null | awk -F': ' '/free percentage/{print $2}') libre"
  echo "Swap:    $(sysctl -n vm.swapusage | awk '{print $6 " de " $3}')"
  echo "Carga:   $(sysctl -n vm.loadavg | tr -d '{}' | xargs) ($(sysctl -n hw.ncpu) núcleos)  ·  encendido: $(uptime | sed -E 's/.*up ([^,]+(, [0-9]+:[0-9]+)?).*/\1/')"
  pmset -g batt 2>/dev/null | awk -F'\t' 'NR==2{print "Batería: " $2}'
  echo
  echo "Procesos que más CPU usan:"
  ps -Ao pcpu=,rss=,pid=,etime=,comm= -r | head -6 | awk '{c=$5; for(i=6;i<=NF;i++)c=c" "$i; n=split(c,a,"/"); printf "  %6.1f%%  %6.0f MB  pid %-6s %-12s %s\n",$1,$2/1024,$3,$4,a[n]}'
  echo
  echo "Arranque automático (LaunchAgents de usuario y brew services encendidos):"
  ls "$H/Library/LaunchAgents" 2>/dev/null | sed 's/^/  /'
  brew services list 2>/dev/null | awk '$2=="started"{print "  brew: " $1}'
  echo
}

disk() {
  echo "## Se puede limpiar sin perder datos  (clean.sh <categoría>)"
  local k
  k=0; for d in "$H"/Library/Caches/*; do b=$(basename "$d"); skip=0; for c in "${KEEP_CACHES[@]}"; do [ "$b" = "$c" ] && skip=1; done; [ $skip = 0 ] && k=$((k + $(size_kb "$d"))); done
  k=$((k + $(size_kb "$H/Library/Application Support/Claude/Cache") + $(size_kb "$H/Library/Application Support/Claude/Code Cache")))
  row "caches      cachés de apps y navegadores" "$k"
  k=$(( $(size_kb "$H/Library/Developer/Xcode/DerivedData") + $(size_kb "$H/Library/Developer/Xcode/iOS DeviceSupport") ))
  row "xcode       DerivedData + iOS DeviceSupport" "$k"
  k=$(( $(size_kb "$H/.npm/_cacache") + $(size_kb "$H/Library/Caches/Yarn") + $(size_kb "$H/.bun/install/cache") + $(size_kb "$H/.gradle/caches") + $(size_kb "$(brew --cache 2>/dev/null)") ))
  row "pkg         npm/yarn/bun/gradle/brew (+ pnpm prune)" "$k"
  k=0; while IFS= read -r d; do is_excluded "$d/" || k=$((k + $(size_kb "$d"))); done < <(find "${DEV_ROOTS[@]}" -maxdepth 5 -type d -name .turbo -prune 2>/dev/null; find "${DEV_ROOTS[@]}" -maxdepth 5 -type d \( -name .next -o -path '*/android/app/build' \) -prune -mtime +"$STALE_BUILD_DAYS" 2>/dev/null)
  row "builds      .turbo, .next y builds Android viejos" "$k"
  k=0; n=0; while IFS= read -r d; do is_excluded "$d/" || { k=$((k + $(size_kb "$d"))); n=$((n+1)); }; done < <(find "${DEV_ROOTS[@]}" -maxdepth 5 -type d \( -name node_modules -o -name Pods \) -prune -mtime +"$STALE_DEPS_DAYS" 2>/dev/null)
  row "deps        node_modules/Pods sin tocar ${STALE_DEPS_DAYS}d" "$k" "($n carpetas)"
  k=0; [ "$MC_FDA" = 1 ] && while IFS= read -r f; do k=$((k + $(size_kb "$f"))); done < <(find "$H/Downloads" -maxdepth 1 \( -name '*.dmg' -o -name '*.pkg' -o -name '*.crdownload' -o -name '*.download' \) 2>/dev/null)
  row "installers  .dmg/.pkg/descargas a medias en Downloads" "$k"
  echo
  echo "## Revisar con el usuario (son datos o cuesta recuperarlos)"
  row "Simuladores iOS (datos)" "$(size_kb "$H/Library/Developer/CoreSimulator/Devices")" "xcrun simctl erase all"
  row "Runtimes iOS del sistema" "$(size_kb /Library/Developer/CoreSimulator/Volumes)" "xcrun simctl runtime list"
  row "Emuladores Android (AVD)" "$(size_kb "$H/.android/avd")" "$(ls "$H/.android/avd" 2>/dev/null | grep -c '\.avd$') AVDs"
  row "Android SDK (system-images, ndk)" "$(size_kb "$H/Library/Android/sdk")" ""
  row "Postgres de Homebrew" "$(size_kb "$BREW_PREFIX"/var/postgresql@17)" "bases: psql -l"
  if [ "$MC_FDA" = 1 ]; then   # protected folders: only with Full Disk Access (no prompts)
    row "Docker.raw" "$(size_kb "$H/Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw")" "docker system df -v"
    row "Fototeca" "$(size_kb "$H/Pictures/Photos Library.photoslibrary")" "Optimizar almacenamiento en iCloud"
    row "Downloads (todo)" "$(size_kb "$H/Downloads")" ""
  else
    echo "  (Escritorio, Documentos, Descargas, Fotos y Docker sin medir: falta Acceso total al disco)"
  fi
  row "App Claude: vm_bundles" "$(size_kb "$H/Library/Application Support/Claude/vm_bundles")" "se re-descarga"
  echo
  echo "Mayores en ~/Library/Application Support:"
  du -sk "$H/Library/Application Support"/* 2>/dev/null | sort -rn | head -6 | while read -r s p; do row "  $(basename "$p")" "$s"; done
  echo
}

case "$MODE" in
  health) health;;
  disk) disk;;
  *) health; disk;;
esac
