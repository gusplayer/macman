# Macman

**A free, open-source Mac care tool for developers who run AI coding agents.**
Native macOS app and menu bar, a terminal command, and an MCP server, with an assistant that uses
*your own* Claude or ChatGPT login. Everything runs on your Mac.

> **Status:** early. The app, the spoken commands and the terminal output are in **English and Spanish**:
> they follow your Mac's language unless you pick one in Settings. The download is
> not notarized by Apple yet, so macOS asks you to allow it. Internally it is still called `mac-care` (command, data folder, MCP server).

![The island, open under the notch: four Claude Code sessions with what each one is doing, one of them waiting for you, and four quick tools](site/open.png)

## Why

General-purpose cleaners know how to clear Spotify's cache. They do not know that you have 97 test
databases left behind by agent worktrees, a 22 GB `Docker.raw`, a Tailwind watcher burning three
cores in `poll` mode, or nine Claude Code sessions holding 7 GB of RAM.

Macman does, and it warns you **before** the Mac freezes. It started as a fix for a real problem: a
nearly full disk plus memory pressure made one Mac reboot itself 10 times in two weeks
([what was happening](docs/monitoring.md#why-a-mac-reboots-itself)).

## What it does

| Area | What you get |
|---|---|
| **AI sessions** | Every Claude Code and Codex session live: working, waiting or asleep, RAM and CPU of the session *and everything it launched*, tokens, API-equivalent cost, context size, and processes left running by closed sessions |
| **Accounts and limits** | Real plan usage per account (5-hour and weekly windows, reset times), several Claude accounts and Codex side by side |
| **Watchman** | A background agent that warns about memory pressure, low disk, runaway processes and reboots after a freeze. An optional guard pauses builds or containers when memory is critical and resumes them by itself |
| **Space** | What uses the disk by kind, and how to free each part. Safe cleanup only touches files that rebuild themselves; installers and dependencies go to a 7-day quarantine |
| **Projects and data** | Repos, git worktrees, local databases, Docker and open ports, sorted by when you last used them |
| **Protection** | macOS protections, broken or unsigned launch items, ports open to the network, `.env` files committed to git, SSH keys, MCP servers with plain-text credentials |
| **Island** | An optional bar around the notch with your AI sessions, a pomodoro, what is playing, quick tools, and a gauge when something is wrong. If you turn it on, answer Claude Code's questions and permissions from there |
| **Dictation** | Hold a key and speak: the text appears where the cursor is. Transcribed on the Mac |
| **Assistant** | Ask "why is my Mac slow?" on any screen. It answers with real data through the MCP tools, using the `claude` or `codex` login you already have. No API keys |
| **Panel** | Optional and off: Settings → Panel, or `mac-care panel on`, shows your sessions, limits and the state of the Mac on your phone, through your own private network. It only looks |
| **MCP server** | 22 tools so any agent can query the Mac: health, sessions, spend, disk, security, history |

### Answer Claude Code without leaving what you are doing

Off until you turn it on, one account at a time. You see the whole command, and a click allows it once.

![A card in the island: the session "New landing" asks for permission to run a command, with the buttons Go, Deny and Allow once](site/permission.png)

## Requirements

- macOS 14 or later, Apple Silicon or Intel.
- To build the app or use the command line version, not for the download: Apple's command line tools
  (`xcode-select --install`). Building the app also downloads Python and Sparkle, both pinned and
  checked against a SHA-256.
- For the assistant and the AI session features: [Claude Code](https://claude.com/claude-code) or
  [Codex](https://github.com/openai/codex), signed in. Everything else works without them.

## Install

**One line in Terminal:** it downloads the newest version, checks its SHA-256, puts Macman in Applications and opens it.

```bash
curl -fsSL https://gusplayer.github.io/macman/install.sh | bash
```

[Read the script](site/install.sh) first if you like. It does not use `sudo`, and running it again replaces an older copy.

**Download:** or get the newest `Macman-….dmg` from [Releases](https://github.com/gusplayer/macman/releases), open it and drag
Macman to Applications.

This version is not signed with an Apple Developer ID, so macOS blocks a copy downloaded with the browser the first time:

1. Open Macman and close the warning.
2. Go to System Settings → Privacy & Security, scroll down and click **Open Anyway**.

Only do this for a copy downloaded from this repository. Its SHA-256 is next to the download, and you can always
build it yourself instead.

From 1.3.0 on, the downloaded app updates itself: it looks once a day and only installs a version signed with this project's
key. Until it has an Apple Developer ID, macOS may ask for its permissions again after an update.

**From source:**

```bash
git clone https://github.com/gusplayer/macman.git
cd macman
```

**The app** (builds `Macman.app` and copies it to `~/Applications`):

```bash
app/build.sh
open ~/Applications/Macman.app
```

**The terminal command, Claude Code skill, MCP server and watchman**, without the app:

```bash
./install.sh
mac-care help
```

`install.sh` links `~/.local/bin/mac-care` (make sure that folder is in your `PATH`), links the skill
into each Claude account, registers the MCP server in Claude Code and loads a launchd agent. macOS
will say that "bash can run in the background": that is the watchman.

## First commands

```bash
mac-care top          # live memory, swap, disk, CPU, apps and AI sessions
mac-care agents       # what each AI session costs in RAM, CPU, tokens and money
mac-care checkup      # what to improve on this Mac, most urgent first (~10 s, read-only)
mac-care space        # what uses the disk and how to free it
mac-care clean --dry-run all-safe   # what a safe cleanup would delete
mac-care              # open Claude Code with the /mac-care skill
```

The full list is in [docs/cli.md](docs/cli.md).

## Is it safe?

A tool that can delete files should be explicit about its limits:

- Cleanup and your data are kept apart. `clean` only deletes what the owning tool rebuilds.
  Databases, volumes, photos and projects are reported, never cleaned.
- The watchman never closes or kills anything. The optional guard only does reversible things.
- The assistant inside the app cannot stop processes or delete files. It proposes; you press a button.
- MCP actions need two steps, enforced by the server with a one-time token.
- No telemetry, no account, no server. See [what leaves your Mac](docs/privacy.md).
- It must not be the problem it looks for: under 1 % of one core in the background ([measured](docs/monitoring.md#the-watchman)).

## Uninstall

```bash
mac-care uninstall-self --yes
```

This removes the watchman, the MCP registration, the skill, the logs and all of Macman's data,
**including anything still in the quarantine**. Then delete the app or the source folder.

## Documentation

Start at [docs/](docs/README.md). To change the code, read [CONTRIBUTING.md](CONTRIBUTING.md).
To report a vulnerability, read [SECURITY.md](SECURITY.md).

## License

[MIT](LICENSE). Not affiliated with Apple, MacPaw, Anthropic or OpenAI. CleanMyMac is a trademark of
MacPaw; Mac is a trademark of Apple Inc.
