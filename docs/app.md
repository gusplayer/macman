# Island, dictation and assistant

The app follows your Mac's language: Spanish if that comes first, English otherwise. To choose, go to
Settings → General → Language; Macman changes when it opens again.

## Island

An optional black bar at the top of the screen (Settings → Island). On a Mac with a notch it uses the space
at both sides of it; on other displays it is a small pill.

| State | When | What it shows |
|---|---|---|
| Closed | Always, or only when something happens | Up to three gauges on each side |
| Notice | A session needs you or finished, or the Mac has a warning | What happened, and a button |
| Open | You hover or click | Gauges, sessions, tools and the most useful next step |
| Dictating | While you speak | The words as they are recognized |

- Gauges, tools, order and faces can be changed, by dragging or by asking the assistant.
- Profiles (normal, coding, meeting, battery) each remember their own settings.
- **Pomodoro**: a work timer with breaks (25 + 5, 50 + 10 or 15 + 3 minutes, and a longer break every four). The closed
  island shows the minutes left. Breaks start by themselves; the next stretch of work waits for a click. It ends if you quit Macman.
- While something plays (Spotify, a YouTube tab, most players), it shows the cover, and when open the title
  and controls. Turn it off in Settings → Island → What is playing. It relies on a private macOS interface, so a
  future version of macOS may stop it from working.
- A button on that card keeps the song in view under the island, in three sizes: cover, artist, album,
  controls and a progress bar you can drag. The moving bars are decoration; Macman does not listen to the sound.
- With a YouTube video in Safari or a Chromium browser, the same button moves the video there, and another
  sends it back to its tab. macOS asks once for permission to control the browser. It is YouTube's embedded
  player, signed out: there may be ads, and some videos do not allow it.
- Clicking a session goes to its exact tab in Warp, Terminal and iTerm, and to the project's window in VS Code, Cursor,
  Windsurf and VSCodium. macOS asks once before Macman can control Terminal or iTerm. Anywhere else it brings the app to the front.
- Sessions in Claude Code's own panel inside VS Code or Cursor are listed too.
- Closing an app, restarting and shutting down need a second click.
- The island never takes keyboard focus.

## Dictation

Hold **fn**, speak and let go: the text appears where the cursor is. Press twice to keep your hands free.

- Speech is transcribed on the Mac and the audio is not saved. The network is only used to download the
  language model, when you press the button.
- Dictating never presses Return, and removes line breaks, so nothing is sent or run by itself.
- It does not type into password fields, or if you switched apps while speaking. It offers to copy the
  text instead.

**To set it up** (Settings → Dictation):

1. Give Microphone and Accessibility permission to **Macman Dictado**.
2. Download the language model.
3. To use fn, set *System Settings → Keyboard → Press 🌐 key to* to **Do Nothing**.

If another dictation app already uses fn, choose a different key.

### Spoken orders

Hold **right ⌥** and say what you want, in the language chosen for dictation (English or Spanish): keep the Mac awake, change profile, go to a session,
scan the Mac. Known orders are understood on the Mac. Anything else goes to your assistant as text, unless
AI features are off.

- Voice alone never closes, deletes or shuts down. A button appears, and saying "yes" does not press it.
- "Tell *project* to run the tests" writes a task in that Claude session. You see the text first, and it is
  sent only when you press the button and the right tab is in front. It never writes in a session that is
  waiting for an approval.

### Why there is a separate helper

On macOS, child processes inherit permissions. If Macman had the microphone, so would the `claude` process
behind the assistant. Only the helper has those permissions. It runs from its own copy in the data folder,
and talks to the app through a local socket that checks code signatures.

## Assistant

Press ⌘K on any screen. It runs the `claude` or `codex` command already on your Mac, with your login.

- It only gets Macman's MCP tools: no shell and no file editing.
- It cannot use the MCP tools that change something, such as `stop_process` or `clean_regenerable`. It proposes, and you press the button.
- It does not load your `CLAUDE.md`, hooks or other MCP servers.
- It counts towards your plan, like any other use of Claude Code or Codex.
