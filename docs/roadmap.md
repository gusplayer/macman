# Roadmap

Rough order of priority. Open an issue if you want to work on something.

## Before a public download

- Developer ID signature and notarization.
- A domain for the update feed, and a full test of an update.
- Screenshots and a short video.
- Automatic tests on GitHub.

## Next

- **English interface.** All text is in Spanish and written directly in the code. It needs to move to a
  string catalog, and spoken orders need an English parser.
- **Accessibility.** VoiceOver labels, and states that do not depend only on color.
- A "copy diagnostics" button, to report problems without telemetry.
- Rotation of logs and saved state.
- Show the watchman under Macman's name in Login Items, instead of "bash" (`SMAppService`).
- A test that opens the real app.
- Read transcripts incrementally, and reuse cached sizes for worktrees.

## Ideas

- Duplicate files and a visual map of disk use.
- An open, readable list of safe cleanup rules per app.
- Detect Gemini and Cursor sessions.
- Install the skill and MCP server as a Claude Code plugin.
