# AI sessions and spend

`mac-care agents`, `usage` and `limits`, and the matching screens in the app. Everything comes from
files and processes on your Mac, except plan limits.

## What each session shows

| Field | Meaning |
|---|---|
| Account | `personal` for `~/.claude`, or the suffix of `~/.claude-<name>` |
| Project | The repository. Worktrees and subfolders count towards their repo |
| State | Working, waiting for you, or idle, as Claude Code itself reports it. For Codex and older versions it is estimated from recent activity |
| RAM and CPU | The session, plus everything it launched: MCP servers, dev servers, shells, browsers |
| Tokens and cost | Totals of the session, including its subagents |
| Context | Input tokens of the last message, which are read again on every turn |

It also lists **processes left behind by closed sessions**.

## How a process is linked to a session

Claude Code sets `CLAUDE_CODE_SESSION_ID` and `CLAUDE_CONFIG_DIR` in the environment of everything it
launches. They survive when the parent process ends, which is how orphaned dev servers are found.

For a `claude` process itself, Macman tries in this order:

1. `<config>/sessions/<pid>.json`, if its start time matches the process.
2. The session id of its children, if that transcript exists.
3. The newest transcript of that project written after the process started. This covers `/clear` and
   `--resume`, which start a new transcript.

These formats are internal to Claude Code and undocumented. An unexpected value is treated as "unknown",
never guessed.

## Tokens and cost

- Tokens come from `message.usage` in the transcripts. Claude Code writes one line per content block with
  the same `message.id`, so each id is counted once.
- Codex tokens come from `token_count` events in `~/.codex/sessions`. Codex has no price, only tokens.
- Transcripts can take gigabytes, so totals are cached per hour and model. Only files that changed are
  read again. If you change what is read, raise `CACHE_VERSION`.

**Cost is what the same tokens would cost on the API**, using [`pricing.json`](../pricing.json). With a
subscription it is not your bill; it is useful to compare sessions, projects and accounts. A new model
missing from the file uses the newest price of its family and is listed in `estimated_models`. An unknown
family counts as $0 and is listed in `unpriced_models`.

## Plan limits

Claude Code does not store how much of the plan is left. It arrives with each response, so to read it
Macman sends **one minimal request per account** to the smallest model. The result is cached for 15
minutes.

The watchman repeats this in the background only with `LIMIT_PROBES=1`, and never while memory or disk are
critical. It asks only for accounts used since their last reading, and every 3 hours for the rest. An account
whose 5-hour window is close to running out is read every 10 minutes instead of every 30. The
setting is off in `config.sh`; the app turns it on unless you turn AI features off. Smart Care also asks once per run if the saved data is over an hour old, whatever that setting says.

The forecast uses the recent pace: the last 40 to 60 minutes for the 5-hour window, and a whole day for the weekly
one, so that a few busy hours are not taken for the whole week.

For Codex, each `~/.codex` or `~/.codex-<name>` folder is an account. Its limits come with a minimal
`codex exec` request. `codex login status` is not enough: it says "Logged in" even with an expired token.

## Known limits

- Cursor and Gemini are not detected.
- A session with no messages yet shows 0 tokens.
