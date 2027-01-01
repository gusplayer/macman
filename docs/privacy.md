# Privacy

Macman has no server, no account and no telemetry. What it learns stays in
`~/Library/Application Support/mac-care/` and `~/Library/Logs/mac-care.log`.

## What it reads

- Running processes: their command lines and two Claude Code environment variables.
- Claude Code and Codex transcripts, for token counts, dates and models.
- The end of an open Claude Code session's transcript, to show in the island what it asks or did, and the conversation if you press the session. That text is only shown there: it is
  not saved, logged, sent or put in Notification Center. You can turn it off in Settings → Island.
- If you turn on answering from the island: the question or permission request that Claude Code passes to its hook. It is not saved or sent.
- Which app has the microphone open and whether a camera is on, to stay quiet during calls. macOS tells it; Macman does not listen or look.
- Account details from the Claude and Codex logins: email, organization and plan.
- Names, sizes and dates in your code folders, databases and Docker.
- When the keyboard, mouse or trackpad was last used, to measure your time at the Mac: start and end times, never
  what you typed or in which app. The first time it also reads the days macOS still has in its own log.
- The title, artist and cover of what is playing, for the island. They are not saved or sent.
- `.env` files, for the **names** of variables. Values are not kept or shown.

## What leaves your Mac

| Connection | When | What is sent |
|---|---|---|
| Your AI provider, through `claude` or `codex` | You use the assistant, or an agent calls an MCP tool | Your question and the results of the tools it uses: names of processes, projects and accounts, sizes, command lines, log lines |
| Your AI provider | Plan limits are refreshed: when you ask, in the background if allowed, and in the weekly Smart Care | One minimal request per account |
| Company websites | An account shows its organization's logo | A request for the icon. You can turn it off in Settings → General |
| GitHub, for updates | Once a day, only in the downloaded app. You can turn it off in Settings → General | A normal web request to a static file, and the download when there is a new version |
| YouTube | You put a video under the island | What its embedded player sends. No cookies are kept |
| Apple | You download a dictation language | Handled by macOS |
| Your own devices | You turn on the panel (Settings → Panel, or `mac-care panel on`) and pair them | The summary that `mac-care summary` prints: health, limits, spend, sessions and alerts. No conversations, commands, folders or emails; projects and accounts under an alias unless you choose their names |

Building from source also downloads Python and Sparkle from GitHub.

Values that look like credentials are masked before a tool returns them. The masking is based on patterns
and can miss an unusual secret, so think twice before using the assistant on a Mac whose process or project
names are confidential.

## Turning things off

- Quiet during calls, the text in notices and answering Claude Code: Settings → Island.
- The panel: Settings → Panel, or `mac-care panel off`. It is off unless you turned it on.
- AI features can be turned off in the app's settings.
- Measuring your time: Settings → General → Measure your time at the Mac. What was recorded is in the `activity` folder.
- `LIMIT_PROBES=0` stops the watchman's background plan checks. The app sets it to 1 unless AI features are
  off. Smart Care still asks once per run, for the accounts where `claude` or `codex` is signed in.
- `mac-care uninstall-self --yes` removes everything, including the data.
