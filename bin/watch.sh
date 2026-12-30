#!/bin/bash
# Slow checks (disk, swap, CPU hogs), run by monitor.sh every 15 minutes. Read-only: it only notifies.
source "$(dirname "$0")/lib.sh"
NOW=$(date +%s)

# Disk and swap are watched by monitor.sh every 10 s (one alert per topic, see alert_step).

# CPU hogs: same pid above the threshold in two consecutive runs
PREV="$MC_STATE/hogs.prev"; CUR="$MC_STATE/hogs.cur"
ps -Ao pid=,pcpu=,comm= | awk -v t="$CPU_HOG_PCT" '$2>=t{c=$3; for(i=4;i<=NF;i++)c=c" "$i; n=split(c,a,"/"); print $1"\t"int($2)"\t"a[n]}' > "$CUR"
if [ -f "$PREV" ]; then
  while IFS=$'\t' read -r pid pct name; do
    case "$name" in mediaanalysisd|photoanalysisd|mds_stores|mdworker*|backupd|kernel_task) continue;; esac
    grep -q "^$pid	" "$PREV" || continue
    # the pid and the time it started: "Detener…" must not reach another process that got the pid later.
    # None for macOS's own processes: they cannot be stopped from Macman.
    start=$(ps -o lstart= -p "$pid" 2>/dev/null); ref=$pid
    case "$(ps -o comm= -p "$pid" 2>/dev/null)" in /System/*|/usr/libexec/*|/usr/sbin/*|/sbin/*|/Library/Apple/*) ref=""; start="";; esac
    alert_once "cpu-$pid" $((ALERT_COOLDOWN_H*3600)) "$(T "Un proceso no para de trabajar" "A process will not stop working")" \
      "$(T "$name lleva más de 15 minutos ocupando unos $(( (pct + 50) / 100 )) núcleos del procesador." "$name has been using about $(( (pct + 50) / 100 )) processor cores for more than 15 minutes.")" warn "cpu-$pid" "$ref" "$start"
  done < "$CUR"
fi
mv "$CUR" "$PREV"

log "watch free=$(free_gb)GB hogs=$(wc -l < "$PREV" | tr -d ' ')"
# keep the log small
[ "$(wc -l < "$MC_LOG")" -gt 5000 ] && tail -2000 "$MC_LOG" > "$MC_LOG.tmp" && mv "$MC_LOG.tmp" "$MC_LOG"
# and the alert history the app shows (it notices the shorter file and starts over)
[ -f "$ALERT_QUEUE" ] && [ "$(wc -l < "$ALERT_QUEUE")" -gt 1000 ] && tail -500 "$ALERT_QUEUE" > "$ALERT_QUEUE.tmp" && mv "$ALERT_QUEUE.tmp" "$ALERT_QUEUE"
# plan-limit readings (~160 a day): about a month
f="$MC_STATE/limits-history.jsonl"
[ -f "$f" ] && [ "$(wc -l < "$f")" -gt 6000 ] && tail -4500 "$f" > "$f.tmp" && mv "$f.tmp" "$f"
# cooldown marks of processes and plan windows that are long gone
find "$MC_STATE" -maxdepth 1 \( -name 'alert-cpu-*' -mtime +2 -o -name 'alert-limit-*' -mtime +12 \) -delete 2>/dev/null
# the watchman's error output: launchd keeps the file open, so it is emptied in place
f="$HOME/Library/Logs/mac-care.err"
if [ -f "$f" ] && [ "$(stat -f %z "$f")" -gt 1048576 ]; then
  tail -c 65536 "$f" > "$f.tmp" 2>/dev/null && cat "$f.tmp" > "$f" 2>/dev/null || : > "$f"
  rm -f "$f.tmp"
fi
exit 0
