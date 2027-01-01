# mac-care settings. Sourced by scan.sh, clean.sh and watch.sh.

# Watcher thresholds
CPU_HOG_PCT=150            # a process above this in two consecutive checks is a hog
ALERT_COOLDOWN_H=6         # do not repeat the same CPU / plan-limit alert within this many hours
ALERT_REPEAT_H=2           # a critical memory/disk alert that persists is repeated this often
ALERT_WORSE=2              # …and at once every time the free disk drops this many GB more
ALERT_CLEAR_MIN=10         # a topic must stay normal this long before "back to normal" (and re-arming)
QUIET_HOURS=""             # e.g. "22-8": only critical alerts pop up in that range; the rest goes to history

# Live memory monitor (monitor.sh, every MON_INTERVAL seconds)
MON_INTERVAL=10
MEM_WARN_SECS=30           # pressure "warning" sustained this long -> notification
MEM_AVAIL_CRIT_PCT=12      # available memory at or below this -> critical alert
DISK_SWAP_MIN_GB=25        # below this macOS may not grow swap: disk warning
DISK_CRIT_GB=10            # below this the disk alert is critical, and so is any sustained memory pressure
SAMPLE_SECS=60             # write a metrics sample (CSV) this often
CLAUDE_SESSIONS_WARN=8     # more Claude Code sessions than this -> mention it in alerts/advice
LIMITS_EVERY=1800          # refresh Claude plan limits this often (one tiny Haiku request per account used since the last one)
LIMITS_SOONER=600          # …and this often the one whose 5-hour window is about to run out
LIMIT_WARN_PCT=90          # alert when an account passes this % of its 5-hour or weekly window
LIMIT_SOON_MIN=60          # …or sooner: this many minutes before a 5-hour window runs out at its pace (a day for the weekly one; 0: never)
CARE_EVERY_DAYS=7          # Smart Care runs by itself this often (cleans regenerable files + report)
CARE_HOURS="10-19"         # only between these hours, and only while memory pressure is normal
CARE_AUTO_CLEAN=0          # 1: the weekly Smart Care also cleans regenerable files (the app asks)
LIMIT_PROBES=0             # 1: read Claude plan limits in the background (the app turns it on with AI features)

# Time at the Mac (activity.py): when the last key or click was, never which one. Kept until the user deletes it.
ACTIVITY=1                 # 0: do not record it
ACTIVE_GAP_SECS=300        # this long without touching anything is a pause
ACTIVE_EVERY=30            # look this often

# Memory guard (bin/guard.py; the app turns it on in Ajustes). Reversible only: lower priority and
# pause, undone by itself; it never closes anything.
GUARD_ENABLED=0
GUARD_PAUSE="builds,docker,ai-idle,orphans,apps"   # what it may lower/pause
GUARD_APPS="Simulator,Android Emulator"   # apps it may pause while they are NOT in front (comma separated)
GUARD_NEVER=""             # names it must never touch, on top of the built-in list
GUARD_MAX_MIN=15           # anything paused comes back after this many minutes at the latest
RESERVE_GB=0               # emergency disk reserve, released when swap needs the room (the app sets 5)
EMERGENCY_CLEAN=0          # 1: clean regenerable caches when the disk drops below DISK_CRIT_GB

# Cleaning
DEV_ROOT=""                # empty: detect (~/Dev, ~/Developer, ~/Projects, ~/code, ~/src…); or set one path
STALE_DEPS_DAYS=30         # node_modules / Pods untouched this long are removable
STALE_BUILD_DAYS=7         # .next / android build dirs untouched this long are removable

# Paths never touched by clean.sh (substring match). Personal additions go in
# ~/Library/Application Support/mac-care/local.sh, e.g.  EXCLUDE+=("/work/important-repo/")
EXCLUDE=()

# Caches under ~/Library/Caches that are kept (tools need them to run)
KEEP_CACHES=(
  "ms-playwright"
  "ms-playwright-mcp"
)
