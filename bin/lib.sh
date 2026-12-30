#!/bin/bash
# Shared helpers for mac-care scripts.

MC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# numbers as "1.5", not "1,5", whatever the user's language (ps, du, awk, printf…)
export LC_ALL=C
unset LANG
# Python: the one bundled in the app (Resources/python next to Resources/core), the one in
# vendor/ (development), or the system's as a last resort (needs Apple's command line tools).
if [ -z "$MC_PYTHON" ]; then
  if [ "$(uname -m)" = x86_64 ]; then sfx="-x86_64"; else sfx=""; fi   # Intel Macs use their own build
  for c in "$MC_DIR/../python$sfx/bin/python3" "$MC_DIR/vendor/python$sfx/bin/python3" /usr/bin/python3; do
    [ -x "$c" ] && { MC_PYTHON="$c"; break; }
  done
fi
export MC_PYTHON
export PYTHONDONTWRITEBYTECODE=1   # never write __pycache__ (inside the app it would break the signature)

source "$MC_DIR/bin/lang.sh"; mc_lang="$MC_LANG"
# shellcheck source=/dev/null
source "$MC_DIR/config.sh"
# choices made in the app (onboarding / preferences) override the defaults
[ -f "$HOME/Library/Application Support/mac-care/settings.sh" ] && source "$HOME/Library/Application Support/mac-care/settings.sh"
# personal overrides (hand-written, never touched by the app): extra EXCLUDE paths, thresholds…
[ -f "$HOME/Library/Application Support/mac-care/local.sh" ] && source "$HOME/Library/Application Support/mac-care/local.sh"
MC_LANG="$mc_lang"   # settings.sh has the user's choice; the language of whoever runs this goes first
MC_STATE="$HOME/Library/Application Support/mac-care"
# where code lives (same list as agents.dev_roots, without the transcript-based guesses)
export DEV_ROOT   # the Python side (agents.dev_roots) reads it too
BREW_PREFIX=/opt/homebrew; [ -d "$BREW_PREFIX" ] || BREW_PREFIX=/usr/local   # Apple Silicon vs Intel
# Full Disk Access: without it macOS asks once per protected folder (Desktop, Documents, Downloads,
# Pictures, other apps' data…) the first time anything looks inside. Macman stays out of them
# instead, so the user gives one permission in System Settings rather than a prompt per folder.
# Reading the TCC database needs Full Disk Access and never shows a prompt itself.
has_fda() { head -c1 "$HOME/Library/Application Support/com.apple.TCC/TCC.db" >/dev/null 2>&1; }
MC_FDA=0; has_fda && MC_FDA=1
DEV_ROOTS=()
if [ -n "$DEV_ROOT" ]; then IFS=: read -r -a DEV_ROOTS < <(printf '%s\n' "$DEV_ROOT"); else
  for c in Dev Developer Projects projects Code code src workspace Workspace repos Repos GitHub git Sites Documents/GitHub Documents/Projects; do
    case "$c" in Documents/*) [ "$MC_FDA" = 1 ] || continue;; esac
    [ -d "$HOME/$c" ] && DEV_ROOTS+=("$HOME/$c")
  done
fi
MC_LOG="$HOME/Library/Logs/mac-care.log"
mkdir -p "$MC_STATE" "$(dirname "$MC_LOG")"

log() { printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$MC_LOG"; }

free_kb() { df -k /System/Volumes/Data | awk 'NR==2{print $4}'; }
free_gb() { echo $(( $(free_kb) / 1048576 )); }

# Size of a path in KB (0 if missing).
size_kb() {
  local v=""
  [ -n "$1" ] && [ -e "$1" ] && v=$(du -sk "$1" 2>/dev/null | awk 'END{print $1}')
  echo "${v:-0}"
}

human() { # KB -> human readable
  awk -v k="$1" 'BEGIN{ if (k>=1048576) printf "%.1f GB", k/1048576; else if (k>=1024) printf "%.0f MB", k/1024; else printf "%d KB", k }'
}

is_excluded() {
  local p="$1/" e      # the slash: "…/repo/" in EXCLUDE also protects the folder itself
  for e in "${EXCLUDE[@]}"; do case "$p" in *"$e"*) return 0;; esac; done
  return 1
}

# What safe_rm may delete: absolute paths at least 3 levels deep inside $HOME (or inside Homebrew),
# plus the one shallower folder that is only a cache. Previews ask this too, so they never promise
# space that the real run would refuse to free.
rm_allowed() {
  case "$1" in
    */../*|*/..) return 1;;
    "$HOME"/*/*/*|/opt/homebrew/*/*|"$HOME/.gradle/caches") return 0;;
  esac
  return 1
}

# rm -rf with guards: only what rm_allowed accepts, never an excluded path.
safe_rm() {
  local p
  for p in "$@"; do
    [ -n "$p" ] || continue
    rm_allowed "$p" || { log "REFUSED rm $p"; continue; }
    is_excluded "$p" && { log "SKIP excluded $p"; continue; }
    [ -e "$p" ] || continue
    rm -rf -- "$p" && log "rm $p"
  done
}

ALERT_QUEUE="$MC_STATE/alerts.jsonl"

# quarantine_mv <batch> <paths…>: move to the quarantine instead of deleting (restorable 7 days).
# Same volume, so it is a rename (instant). manifest.jsonl records where each item came from.
QUARANTINE="$MC_STATE/quarantine"
quarantine_mv() {
  local batch="$1"; shift
  local dir="$QUARANTINE/$batch" p n kb
  mkdir -p "$dir"
  for p in "$@"; do
    [ -n "$p" ] && [ -e "$p" ] || continue
    case "$p" in "$HOME"/*/*) ;; *) log "REFUSED quarantine $p"; continue;; esac
    is_excluded "$p" && { log "SKIP excluded $p"; continue; }
    kb=$(size_kb "$p")
    # unique even for many folders with the same name (node_modules) in the same second
    n="$(date +%s)-$$-$RANDOM-$RANDOM__$(basename "$p")"
    while [ -e "$dir/$n" ]; do n="$(date +%s)-$$-$RANDOM-$RANDOM__$(basename "$p")"; done
    if mv -- "$p" "$dir/$n"; then
      "$MC_PYTHON" -I -c 'import json,sys; print(json.dumps({"orig": sys.argv[1], "stored": sys.argv[2], "kb": int(sys.argv[3])}))' \
        "$p" "$dir/$n" "$kb" >> "$dir/manifest.jsonl"
      log "quarantine $p -> $dir/$n"
    fi
  done
}

