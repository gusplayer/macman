# CLAUDE.md

Guidance for AI coding agents working on this repository. People should start with
[README.md](README.md) and [CONTRIBUTING.md](CONTRIBUTING.md); **the rules in CONTRIBUTING.md apply to
you too**.

Macman takes care of a developer's Mac. "Macman" is only the visible name: the bundle identifier, the
`MacCare` binary, the data folder, the command and the skill still say `mac-care`, because macOS
permissions and saved data depend on them.

## Map

- `bin/`: the engine. Bash 3.2 plus Python (standard library only). `lib.sh` holds the shared shell
  code and `agents.py` the shared Python code.
- `app/`: the SwiftUI app. `Sources/` is the main app, `Dictation/` a separate helper app, and
  `Shared/` is compiled into both.
- `bin/mcp_server.py`: the MCP server. `skill/SKILL.md`: the Claude Code skill.
- `launchd/`, `extension/`, `tools/`, `tests/`: the watchman's agent, the browser extension, release
  scripts and tests.

Details are in [docs/architecture.md](docs/architecture.md).

## Commands

```bash
tests/run.sh          # engine tests, always
tests/app/run.sh      # Swift tests, when app/ changes
tests/app/smoke.sh    # opens the app built with app/build.sh --no-install, in isolation
app/build.sh --dev    # build and install the app, using the engine in this folder
bash -n bin/*.sh      # quick syntax check
```

## Easy to break

- The app talks to `snapshot.py serve`, a long-lived process with one JSON object per line. Orders that
  change something are never retried. Reopen the app after changing Python code.
- `mcp_server.py` must not write anything to stdout except responses.
- Run Python with `-I`, and never write `__pycache__` inside the signed app.
- Never assign `ignoresMouseEvents` on the island's window, not even to `false`: macOS then stops
  letting clicks through its transparent areas.
- No endless SwiftUI animations (`repeatForever`, a repeating `symbolEffect`): they redraw the whole window on every
  frame and use a whole CPU core. Use `EndlessView` in `Loading.swift`. A test checks it.
- Content is solid (`.surface()`) and only what floats over it is glass (`.floatingGlass(in:)`), both from `DS.swift`. Never
  glass on glass. The island is black on purpose. A test checks it.
- Microphone and Accessibility belong to the dictation helper, never to the main app. Child processes
  inherit permissions, and the assistant is a child process.
- The dictation helper presses Return only in `TextInserter.deliver`, after a button that showed the
  text and after checking the tab.
- Find the main window with `MainWindow`; its title changes with the section.
- Take levels (ok, busy, danger) from `Health.*Level` or `sysinfo.levels`, not from new thresholds.
- When you add an island setting, add it to `IslandPrefs.json`, `IslandPrefs.applying` and `ISLAND` in
  `mcp_server.py`. A test compares them.
