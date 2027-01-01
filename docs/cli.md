# Command line

`mac-care help` prints this list. The output follows the language of the app: the one you picked in
Settings, or your Mac's. For one command, `MC_LANG=es mac-care …` or `MC_LANG=en`.

## Look

| Command | What it shows |
|---|---|
| `mac-care top [seconds]` | Live memory, swap, disk, CPU, apps and AI sessions |
| `mac-care checkup [--json]` | What to improve, most urgent first (about 10 s) |
| `mac-care advise` | Recommendations from the current state and today's history |
| `mac-care scan [health\|disk]` | Read-only report |
| `mac-care space [--refresh]` | Disk use by category and how to free each one |
| `mac-care mac` | Specs and state of this Mac |
| `mac-care time [--days N] [--json]` | Your time at the Mac, today and the last days. Agents working alone do not count |
| `mac-care security [--all] [--json]` | Security audit |
| `mac-care log` / `metrics [n]` | Recent log lines; last samples, one per minute |

## AI sessions

| Command | What it shows |
|---|---|
| `mac-care agents [--json]` | Live sessions: RAM, CPU, tokens, cost, context, account |
| `mac-care usage [--days N]` | Spend by day, account, project and model |
| `mac-care limits [--refresh]` | Real plan usage per account. Asking for fresh data sends one tiny request per account |

## Developer inventory

| Command | What it shows |
|---|---|
| `mac-care projects` | Repos: last activity, size that can be rebuilt, servers, AI sessions |
| `mac-care worktrees` | Git worktrees: size, use, whether the branch is merged |
| `mac-care dbs` | Local databases: size, last write, whether they look like test data |
| `mac-care docker` | Containers, images and volumes, including orphans |
| `mac-care ports` | Open port, process, project and AI session, and whether the network can reach it |

## Change something

| Command | What it does |
|---|---|
| `mac-care clean [--dry-run] <category>…` | Safe cleanup: `caches`, `xcode`, `pkg`, `builds`, `deps`, `installers` or `all-safe`. **Deletes right away without `--dry-run`** |
| `mac-care quarantine` | Lists what was moved instead of deleted |
| `mac-care quarantine restore <batch>` | Puts a batch back |
| `mac-care quarantine purge [<batch>]` | Deletes one batch for good, or all of them |
| `mac-care uninstall "App" [--yes]` | Lists what an app left behind; `--yes` removes it |
| `mac-care care [--no-clean]` | Runs Smart Care now: safe cleanup and report |
| `mac-care report` | Shows the last Smart Care report |

## Watchman and setup

| Command | What it does |
|---|---|
| `mac-care watch-install` / `watch-remove` | Installs or reloads the watchman; removes it |
| `mac-care watch` | Runs the slow checks once |
| `mac-care guard [candidates]` | State of the memory guard, or what it could pause now |
| `mac-care resume` | Resumes everything the guard paused |
| `mac-care mcp` / `mcp-install` | Runs the MCP server; registers it in every Claude Code account |
| `mac-care uninstall-self --yes` | Removes everything Macman installed, data and quarantine included |

## Other devices

Off until you turn it on, here or in Settings → Panel. The panel only looks: nothing on the Mac can be changed from it.

| Command | What it does |
|---|---|
| `mac-care panel on` / `off` | Starts the panel and gives you a code; stops it for every device |
| `mac-care panel pair` | A code for another device: ten minutes, one use |
| `mac-care panel devices` / `forget <n\|all>` | Who is connected; throws one out, or all of them |
| `mac-care panel names [alias\|real]` | Whether projects and accounts go out under an alias (the default) or with their names |
| `mac-care panel alias [<name> <alias>]` | Lists the aliases, or picks one |
| `mac-care summary` | What the panel lets out, in JSON |

It listens on this Mac only. To open it on your phone, install [Tailscale](https://tailscale.com) on both, run
`tailscale serve --bg 47615` and open the address it gives you.

## Ask

`mac-care` alone opens Claude Code with the `/mac-care` skill. `mac-care "why is it slow?"` does the
same with your question.