# notify <title> <message> [sound] [kind] [level: info|warn|critical] [quiet 0|1] [pid] [process start]
# Every alert is appended to alerts.jsonl (alert_row.py adds the state of the Mac): the app keeps it
# as its history (alert center) and, while it runs, publishes it as a native notification with
# buttons. The level always says how serious it is; "quiet" only says it must not pop up (quiet
# hours, muted topic, or `quiet`=1 because another alert already says it). Critical is never
# silenced by the user's quiet hours. Without the app, or when the history cannot be written (full
# disk), warn/critical get a plain banner here. Never a dialog. MC_QUIET tells the caller.
notify() {
  local kind="${4:-info}" level="${5:-warn}" snd="" saved=1
  MC_QUIET="${6:-0}"
  is_quiet "$kind" "$level" && MC_QUIET=1
  "$MC_PYTHON" -I "$MC_DIR/bin/alert_row.py" "$kind" "$level" "$1" "$2" "$MC_QUIET" "$7" "$8" 2>/dev/null >> "$ALERT_QUEUE" || saved=0
  if [ "$level" != info ] && [ "$MC_QUIET" = 0 ] && { [ $saved = 0 ] || ! pgrep -x MacCare >/dev/null 2>&1; }; then
    [ "$level" = critical ] && snd="${3:-Sosumi}"
    banner "$1" "$2" "$snd"
  fi
  log "ALERT $1: $2"
} 2>/dev/null

# banner <title> <message> <sound or empty>: a plain macOS notification.
# texts go in as arguments: quotes or backslashes in a process name can't break the script
banner() {
  osascript -e 'on run a' -e 'if item 3 of a is "" then' \
    -e 'display notification (item 2 of a) with title "Macman" subtitle (item 1 of a)' -e 'else' \
    -e 'display notification (item 2 of a) with title "Macman" subtitle (item 1 of a) sound name (item 3 of a)' \
    -e 'end if' -e 'end run' "$1" "$2" "$3" >/dev/null 2>&1
}

# is_quiet <kind> <level>: quiet hours, or "Silenciar 24 h" in the app (mute-<topic> holds the end
# time). Critical alerts always show.
is_quiet() {
  local until=0
  [ "$2" = critical ] && return 1
  in_quiet_hours && return 0
  [ -f "$MC_STATE/mute-${1%%-*}" ] && until=$(cat "$MC_STATE/mute-${1%%-*}" 2>/dev/null)
  case "$until" in ''|*[!0-9]*) until=0;; esac
  [ "$until" -gt "$(date +%s)" ]
}

