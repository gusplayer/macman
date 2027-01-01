#!/bin/bash
# Live monitor run by launchd (KeepAlive). Every MON_INTERVAL seconds it reads memory pressure,
# available memory, swap and disk with cheap sysctl calls, and warns BEFORE the Mac locks up
# (force-quit dialog, watchdog reboot). Also records a metrics CSV and, after a crash reboot,
# reports what was happening right before it. It never kills anything; the only things it deletes
# are its own old metrics, quarantine batches older than 7 days, and (if the user allows it) the
# weekly Smart Care cleanup of regenerable files.
source "$(dirname "$0")/lib.sh"

METRICS_DIR="$MC_STATE/metrics"
mkdir -p "$METRICS_DIR"
warn_since=0
calm_since=0
last_guard=0
last_look=0
last_sample=0
last_watch=0
last_limits=0
last_prune=0
last_stamp=0
# the last 5 minutes of free disk and used swap (MB), to see how fast they move
TREND_SECS=${MC_TREND_SECS:-300}   # (the tests shorten it)
TREND_N=$(( TREND_SECS / ${MON_INTERVAL:-10} )); [ "$TREND_N" -gt 0 ] || TREND_N=1
tick=0
H_AT=(); H_DISK=(); H_SWAP=()

# After a reboot caused by a hang or panic, explain it with the last samples recorded.
check_crash_reboot() {
  local seen="$MC_STATE/last-reset-seen" latest prev
  latest=$(ls -t /Library/Logs/DiagnosticReports/ResetCounter-*.diag /Library/Logs/DiagnosticReports/panic-*.panic 2>/dev/null | head -1)
  [ -n "$latest" ] || return
  prev=$(cat "$seen" 2>/dev/null)
  [ "$latest" = "$prev" ] && return
  echo "$latest" > "$seen"
  [ -z "$prev" ] && return   # first run: just remember it
  local why
  why=$(grep -ho '"panic_string":"[^\\"]*' /Library/Logs/DiagnosticReports/.contents.panic 2>/dev/null | head -1 | cut -c17-120)
  # the last sample taken before the crash (the monitor may start long after the reboot)
  local last="" before
  before=$(date -r "$(stat -f %m "$latest")" '+%F %T')
  last=$(ls "$METRICS_DIR"/*.csv 2>/dev/null | sort | tail -2 | while IFS= read -r c; do cat "$c"; done | awk -F, -v b="$before" \
    -v fmt="$(T 'memoria disponible %s%%, swap %d de %d GB, disco %s GB; lo que más usaba: %s' '%s%% of memory available, %d of %d GB of swap, %s GB of disk; using the most: %s')" '
    $1 ~ /^[0-9]/ && $1 < b {t=$10; gsub(/ \([0-9]+\)/,"",t); gsub(";",",",t)
      r=sprintf(fmt, $3, $4/1024+0.5, $5/1024+0.5, $7, t)}
    END{print r}')
  notify "$(T "El Mac se reinició por un bloqueo" "The Mac restarted after freezing")" \
    "$(T "Antes del bloqueo: ${last:-sin datos}." "Before it froze: ${last:-no data}.")" Sosumi crash critical
  log "CRASH-REBOOT $latest :: ${why:-watchdog} :: $last"
}

sample() { # ts,pressure,avail%,swap_used,swap_total,compressor_mb,disk_free_gb,load1,claude_sessions,top_groups
  local d t f row
  read -r d t < <(date '+%F %T')
  f="$METRICS_DIR/$d.csv"
  [ -f "$f" ] || echo "ts,pressure,avail_pct,swap_used_mb,swap_total_mb,compressor_mb,disk_free_gb,load1,claude_sessions,top_groups" > "$f"
  row=$("$MC_PYTHON" -I "$MC_DIR/bin/procmem.py" sample 4 2>/dev/null)   # compressor,load,claude,groups
  [ -n "$row" ] || row="0,0,0,"
  echo "$d $t,$1,$2,$3,$4,${row%%,*},$5,${row#*,}" >> "$f"
}

# read_metrics: level, avail, sw_used, sw_total (MB), disk_mb and disk (GB). Two processes in all.
read_metrics() {
  # "2" "48" "total = 7168.00M  used = 6065.25M  free = 1102.75M  (encrypted)"
  set -- $(sysctl -n kern.memorystatus_vm_pressure_level kern.memorystatus_level vm.swapusage)
  level=${1:-1}; avail=${2:-100}; sw_total=${5%%.*}; sw_used=${8%%.*}
  case "$level$avail" in *[!0-9]*) level=1; avail=100;; esac
  case "$sw_total" in ''|*[!0-9]*) sw_total=0;; esac
  case "$sw_used" in ''|*[!0-9]*) sw_used=0;; esac
  set -- $(df -k /System/Volumes/Data)   # 10 words of header, then: device blocks used available…
  case "${14}" in ''|*[!0-9]*) ;; *) disk_mb=$(( ${14} / 1024 ));; esac
  disk=$(( disk_mb / 1024 ))
}

# trend: compares now with 5 minutes ago. eta_min = minutes until the disk is full at this pace
# (0: not falling fast, i.e. less than 3 GB in 5 min or more than 15 min left). swap_rush = GB of
# swap added in those 5 minutes, when they are 3 or more and there is little disk left for more.
trend() {
  local i=$(( tick % TREND_N )) span fall grow
  eta_min=0; swap_rush=0
  if [ -n "${H_AT[$i]}" ]; then
    span=$(( now - H_AT[i] ))
    if [ "$span" -gt 0 ] && [ "$span" -le $(( TREND_SECS * 3 / 2 )) ]; then   # longer: the Mac slept
      fall=$(( H_DISK[i] - disk_mb )); grow=$(( sw_used - H_SWAP[i] ))
      if [ "$fall" -ge 3072 ]; then
        eta_min=$(( disk_mb * span / fall / 60 + 1 ))
        [ "$eta_min" -gt 15 ] && eta_min=0
      fi
      [ "$grow" -ge 3072 ] && [ "$disk" -lt "$DISK_SWAP_MIN_GB" ] && { swap_rush=$(( grow / 1024 )); eta_min=0; }   # one cause, one alert
    fi
  fi
  H_AT[$i]=$now; H_DISK[$i]=$disk_mb; H_SWAP[$i]=$sw_used
  tick=$(( tick + 1 ))
}

# Time at the Mac: the last key, click or move (one cheap ioreg), as stretches "start end" that
# activity.py adds up. Never what was typed nor where. `now` is the stretch going on; it goes to `spans`
# when it ends, and every half hour in case the Mac freezes (the reader joins them).
ACT_DIR="$MC_STATE/activity"
act_start=0; act_last=0; act_floor=0; last_act=0; last_round=0
activity_load() {
  mkdir -p "$ACT_DIR"
  read -r act_start act_last 2>/dev/null < "$ACT_DIR/now"
  case "$act_start" in ''|*[!0-9]*) act_start=0;; esac
  case "$act_last" in ''|*[!0-9]*) act_start=0; act_last=0;; esac
}
activity() {
  local idle last
  idle=$(ioreg -r -c IOHIDSystem -d 1 -k HIDIdleTime 2>/dev/null)
  case "$idle" in *'"HIDIdleTime" = '[0-9]*) ;; *) return;; esac
  idle=${idle##*'"HIDIdleTime" = '}; idle=${idle%%[!0-9]*}
  last=$(( now - idle / 1000000000 ))
  # after a sleep the counter goes on from where it was: only what is touched from then on is known
  [ "$last" -ge "$act_floor" ] && [ "$last" -gt "$act_last" ] || return
  if [ "$act_start" -eq 0 ] || [ $(( last - act_last )) -gt "$ACTIVE_GAP_SECS" ]; then
    [ "$act_start" -gt 0 ] && echo "$act_start $act_last" >> "$ACT_DIR/spans"
    act_start=$last
  elif [ $(( last - act_start )) -ge 1800 ]; then
    echo "$act_start $last" >> "$ACT_DIR/spans"
    act_start=$last
  fi
  act_last=$last
  echo "$act_start $act_last" > "$ACT_DIR/now"
}

# its own code and the app's settings: when either changes, exit and let launchd start it again
# (so a new version runs, and switching the guard on or off in the app applies at once). Every
# round compares dates with a reference file (no process); once a minute, the exact dates, which
# also sees files replaced by older ones or deleted.
CODE_REF="$MC_STATE/monitor.ref"
stamp() { stat -f %m "$MC_DIR/bin/monitor.sh" "$MC_DIR/bin/lib.sh" "$MC_STATE/settings.sh" 2>/dev/null | tr '\n' ' '; }
changed() {
  local f
  for f in "$MC_DIR/bin/monitor.sh" "$MC_DIR/bin/lib.sh" "$MC_STATE/settings.sh"; do
    [ -f "$CODE_REF" ] && [ "$f" -nt "$CODE_REF" ] && return 0
  done
  [ $(( now - last_stamp )) -ge 60 ] || return 1
  last_stamp=$now
  [ "$(stamp)" != "$CODE_STAMP" ]
}

[ -n "$MC_MONITOR_LIB" ] && return 0   # tests source the functions above without starting the loop

CODE_STAMP=$(stamp)
: > "$CODE_REF"
CLOCK=$(( $(date +%s) - SECONDS ))   # epoch without calling date every round (SECONDS counts sleep too)
disk_mb=99999999   # until df answers: never an alarm for not knowing
# the limits read before this start still count: asking every account again costs ~15 s of CPU
last_limits=$(stat -f %m "$MC_STATE/limits.json" 2>/dev/null); last_limits=${last_limits:-0}
log "monitor start (pid $$)"
check_crash_reboot
if [ "${ACTIVITY:-1}" = 1 ]; then
  activity_load
  # the first time, the days macOS still remembers
  [ -f "$ACT_DIR/imported" ] || nohup nice -n 15 "$MC_PYTHON" -I "$MC_DIR/bin/activity.py" import </dev/null >/dev/null 2>&1 &
fi
# the guard was switched off with something still paused: undo it now
[ -s "$MC_STATE/paused.json" ] && [ "${GUARD_ENABLED:-0}" != 1 ] && "$MC_PYTHON" -I "$MC_DIR/bin/guard.py" resume >/dev/null 2>&1

while true; do
  now=$(( CLOCK + SECONDS )); MC_NOW=$now
  [ -f "$MC_DIR/bin/lib.sh" ] || exit 0   # the app was moved or deleted
  changed && { log "monitor: code or settings changed, restarting"; exit 0; }
  read_metrics
  trend
  [ "$last_round" -gt 0 ] && [ $(( now - last_round )) -gt 60 ] && act_floor=$now   # the Mac slept
  last_round=$now
  [ "${ACTIVITY:-1}" = 1 ] && [ $(( now - last_act )) -ge "$ACTIVE_EVERY" ] && { last_act=$now; activity; }

  # Memory: 1 = pressure sustained, still time to act calmly; 2 = the Mac may freeze: the kernel
  # says so, or there is pressure and no disk left for swap, or swap is eating the last of the disk.
  # (Pressure with the disk merely below DISK_SWAP_MIN_GB used to be critical too: 7 alerts a day,
  # none of them near a freeze. See docs/monitoring.md.)
  mem=0
  if [ "$level" -ge 2 ]; then
    [ "$warn_since" -eq 0 ] && warn_since=$now
    [ $(( now - warn_since )) -ge "$MEM_WARN_SECS" ] && mem=1
  else
    warn_since=0
  fi
  if [ "$level" -ge 4 ] || [ "$avail" -le "$MEM_AVAIL_CRIT_PCT" ] || [ "$swap_rush" -gt 0 ] || \
     { [ "$mem" -eq 1 ] && [ "$disk" -lt "$DISK_CRIT_GB" ]; }; then
    mem=2
  fi
  alert_step mem "$mem"
  case "$ALERT_STEP" in
    fire)
      if [ "$mem" -eq 2 ]; then
        if [ "$swap_rush" -gt 0 ]; then why=$(T "macOS pasó ${swap_rush} GB de memoria al disco en 5 minutos y solo quedan ${disk} GB." "macOS moved ${swap_rush} GB of memory to the disk in 5 minutes and only ${disk} GB are left.")
        elif [ "$disk" -lt "$DISK_CRIT_GB" ]; then why=$(T "Quedan ${disk} GB de disco y macOS los necesita como memoria extra." "${disk} GB of disk are left and macOS needs them as extra memory.")
        else why=$(T "macOS casi no tiene memoria disponible." "macOS has almost no memory available."); fi
        top=$(top_apps_text 2)
        notify "$(T "Memoria al límite: el Mac puede congelarse" "Memory at the limit: the Mac may freeze")" "$why $(T "Lo que más usa: $top." "Using the most: $top.")" Sosumi mem-critical critical
        log "SNAPSHOT"; app_groups | head -12 | sed 's/^/  /' >> "$MC_LOG"
      else
        top=$(top_apps_text 2)
        notify "$(T "La memoria está exigida" "Memory is under pressure")" "$(T "Todavía hay margen. Lo que más usa: $top." "There is still room. Using the most: $top.")" "" mem-warn warn
        [ "$MC_QUIET" = 1 ] && alert_quiet mem
      fi ;;
    clear) notify "$(T "La memoria volvió a la normalidad" "Memory is back to normal")" "$(T "Ya no hay riesgo de bloqueo." "There is no longer a risk of freezing.")" "" mem-ok info ;;
  esac

  # Disk: below DISK_SWAP_MIN_GB macOS may not be able to grow swap; below DISK_CRIT_GB, or falling
  # so fast that it will be full in minutes, it is urgent, and it is told again every time it loses
  # ALERT_WORSE GB more. The warning goes to the history only while the memory alert says it already.
  dl=0; [ "$disk" -lt "$DISK_SWAP_MIN_GB" ] && dl=1
  { [ "$disk" -lt "$DISK_CRIT_GB" ] || [ "$eta_min" -gt 0 ]; } && dl=2
  alert_step disk "$dl" "$disk"
  case "$ALERT_STEP" in
    fire)
      if [ "$eta_min" -gt 0 ]; then
        notify "$(T "El disco se está llenando muy rápido" "The disk is filling up very fast")" \
          "$(T "Quedan ${disk} GB y, a este ritmo, se acaban en unos ${eta_min} min. Detén lo que esté escribiendo o libera espacio ahora." "${disk} GB are left and, at this rate, they will be gone in about ${eta_min} min. Stop whatever is writing or free up space now.")" Sosumi disk-critical critical
      elif [ "$dl" -eq 2 ]; then
        notify "$(T "Disco casi lleno: el Mac puede congelarse" "Disk almost full: the Mac may freeze")" \
          "$(T "Quedan ${disk} GB. Libera espacio ahora: macOS lo necesita como memoria extra." "${disk} GB are left. Free up space now: macOS needs it as extra memory.")" Sosumi disk-critical critical
      else
        dup=0; [ "$mem" -eq 2 ] && dup=1
        notify "$(T "Poco espacio en disco" "Low disk space")" \
          "$(T "Quedan ${disk} GB. Con menos de ${DISK_CRIT_GB} GB, el Mac puede congelarse si se le acaba la memoria." "${disk} GB are left. Below ${DISK_CRIT_GB} GB the Mac may freeze if it runs out of memory.")" "" disk-warn warn "$dup"
        [ "$MC_QUIET" = 1 ] && [ "$dup" = 0 ] && alert_quiet disk
      fi ;;
    clear) notify "$(T "El disco vuelve a tener espacio" "The disk has space again")" "$(T "Quedan ${disk} GB libres." "${disk} GB are free.")" "" disk-ok info ;;
  esac

  # Memory guard (opt-in, reversible: guard.py). It runs only while memory is under pressure or
  # something is still paused, so the normal loop stays as cheap as before.
  if [ "$mem" -eq 0 ]; then [ "$calm_since" -eq 0 ] && calm_since=$now; else calm_since=0; fi
  # Looking for something to act on costs ~350 ms of CPU: every 30 s while it is critical or has just
  # begun, every 2 min while a warning lasts. In between, "hold" only gives back what is due (~30 ms).
  look_every=30
  [ "$mem" -eq 1 ] && [ $(( now - warn_since )) -ge 120 ] && look_every=120
  if [ "${GUARD_ENABLED:-0}" = 1 ] && [ "$mem" -ge 1 ] && [ $(( now - last_look )) -ge "$look_every" ]; then
    last_guard=$now; last_look=$now
    "$MC_PYTHON" -I "$MC_DIR/bin/guard.py" step "$mem" >/dev/null 2>&1 &
  elif [ "${GUARD_ENABLED:-0}" = 1 ] && [ "$mem" -ge 1 ] && [ -s "$MC_STATE/paused.json" ] && [ $(( now - last_guard )) -ge 30 ]; then
    last_guard=$now
    "$MC_PYTHON" -I "$MC_DIR/bin/guard.py" step "$mem" hold >/dev/null 2>&1 &
  elif [ -s "$MC_STATE/paused.json" ] && [ $(( now - last_guard )) -ge 30 ] && \
       { [ "${GUARD_ENABLED:-0}" != 1 ] || { [ "$mem" -eq 0 ] && [ $(( now - calm_since )) -ge 120 ]; }; }; then
    last_guard=$now
    "$MC_PYTHON" -I "$MC_DIR/bin/guard.py" step 0 >/dev/null 2>&1 &   # calm for 2 min: undo everything
  fi

  # Emergency disk reserve: deleted at once when swap needs the room (a cheap file test first).
  if [ -f "$MC_STATE/reserve.bin" ] && { [ "$disk" -lt "$DISK_CRIT_GB" ] || { [ "$mem" -eq 2 ] && [ "$disk" -lt "$DISK_SWAP_MIN_GB" ]; }; }; then
    "$MC_PYTHON" -I "$MC_DIR/bin/guard.py" reserve "$mem" "$disk" >/dev/null 2>&1
  fi
  # Emergency cleanup of regenerable caches when the disk is critical (EMERGENCY_CLEAN=1), at most every 6 h.
  if [ "$disk" -lt "$DISK_CRIT_GB" ] && [ "${EMERGENCY_CLEAN:-0}" = 1 ] && ! cooling emergency-clean 21600; then
    MC_LAST_emergency_clean=$now; echo "$now" > "$MC_STATE/alert-emergency-clean" 2>/dev/null
    log "emergency clean: caches (disk ${disk} GB)"
    nohup "$MC_DIR/bin/clean.sh" caches </dev/null >/dev/null 2>&1 &
  fi

  if [ $(( now - last_sample )) -ge "$SAMPLE_SECS" ]; then
    sample "$level" "$avail" "$sw_used" "$sw_total" "$disk"; last_sample=$now
    [ $(( now - last_prune )) -ge 3600 ] && { last_prune=$now; find "$METRICS_DIR" -name '*.csv' -mtime +14 -delete 2>/dev/null; }
  fi
  # Claude plan limits per account (each refresh = one tiny Haiku request per account). Runs in the
  # background (it can take a while). Each probe starts a Node process, so with memory pressure it
  # waits until the numbers are an hour old and asks one account at a time, and it never runs while
  # memory or disk are critical. Only with the user's consent (LIMIT_PROBES=1, set by the app when AI
  # features are on). `--alerts` prints one line per window that reached LIMIT_WARN_PCT or 100 %, or that
  # runs out within LIMIT_SOON_MIN at its pace. agents.py leaves limits-hurry while an account is close to
  # running out: only that one is asked again, sooner.
  lim_every=$LIMITS_EVERY; serial=""
  [ -s "$MC_STATE/limits-hurry" ] && lim_every=$LIMITS_SOONER
  [ "$level" -ge 2 ] && { [ "$lim_every" -lt "$LIMITS_EVERY" ] && lim_every=1800 || lim_every=3600; serial="--serial"; }
  if [ "${LIMIT_PROBES:-0}" = 1 ] && [ $(( now - last_limits )) -ge "$lim_every" ] && [ "$mem" -lt 2 ] && [ "$dl" -lt 2 ] && \
     ! pgrep -f "agents.py limits --refresh" >/dev/null; then
    last_limits=$now
    ( "$MC_PYTHON" -I "$MC_DIR/bin/agents.py" limits --refresh $serial --alerts "$LIMIT_WARN_PCT" --soon "$LIMIT_SOON_MIN" 2>/dev/null |
        while IFS=$'\t' read -r key kind title text; do
          alert_once "$key" 864000 "$title" "$text" warn "$kind"   # once before and once at 100 %: the key carries its reset time
        done ) &
  fi

  # Smart Care: weekly, during the day, only when the Mac is calm (checked every 15 min).
  if [ $(( now - last_watch )) -ge 900 ] && [ "$level" -eq 1 ]; then
    hour=$(date +%-H); from=${CARE_HOURS%-*}; to=${CARE_HOURS#*-}
    # the newest of the last report and the last attempt: a run that failed before writing its
    # report must not start again every 15 minutes
    last_report=$(ls -t "$MC_STATE"/reports/*.json "$MC_STATE/care-attempt" 2>/dev/null | head -1)
    age_days=999
    [ -n "$last_report" ] && age_days=$(( (now - $(stat -f %m "$last_report")) / 86400 ))
    if [ "$hour" -ge "$from" ] && [ "$hour" -lt "$to" ] && [ "$age_days" -ge "$CARE_EVERY_DAYS" ] && ! pgrep -f "care.py run" >/dev/null; then
      log "smart care: starting (last report ${age_days} d ago)"
      touch "$MC_STATE/care-attempt"
      care_args="run --no-clean"; [ "${CARE_AUTO_CLEAN:-0}" = "1" ] && care_args="run"
      nohup "$MC_PYTHON" -I "$MC_DIR/bin/care.py" $care_args </dev/null >/dev/null 2>&1 &
    fi
  fi

  # Quarantine older than 7 days is deleted for good (cheap; checked with the slow checks).
  [ $(( now - last_watch )) -ge 900 ] && "$MC_PYTHON" -I "$MC_DIR/bin/quarantine.py" purge --expired >/dev/null 2>&1

  # Slower checks (CPU hogs) every 15 min; the disk reserve is (re)created here when the disk is healthy.
  if [ $(( now - last_watch )) -ge 900 ]; then
    { [ "${RESERVE_GB:-0}" -gt 0 ] || [ -f "$MC_STATE/reserve.bin" ]; } && \
      nohup "$MC_PYTHON" -I "$MC_DIR/bin/guard.py" reserve "$mem" "$disk" </dev/null >/dev/null 2>&1 &
    "$MC_DIR/bin/watch.sh"; last_watch=$now
  fi
  sleep "$MON_INTERVAL"
done
