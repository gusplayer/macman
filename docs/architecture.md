# Architecture

```
 SwiftUI app ──JSON lines──▶ snapshot.py serve ─┐
 mac-care (terminal) ───────────────────────────┼──▶ engine: bin/*.py, bin/*.sh ──▶ macOS
 Claude Code, Codex… ──MCP──▶ mcp_server.py ────┘
 launchd ──▶ monitor.sh (the watchman) ──alerts.jsonl──▶ app notifications
```

One engine serves the app, the terminal, the MCP server and the watchman, so they all report the same
numbers.

## Folders

| Path | Contents |
|---|---|
| `bin/` | The engine: bash 3.2 and Python with the standard library only |
| `app/Sources/` | The SwiftUI app: window, menu bar, island, assistant |
| `app/Dictation/` | The dictation helper, a separate app with its own permissions |
| `app/Media/` | Reads what is playing, in a small process of its own |
| `app/Shared/` | Messages between the two, compiled into both |
| `launchd/` | Templates for the watchman's agent and the optional panel's |
| `skill/` | The `/mac-care` skill for Claude Code |
| `extension/` | Tab-sleeping extension for Chromium browsers |
| `site/` | Landing page |
| `tests/` | Engine tests; `tests/app/` holds the Swift ones |
| `tools/` | Downloads of pinned dependencies, and the release script |

## The engine

| File | Role |
|---|---|
| `mac-care` | The terminal command |
| `lib.sh` | Shared shell functions: `safe_rm`, `quarantine_mv`, `alert_step`, `app_groups` |
| `agents.py` | AI sessions, tokens, cost, plan limits; also settings and code folders |
| `sysinfo.py`, `procmem.py` | Memory, swap, CPU and levels; memory of each process |
| `advice.py`, `checkup.py`, `care.py` | Recommendations, the quick scan, the weekly Smart Care |
| `explore.py`, `space.py`, `machine.py`, `security.py` | Inventories, disk use, specs, security audit |
| `clean.sh`, `quarantine.py`, `uninstall-app.sh` | Everything that deletes or moves files |
| `monitor.sh`, `watch.sh`, `guard.py` | The watchman, its slow checks and the memory guard |
| `snapshot.py`, `mcp_server.py` | Protocols for the app and for AI agents |
| `summary.py`, `panel.py` | What may leave the Mac, and the optional read-only panel that shows it |

## The app and the engine

The app keeps one `snapshot.py serve` process open and exchanges one JSON object per line. It asks for
`fast` data (health and apps) every 5 seconds and `full` data (sessions, spend, advice, history) every
60 seconds while its window is in front, and every 30 seconds and 5 minutes otherwise. If the process
hangs, the app restarts it. Reads can be retried; orders that change something never are.

The island does not use the engine for its gauges. `LiveStats.swift` reads them in the app's own
process, which takes about 0.1 ms of CPU per reading.

The built app is self-contained. It carries the engine and one Python 3.12 per architecture, so it does
not need this repository or Apple's command line tools. From the source folder, scripts use the Python
in `vendor/` if it was downloaded, and the system's `/usr/bin/python3` otherwise.

## Settings

Three files are read in this order, and the last one wins:

1. `config.sh` in the repository: every setting, with its default and a comment.
2. `settings.sh` in the data folder: written by the app.
3. `local.sh` in the data folder: yours. For example:

```bash
# ~/Library/Application Support/mac-care/local.sh
DEV_ROOT="$HOME/work"                     # where your code lives; empty means detect it
EXCLUDE+=("/work/important-repo/")        # never touched by cleanup
QUIET_HOURS="22-8"                        # only critical alerts at night
```

After editing `local.sh`, run `mac-care watch-install` so the watchman picks it up.

## Data

Everything is in `~/Library/Application Support/mac-care/`:

| File or folder | Contents |
|---|---|
| `metrics/YYYY-MM-DD.csv` | One sample per minute, kept for 14 days |
| `activity/` | When you were at the Mac, as start and end times. Kept until you delete it |
| `alerts.jsonl` | Alerts, with the state of the Mac at that moment |
| `usage-cache.json` | Token totals per hour and model, taken from transcripts |
| `limits.json` | Last known plan limits |
| `reports/` | Smart Care reports |
| `quarantine/` | Files moved instead of deleted |
| `paused.json` | What the guard has paused right now |
| `panel/` | Aliases and paired devices, if you use the panel. Only a hash of each device's key |

The log is `~/Library/Logs/mac-care.log`.