# QUIET_HOURS="22-8": except critical alerts, nothing pops up in that range (history only).
in_quiet_hours() {
  [ -n "${QUIET_HOURS:-}" ] || return 1
  local h from to
  h=$(date +%-H); from=${QUIET_HOURS%-*}; to=${QUIET_HOURS#*-}
  case "$from$to" in ''|*[!0-9]*) return 1;; esac
  if [ "$from" -le "$to" ]; then [ "$h" -ge "$from" ] && [ "$h" -lt "$to" ]
  else [ "$h" -ge "$from" ] || [ "$h" -lt "$to" ]; fi
}

# alert_step <topic> <level 0|1|2> [value]: state-based alerts. Sets ALERT_STEP to "fire" when the
# topic enters or climbs a level (1 warning, 2 critical), when a critical one gets worse (`value`,
# lower is worse, dropped by ALERT_WORSE since the last alert) or lasts ALERT_REPEAT_H, or when it
# was silenced (alert_quiet) and may show now; to "clear" once it has stayed back at 0 for
# ALERT_CLEAR_MIN minutes (a short dip does not re-arm it); to "" otherwise. Rules about the same
# thing share a topic, so they never fire together. The caller builds the message only on "fire"
# (cheap loop). State: "<level> <notified at> <lower since> <value then> <silenced 0|1>", kept in
# memory too so an unwritable state folder can't turn it into an alert every 10 s. MC_NOW (epoch),
# if set, saves the call to date. No here-strings: they need a temporary file, i.e. free disk.
alert_step() {
  local topic="$1" new="$2" val="${3:-}" f="$MC_STATE/state-$1" now="${MC_NOW:-}" cur at low then hush var old line=""
  var="MC_ST_${1//[^A-Za-z0-9_]/_}"
  [ -n "$now" ] || now=$(date +%s)
  eval "old=\"\${$var:-}\""
  if [ -z "$old" ] && [ -f "$f" ]; then read -r line < "$f" 2>/dev/null; else line="$old"; fi
  set -- $line
  cur="${1:-}"; at="${2:-}"; low="${3:-}"; then="${4:-}"; hush="${5:-}"
  case "$cur" in ''|*[!0-9]*) cur=0;; esac
  case "$at" in ''|*[!0-9]*) at=0;; esac
  case "$low" in ''|*[!0-9]*) low=0;; esac
  case "$then" in ''|*[!0-9]*) then=-;; esac
  case "$val" in ''|*[!0-9]*) val=-;; esac
  [ "$then" = - ] && [ "$cur" -gt 0 ] && then=$val   # state written by an older version
  case "$hush" in 1) ;; *) hush=0;; esac
  ALERT_STEP=""
  if [ "$new" -gt "$cur" ]; then
    ALERT_STEP=fire; cur=$new; low=0
  elif [ "$new" -eq "$cur" ]; then
    low=0
    if [ "$new" -ge 2 ]; then
      [ $(( now - at )) -ge $(( ${ALERT_REPEAT_H:-2} * 3600 )) ] && ALERT_STEP=fire
      [ "$val" != - ] && [ "$then" != - ] && [ $(( then - val )) -ge "${ALERT_WORSE:-2}" ] && ALERT_STEP=fire
    fi
    [ "$new" -ge 1 ] && [ $hush = 1 ] && ! is_quiet "$topic" warn && ALERT_STEP=fire
  else
    [ "$low" -eq 0 ] && low=$now
    if [ $(( now - low )) -ge $(( ${ALERT_CLEAR_MIN:-10} * 60 )) ]; then
      [ "$new" -eq 0 ] && ALERT_STEP=clear
      cur=$new; low=0; hush=0
    fi
  fi
  [ "$ALERT_STEP" = fire ] && { at=$now; then=$val; hush=0; }
  line="$cur $at $low $then $hush"
  if [ "$line" != "$old" ]; then
    eval "$var=\"$line\""
    echo "$line" > "$f" 2>/dev/null
  fi
  return 0
} 2>/dev/null

# alert_quiet <topic>: its last alert was silenced (quiet hours, muted): show it when that ends.
alert_quiet() {
  local var="MC_ST_${1//[^A-Za-z0-9_]/_}" line
  eval "line=\"\${$var:-}\""
  [ -n "$line" ] || return 0
  line="${line% *} 1"
  eval "$var=\"$line\""
  echo "$line" > "$MC_STATE/state-$1" 2>/dev/null
  return 0
} 2>/dev/null

