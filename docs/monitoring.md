# Monitoring and memory guard

## Why a Mac reboots itself

Macman exists because of one Mac that rebooted 10 times in two weeks. The system reports in
`/Library/Logs/DiagnosticReports/` explained it:

```
panic: watchdog timeout: no checkins from watchdogd in 91 seconds
Compressor Info: 27% of compressed pages limit (OK) and 100% of segments limit (BAD)
                 with 7 swapfiles and LOW swap space
```

1. RAM fills up and macOS compresses memory.
2. When that is not enough, it writes memory to disk (swap).
3. The disk is almost full, so swap cannot grow and the compressor reaches its limit.
4. The "out of application memory" window appears, the system freezes, and after about 90 seconds the
   chip restarts the Mac.

So **free disk space is part of your memory**. That is why Macman watches both together.

## The watchman

`bin/monitor.sh` is a launchd agent. Every 10 seconds it reads memory pressure, swap and disk with
cheap system calls. It saves a sample every minute and runs slower checks (CPU per process) every 15
minutes. It uses around 0.4 % of one core.

Everything together (the app in the background, the island and the watchman) used **0.7 % of one core** and 120 MB, measured
for five minutes on an M4 Pro in normal use. Measure yours, or any other app, with `tools/cost.py 300`.

| Signal | Source | Note |
|---|---|---|
| Memory pressure | `kern.memorystatus_vm_pressure_level` | 1 normal, 2 warning, 4 critical |
| Memory in use | `host_statistics64` | The "Memory Used" of Activity Monitor |
| Memory available | `kern.memorystatus_level` | A kernel index, not free memory |
| Swap | `vm.swapusage` | Compared with RAM. Used/total is almost always "full" and means little |
| Memory per process | `proc_pid_rusage` | Physical footprint, like Activity Monitor |

Apps are grouped by their real executable, so all browser tabs count as one app.

## Alerts

There is one alert per topic, sent when it starts or gets worse.

| Topic | Level | When |
|---|---|---|
| Memory | busy | Pressure 2 or more for 30 s |
| Memory | **critical** | Pressure 4; or 12 % available or less; or sustained pressure with under 10 GB of disk; or swap growing 3 GB in 5 min with under 25 GB of disk |
| Disk | low | Under 25 GB |
| Disk | **critical** | Under 10 GB, or filling so fast that 15 minutes or less remain |
| CPU | warning | The same process over 150 % in two checks in a row |
| Plan limits | warning | An account is about to run out of its 5-hour or weekly window (see below), and when it reaches 100 % |
| Reboot after a freeze | **critical** | macOS left a new reset or panic report |

- Plan limits are told once before they run out and once when they do. Before is whichever comes first: 90 % used, or a pace that
  empties the 5-hour window within an hour (`LIMIT_SOON_MIN`), or the weekly one within a day. The alert says when it runs out and
  which other account has room.
- A critical alert repeats every 2 hours while it lasts. The disk one also repeats each time another
  2 GB are lost.
- "Back to normal" comes silently, after 10 calm minutes.
- During `QUIET_HOURS` only critical alerts appear. The rest go to the history.
- With the app open, alerts have buttons such as closing sleeping sessions or freeing space. Without
  it, they are plain macOS banners.

Every threshold is in [`config.sh`](../config.sh).

## Memory guard (off by default)

Turn it on in the app's settings or with `GUARD_ENABLED=1`. It only does **reversible** things.

| Memory | What it does |
|---|---|
| busy | Lowers the priority of what you allowed |
| critical | Pauses it, biggest first (`SIGSTOP`, or `docker pause`) |
| normal for 2 minutes | Resumes everything |

It looks for something to act on every 30 seconds. If memory stays busy, without being critical, for more than
2 minutes, it looks every 2 minutes.

**What it may pause** (`GUARD_PAUSE`): builds, Docker containers, processes launched by sleeping AI
sessions, abandoned programs, and the apps listed in `GUARD_APPS` while they are not in front.

**What it never touches:** the system, other users' processes, the app in front, terminals, editors,
databases, Macman itself, and anything in `GUARD_NEVER`.

**How it comes back:**

- Everything resumes after 15 minutes at the latest (`GUARD_MAX_MIN`), and the same thing is not paused
  again for 30 minutes.
- Each pause is written down before it happens, with the process start time, so a reused process id is
  never touched. If it cannot be written down, nothing is paused.
- `mac-care resume`, the button in the app, or turning the guard off resumes everything.

**Disk reserve** (`RESERVE_GB`): keeps a file that is deleted at once when the disk is critical, so that
swap has room. With local Time Machine snapshots, macOS may take longer to give the space back.

**Emergency cleanup** (`EMERGENCY_CLEAN=1`): clears caches when the disk is critical, at most every 6
hours.
