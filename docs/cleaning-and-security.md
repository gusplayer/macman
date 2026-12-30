# Cleaning, explorers and security

## Safe cleanup

`mac-care clean` only touches what its own tool rebuilds. `--dry-run` shows the list first.

| Category | What it includes | What happens |
|---|---|---|
| `caches` | `~/Library/Caches`, except Playwright's; the Claude app's cache | Deleted |
| `xcode` | DerivedData, iOS DeviceSupport, unavailable simulators | Deleted |
| `pkg` | npm, pnpm, yarn, bun, Gradle and Homebrew caches | Deleted |
| `builds` | `.turbo`; `.next` and Android builds untouched for 7 days | Deleted |
| `installers` | `.dmg`, `.pkg` and unfinished downloads in Downloads, over a day old | **Quarantine** |
| `deps` | `node_modules` and `Pods` untouched for 30 days | **Quarantine** |
| `all-safe` | All of the above except `deps` | |

`installers` needs Full Disk Access; without it, that category is skipped.

The quarantine keeps things for 7 days and can put them back. They still use disk space until they expire
or you purge them.

Databases, Docker volumes, simulators, virtual devices, photos and videos are never cleaned. Macman shows
their size and age so that you can decide.

To protect a folder, add part of its path to `EXCLUDE` in `local.sh`
([settings](architecture.md#settings)).

## Uninstalling apps

`mac-care uninstall "App"` lists what the app left in your Library. It matches the exact bundle
identifier, not part of a name, so removing "Arc" never touches something that merely contains those
letters. Nothing is removed without `--yes`. Parts that need root are printed as commands for you to run.

## Explorers

These never delete anything. They sort things by last use: **active** (under 14 days), **recent** (under
60), **dormant** (this year) and **unused this year**.

- **Projects:** activity is the last commit or checkout. Shows the size that can be rebuilt, uncommitted
  changes, running servers and AI sessions.
- **Worktrees:** AI agents create many. Shows size, use and whether the branch is already merged.
- **Databases:** Homebrew's Postgres, Redis, and databases in Docker. The last write is a file date, so
  Postgres's automatic maintenance also counts.
- **Docker:** containers, volumes and images, including volumes that no container uses.
- **Ports:** which process, project and AI session opened each one, and whether the network can reach it.

## Security audit

`mac-care security` only reads, and never shows secret values.

| Area | What it checks |
|---|---|
| System | SIP, Gatekeeper, FileVault, firewall |
| Launch items | Leftovers whose program is gone; unsigned programs |
| Network | Services listening beyond this Mac, including Docker's ports |
| Secrets | `.env` files committed to git, judged by variable *names*; SSH keys without a passphrase or with open permissions; readable credential files |
| AI agents | Sessions and accounts that skip permissions, hooks, MCP servers with plain-text credentials |

## Checkup and Smart Care

- **Checkup** takes about 10 seconds, only looks, and sorts what to improve by urgency. It says so when a
  check fails.
- **Smart Care** writes a full report every 7 days, during the day and only when memory is fine. It cleans
  by itself only if you turn on `CARE_AUTO_CLEAN`. Running `mac-care care` by hand does clean, unless you
  add `--no-clean`.
