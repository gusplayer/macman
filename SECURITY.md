# Security

## Reporting a vulnerability

Please report it privately with
[GitHub's security advisories](https://github.com/gusplayer/macman/security/advisories/new), not in a
public issue. Include the steps to reproduce it and what an attacker would gain. Never include real
credentials.

Only the latest version on `main` gets fixes.

## What Macman can do

It runs with your user's permissions and never uses `sudo`. It reads the process list, AI session
transcripts, project folders and configuration files. After you confirm, it can stop your processes
and delete files that rebuild themselves. If you turn on answering from the island, it adds one hook to Claude Code's `settings.json`,
with a backup beside it.

## What protects you

| Risk | Protection |
|---|---|
| Deleting the wrong thing | `safe_rm` only accepts absolute paths at least three levels inside your home folder, or inside Homebrew, plus Gradle's cache. It rejects `..` and respects your exclusions |
| An AI model confirming its own action | MCP actions return a one-time `confirm_token`, tied to that exact action, that expires in 10 minutes. The app's assistant is not allowed to use those tools at all |
| Commands hidden in a folder or process name | Outside text is passed as arguments and never becomes shell code |
| Approving something you did not read | Answering Claude Code from the island is off by default. A click approves one request, once, and only if the whole command is visible and has no hidden or lookalike characters. The voice, the assistant and MCP cannot approve anything |
| Another program answering Claude Code | The hook and the app check each other's code signature over a socket only you can open. The app can only say allow, deny or which options, never a different command |
| Hostile repositories | Unattended `git` calls turn off hooks and `fsmonitor` |
| Credentials in tool results | Values that look like credentials are masked before an MCP tool returns them. The security audit reports names, never values |
| Microphone and Accessibility access | Only the separate dictation helper asks for them, so the assistant and the engine never inherit them |
| Somebody else opening the panel | It is off by default, listens on `127.0.0.1` only and has no request that changes anything. Devices pair with a one-time code. Forwarded requests need the identity that Tailscale Serve adds, so Funnel and other tunnels are refused |
| Tampered updates | The list of versions and each download carry an EdDSA signature that Sparkle checks before opening them, so access to this repository or its website is not enough to publish one. Bundled Python and Sparkle are pinned by SHA-256 |

The masking is based on patterns and can miss an unusual secret.

## Known limits

- Builds are not notarized yet. Build from source, or check the SHA-256 of the first download; later versions are checked with the project's key.
- If you run agents with `--dangerously-skip-permissions`, the two-step token slows a model down but
  cannot prove that a person agreed.