# cooling <key> <seconds>: true while that alert is still in its cooldown (lets callers skip
# building expensive messages)
# Timestamps also live in memory (MC_LAST_<key>), so a full disk or an unwritable state folder can't
# turn an alert into one every 10 s; a half-written file reads as 0 instead of killing the caller.
last_alert() {
  local f="$MC_STATE/alert-$1" v="" mem
  [ -f "$f" ] && v=$(cat "$f" 2>/dev/null)
  case "$v" in ''|*[!0-9]*) v=0;; esac
  eval "mem=\${MC_LAST_${1//[^A-Za-z0-9_]/_}:-0}"
  [ "$mem" -gt "$v" ] && v=$mem
  echo "$v"
}
cooling() {
  [ $(( $(date +%s) - $(last_alert "$1") )) -lt "$2" ]
}

# alert_once <key> <cooldown seconds> <title> <message> [level] [kind] [pid] [process start]:
# notify unless the key fired recently (the kind defaults to the key)
alert_once() {
  local f="$MC_STATE/alert-$1" last now
  now=$(date +%s)
  last=$(last_alert "$1")
  [ $(( now - last )) -lt "$2" ] && return 1
  eval "MC_LAST_${1//[^A-Za-z0-9_]/_}=$now"
  echo "$now" > "$f" 2>/dev/null
  notify "$3" "$4" "" "${6:-$1}" "${5:-warn}" 0 "$7" "$8"
}

# ---- live metrics (cheap: sysctl/vm_stat only) ----

# 1 normal, 2 warning, 4 critical (what Activity Monitor's pressure graph shows as green/yellow/red)
mem_pressure_level() { sysctl -n kern.memorystatus_vm_pressure_level; }
# percent of memory the kernel considers available
mem_available_pct() { sysctl -n kern.memorystatus_level; }
# "used total" in MB
swap_mb() { sysctl -n vm.swapusage | awk '{gsub("M","",$3); gsub("M","",$6); print int($6), int($3)}'; }
# memory held by the compressor, in MB
# (page size from vm_stat's own header: 16 KB on Apple Silicon, 4 KB on Intel)
compressor_mb() { vm_stat | awk '/page size of/{ps=$8} /occupied by compressor/{gsub("\\.","",$5); print int($5*(ps?ps:16384)/1048576)}'; }
load1() { sysctl -n vm.loadavg | awk '{print $2}'; }

# Memory and CPU grouped by app. Output lines: "<mem MB>\t<cpu %>\t<count>\t<group>\t<.app path or empty>",
# biggest first (bin/procmem.py: one implementation for the app, the CLI and the watchman).
app_groups() { "$MC_PYTHON" -I "$MC_DIR/bin/procmem.py" groups 2>/dev/null; }

# "Claude: 9 sesiones (7.6 GB), 5 inactivas con 3.4 GB" — for alerts; empty if no sessions
agents_hint() {
  "$MC_PYTHON" -I "$MC_DIR/bin/agents.py" live --json 2>/dev/null | "$MC_PYTHON" -I -c '
import json, sys
ss = json.load(sys.stdin)["sessions"]
if ss:
    idle = [s for s in ss if s["status"].startswith("inactiva")]
    gb = lambda l: sum(s["mem_mb"] + s["children_mem_mb"] for s in l) / 1024
    print("Claude: %d sesiones (%.1f GB)%s" % (len(ss), gb(ss), ", %d inactivas con %.1f GB: ciérralas" % (len(idle), gb(idle)) if idle else ""))
' 2>/dev/null
}

# "Brave 6.1 GB (26), Claude Code 2.8 GB (9), …" — top N groups with process counts (metrics CSV)
top_groups_text() {
  app_groups | head -"${1:-3}" | awk -F'\t' '{printf "%s%s %.1f GB (%d)", (NR>1?", ":""), $4, $1/1024, $3}'
}

# "Brave Browser (21.9 GB) y Node / Bun (6.8 GB)" — top N groups, worded for notifications
top_apps_text() {
  app_groups | head -"${1:-2}" | awk -F'\t' -v and="$(T ' y ' ' and ')" -v ses="$(T '(sesiones)' '(sessions)')" '
    {sub(/\(sesiones\)/, ses, $4); a[NR]=sprintf("%s (%.1f GB)", $4, $1/1024)}
    END{for(i=1;i<=NR;i++) printf "%s%s", (i==1?"":(i==NR?and:", ")), a[i]}'
}
