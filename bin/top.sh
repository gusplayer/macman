#!/bin/bash
# Live terminal dashboard: memory pressure, swap, compressor, disk, CPU, and usage grouped by app.
# Usage: top.sh [seconds between refreshes, default 2]   (Ctrl-C to exit)
source "$(dirname "$0")/lib.sh"
EVERY="${1:-2}"
case "$EVERY" in ""|*[!0-9]*|0) T "uso: mac-care top [segundos]" "usage: mac-care top [seconds]"; echo; exit 2;; esac
RAM_MB=$(( $(sysctl -n hw.memsize) / 1048576 ))
NCPU=$(sysctl -n hw.ncpu)

bar() { # value max width
  awk -v v="$1" -v m="$2" -v w="${3:-30}" 'BEGIN{ n=int(v*w/(m>0?m:1)); if(n>w)n=w; s=""; for(i=0;i<w;i++) s=s (i<n?"█":"░"); print s }'
}
color() { # level 0 ok, 1 warn, 2 bad
  case "$1" in 0) printf '\033[32m';; 1) printf '\033[33m';; *) printf '\033[31m';; esac
}

AGENTS_TXT=""
frame=0
# compact agents table from agents.py (cached transcripts; refreshed every 5 frames)
agents_block() {
  "$MC_PYTHON" -I "$MC_DIR/bin/agents.py" live --json 2>/dev/null | "$MC_PYTHON" -I -c '
import json, sys
sys.path.insert(0, sys.argv[1])
from i18n import T
from agents import status_text
d = json.load(sys.stdin)
ss = d["sessions"]
mem = sum(s["mem_mb"] + s["children_mem_mb"] for s in ss)
idle = [s for s in ss if s["status"].startswith("inactiva")]
print(T("\033[1mAgentes de IA\033[0m  %d sesiones · %.1f GB con lo que lanzaron · %d inactivas · 5 h: $%.2f") % (
    len(ss), mem / 1024, len(idle), d["claude"]["5h"]["usd"]))
for s in ss[:6]:
    c = "\033[32m" if s["status"] == "trabajando" else ("\033[33m" if s["status"].startswith("inactiva") else "")
    print("  %-8.8s %-26.26s %s%-15.15s\033[0m %8s %7s" % (s["account"], s["project"], c, status_text(s["status"]),
          "%.1f GB" % ((s["mem_mb"] + s["children_mem_mb"]) / 1024), "$%.2f" % s["usd"]))
if d["orphans"]:
    print(T("  \033[33m%d procesos de sesiones cerradas siguen corriendo (%.1f GB)\033[0m") % (
        sum(len(o["pids"]) for o in d["orphans"]), sum(o["mem_mb"] for o in d["orphans"]) / 1024))
' "$MC_DIR/bin"
}

trap 'tput cnorm; echo; exit 0' INT TERM
tput civis
while true; do
  [ $(( frame % 5 )) -eq 0 ] && AGENTS_TXT=$(agents_block)
  frame=$(( frame + 1 ))
  level=$(mem_pressure_level); avail=$(mem_available_pct)
  read -r sw_used sw_total < <(swap_mb)
  read -r used_mb comp < <("$MC_PYTHON" -I "$MC_DIR/bin/sysinfo.py")
  disk=$(free_gb); load=$(load1)
  groups=$(app_groups)
  claude=$(ps -Ao comm= | grep -cx claude)

  case "$level" in 1) pl=0; pt="normal";; 2) pl=1; pt=$(T ADVERTENCIA WARNING);; *) pl=2; pt=$(T CRÍTICA CRITICAL);; esac
  [ "$avail" -le "$MEM_AVAIL_CRIT_PCT" ] && pl=2
  sl=0; [ "$sw_used" -gt $(( RAM_MB / 2 )) ] && sl=1   # against the RAM: macOS grows the total as needed
  dl=0; [ "$disk" -lt "$DISK_SWAP_MIN_GB" ] && dl=1; [ "$disk" -lt "$DISK_CRIT_GB" ] && dl=2
  ll=0; awk -v l="$load" -v n="$NCPU" 'BEGIN{exit !(l>n)}' && ll=1

  out=$(
    printf "$(T '\033[1mMacman · en vivo\033[0m   %s   (cada %ss, Ctrl-C para salir)' '\033[1mMacman · live\033[0m   %s   (every %ss, Ctrl-C to quit)')\n\n" "$(date '+%H:%M:%S')" "$EVERY"
    printf "%-12s %s%s\033[0m  %s  %s $(T de of) %s MB $(T 'en uso' 'in use')\n" "$(T Memoria Memory)" "$(color $pl)" "$(bar "$used_mb" "$RAM_MB")" "$pt" "$used_mb" "$RAM_MB"
    printf '%-12s %s%s\033[0m  %s / %s MB\n' "Swap" "$(color $sl)" "$(bar "$sw_used" "${sw_total:-1}")" "$sw_used" "$sw_total"
    printf "%-12s %s%s\033[0m  %s MB $(T comprimidos compressed)\n" "$(T Compresor Compressor)" "$(color 0)" "$(bar "$comp" "$RAM_MB")" "$comp"
    printf "%-12s %s%s\033[0m  $(T 'carga %s en %s núcleos' 'load %s on %s cores')\n" "CPU" "$(color $ll)" "$(bar "${load%.*}" "$NCPU")" "$load" "$NCPU"
    printf "%-12s %s%s GB $(T libres free)\033[0m%s\n" "$(T Disco Disk)" "$(color $dl)" "$disk" "$([ $dl = 2 ] && T '  ← sin espacio para swap: riesgo de bloqueo' '  ← no room for swap: it may freeze')"
    printf '\n\033[1m%-34s %10s %7s %6s\033[0m\n' "App" "$(T Memoria Memory)" "CPU" "Proc."
    echo "$groups" | head -15 | awk -F'\t' '{ m=($1>=1024)?sprintf("%.1f GB",$1/1024):sprintf("%d MB",$1);
      c=($2>=100)?"\033[31m":(($2>=40)?"\033[33m":"");
      printf "%-34.34s %10s %s%6s%%\033[0m %6d\n", $4, m, c, $2, $3 }'
    [ -n "$AGENTS_TXT" ] && printf '\n%s\n' "$AGENTS_TXT"
    [ "$claude" -gt "$CLAUDE_SESSIONS_WARN" ] && printf "\033[33m$(T 'Más de %s sesiones de Claude Code abiertas' 'More than %s Claude Code sessions open')\033[0m\n" "$CLAUDE_SESSIONS_WARN"
    echo
  )
  clear; printf '%s\n' "$out"
  sleep "$EVERY"
done
