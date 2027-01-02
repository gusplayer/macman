# Changelog

## 1.3.2 (2027-01-02)

- **Notices in one line**: they come as a thin line, stay for less time and always show their ✕. Rest the pointer on one to unfold the whole
  text, or the card to answer it. Two fingers up or to a side put it away.

## 1.3.1 (2027-01-01)

- **Install with one line in Terminal**: it downloads Macman, checks it, puts it in Applications and opens it, without the *Open Anyway* step.
- **A shorter welcome**: two screens instead of four, with everything already chosen. The weekly cleanup stays off until you turn it on.
- Fixed: if you turned off "Open at login" in the welcome, the app turned it on anyway.
- Fixed: with the pointer against the top edge of the screen, the island did not open, and a notice could leave while you were on it.

## 1.3.0 (2027-01-01)

- **It updates itself**: from this version on, the downloaded app looks for a new one once a day and checks its signature
  before installing it. It tells you on the island or with a notification, and in the menu bar. You can turn it off in
  Settings → General. A copy that you build yourself never looks for updates.
- **Fixed: a cleanup preview could delete for real.** `mac-care clean all-safe --dry-run` ignored the flag unless it came first. It now works
  in any position, and a mistyped category deletes nothing.
- The island's cleanup button says "Clean up 1.1 GB": "Free 1.1 GB" read like the space you had left.
- **A calmer island**: closed, it shows one thing at a time (your AI sessions, the pomodoro or what is playing), with anything else in
  small capsules beside it. A gauge only appears when something is wrong. The old view is in Settings → Island → When closed, show.
- **Pages in the open island**: sessions, your Mac, your time and what is playing. Swipe with two fingers to turn the page, down to
  open it, up to close it or put a notice away.
- **Read a conversation in the island**: press a session to see the last things said and what it is doing now. The arrow on its right
  takes you to its terminal. It only reads.
- **A little runner made of pixels** in the island while a session works. It stands still if you use Reduce Motion.
- **Simpler notices**: an icon, a title and a line, and you can press anywhere on them.
- **A panel for your other devices**, off by default: turn it on in Settings → Panel to see your AI sessions, limits, the state of the
  Mac and its alerts in a web page you open from your phone through a private network such as Tailscale. It only looks. Settings gives
  you the code for each device and forgets the ones you choose. `mac-care summary` prints exactly what it lets out: no conversations, commands, folders or emails, and projects go under an alias.
- **A calmer home screen**: how your Mac is, with one button; three figures; one list of what to improve; and what is going on.
  Each problem shows once.
- **A cleaner assistant**: only the conversation and the box to type in, with the account and the model in one menu. It says what
  it is looking at while it works, and its answers can be copied. ⌘K opens it ready to type.
- **Notices that say something**: what the session asks, which command wants permission, and what it did when it finished. If
  an error or a usage limit stopped it, the notice is orange and says which, and when it resumes.
- **Notices you do not miss**: a question comes back after 5 minutes and a permission after one, and when you return to the
  Mac you get one summary of what happened.
- **Answer Claude Code from the island**: questions and permissions, with a click. Off by default, one switch per account in
  Settings → Island. You always see the whole command, and what cannot be shown whole cannot be allowed.
- **Keyboard**: turn on a shortcut to open the island or go to the session that waits. Off by default.
- **AI limits**: the account that can stop you, when it runs out and how many sessions depend on it, plus a notice when it has
  room again.
- **Warned before you run out**: if at your pace the 5-hour window ends within an hour, or the weekly one within a day, you are told
  when, and which other account has room. Before, it could tell you once it was already over.
- **Fewer interruptions**: during a pomodoro or a call the island keeps what can wait and sums it up at the end.
- **A complete pomodoro**: your own times, today's count, voice, and it survives restarting the app.
- **In a call**: the island hides what your sessions wrote and mutes the microphone for the whole Mac with one button.
- **Settings → Island** in the order they matter.
- Fixed: a task with a question in the middle, or one that left a command running, did not say when it finished; notices stayed
  too long and did not show over a full-screen app.
- **Your time in the island**: a page with today's hours and the last days by the hour, with your breaks, and after about
  three months a square per day, like GitHub's.
- **True black**: in dark mode the app is as black as the island.

## 1.2.0 (2026-12-30)

- **Liquid Glass style**: solid cards with rounder corners, capsule buttons, and glass only on what floats, such as the
  assistant's text field. On macOS 14 and 15 it uses the older translucent material.
- **A clearer pomodoro**: a progress bar, the time it ends and how many are left until the long break. While the island is
  closed, a cup marks a break and ▶ means that the next one waits for you.

## 1.1.0 (2026-12-30)

First version you can download. It is not notarized by Apple yet: see [how to open it](README.md#install).

- **Much lighter**: AI sessions used a whole CPU core while it was on screen and now uses 2 to 4 % of one. Space, Protection
  and My Mac show their last reading at once, and alerts reach the app as soon as the watchman writes them.
- The watchman asks for plan limits only for accounts used since the last reading, and every 3 hours for the rest. While a
  memory warning lasts, the guard looks for something to slow down every 2 minutes instead of every 30 seconds.
- **Your time at the Mac**: today and the last days, in My Mac, the island, `mac-care time` and MCP. It counts keyboard,
  mouse and trackpad, not what agents do alone, and stays on your Mac.
- **Pomodoro in the island**: a work timer with breaks, visible while the island is closed.
- **What is playing, in the island**: song or video with its controls, and a panel under the island with the
  song or the YouTube video, in three sizes.
- **Sessions outside Warp**: Claude Code panels in VS Code and Cursor, and the exact tab in Terminal and iTerm.
- **Copy diagnostics** in Settings → General, to report a problem. Nothing is sent.
- MCP: `pause_process` and `resume_process`, limited to what the memory guard may touch.
- Fixed: the quarantine never showed in Space, the number of performance and efficiency cores, and messages
  of resumed sessions counted twice in the AI spend.
- **English and Spanish**: the app, notifications, spoken orders and `mac-care` follow the Mac's language,
  or the one picked in Settings → General → Language.

## 1.0.0 (first public version)

The project was built in private between October and December 2026. This is what the first public
version includes.

- **AI sessions**: live Claude Code and Codex sessions with their state, memory, CPU, tokens,
  API-equivalent cost and context, plus processes left behind by closed sessions.
- **Accounts and limits**: real plan usage per account, for several Claude accounts and Codex.
- **Watchman**: warnings for memory pressure, low disk, runaway processes and reboots after a freeze,
  with quiet hours and one alert per topic.
- **Memory guard** (off by default): pauses what you allow when memory is critical and resumes it by
  itself. Includes an optional emergency disk reserve.
- **Space and cleanup**: disk use by kind, safe cleanup with preview, 7-day quarantine and an app
  uninstaller.
- **Explorers**: projects, git worktrees, local databases, Docker and open ports.
- **Security audit**: read-only, and never shows secret values.
- **Checkup and Smart Care**: a 10-second scan of what to improve, and a weekly report.
- **Island**: gauges, sessions and tools around the notch, with profiles for coding, meetings and
  battery.
- **Dictation and spoken orders**: transcribed on the Mac. Anything that closes, deletes or shuts down
  needs a click.
- **Assistant**: uses your own Claude Code or Codex login.
- **MCP server**: 22 tools, two of them actions that need a confirmation token.
- **Tab-sleeping extension** for Chromium browsers.
