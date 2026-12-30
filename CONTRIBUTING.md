# Contributing

Issues and pull requests are welcome. For a large change, open an issue first so we can agree on the
approach.

## Set up

```bash
git clone https://github.com/gusplayer/macman.git
cd macman
tests/run.sh             # engine: shell syntax and Python unit tests
tools/fetch-sparkle.sh   # needed once, before the Swift tests
tests/app/run.sh         # app: compiles and runs the Swift tests
app/build.sh --no-install && tests/app/smoke.sh   # opens the built app in isolation for a few seconds
app/build.sh --dev       # the app runs the engine straight from this folder
```

The engine tests run in an empty, throw-away `HOME` and never read your real data. There is no Xcode
project: `app/build.sh` calls `swiftc`. Editors may report "Cannot find type" because they analyse
files one by one; what counts is what `swiftc` says.

After changing Python code, quit and reopen the app: it keeps one engine process alive. After changing
the MCP server, start a new agent session. After changing `launchd/`, run `mac-care watch-install`.

[docs/architecture.md](docs/architecture.md) explains how the parts fit together.

## Rules

These protect people's data, so please keep them.

1. **Two levels of deletion, never mixed.** `clean.sh` only deletes what its own tool rebuilds.
   Anything a person might miss goes to the quarantine. Data (databases, volumes, virtual devices,
   photos) is never part of `clean.sh`.
2. **Every deletion goes through `safe_rm`**, which only accepts deep absolute paths and respects
   `EXCLUDE`. New categories need a `--dry-run`.
3. **The watchman never closes or kills anything.** Only reversible actions are allowed, only on what
   the user permitted, and they must undo themselves.
4. **The watchman stays cheap.** Its 10-second loop uses `sysctl`, `df` and `vm_stat`. No `du`, no
   `top -l`. Measure its CPU after changing it.
5. **No outside text inside shell code.** Names of processes, folders or repos and anything a model
   wrote are passed as arguments, never pasted into a script. In Python use `agents.log()` and
   `agents.notify()`.
6. **New MCP tools are read-only.** An action needs two steps in the server itself (`confirm` or
   `dry_run`, plus the `confirm_token` from step one).
7. **No `sudo`.** If something needs root, show the user the command.

## Style

- Code and comments in English. In the interface use plain words, no jargon on buttons, and keep
  technical detail one step away.
- The interface is in Spanish and English. The Spanish text in the code is the key, so a new text needs both:
  - **App:** `Text("…")` and other SwiftUI literals as they are, any other string as `L("…")`. The English goes
    in `app/Resources/en.lproj/Localizable.strings`.
  - **Python:** `T("…") % data`, never an f-string inside. The English goes in `bin/lang/en.json`.
  - **Shell:** `T "español" "english"`.
  - Values the code compares (`"trabajando"`, a finding's category) stay in Spanish and are translated where
    they are shown. The tests fail if a translation is missing, left over, or takes different data.
- Shell scripts run on the bash 3.2 that ships with macOS (no associative arrays).
- Python uses only the standard library. It runs on the bundled 3.12 and must also run on the system's
  3.9, which the tests use.
- In shell use `"$MC_PYTHON"`, in Swift `Paths.python` and `Paths.root`. Do not assume that code lives
  in `~/Dev`: use `agents.dev_roots()` or `"${DEV_ROOTS[@]}"`.

## Pull requests

- Run both test suites. Add a test for each bug you fix.
- Use [conventional commits](https://www.conventionalcommits.org): `feat(app): …`, `fix(engine): …`.
- Add a line to [CHANGELOG.md](CHANGELOG.md) when users will notice the change.
- Remove personal paths, account names and project names from logs and screenshots.

An English interface is one of the most useful contributions right now: see the
[roadmap](docs/roadmap.md).
