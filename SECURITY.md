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
and delete files that rebuild themselves.

## What protects you

| Risk | Protection |
|---|---|
| Deleting the wrong thing | `safe_rm` only accepts absolute paths at least three levels inside your home folder, or inside Homebrew, plus Gradle's cache. It rejects `..` and respects your exclusions |
| An AI model confirming its own action | MCP actions return a one-time `confirm_token`, tied to that exact action, that expires in 10 minutes. The app's assistant is not allowed to use those tools at all |
| Commands hidden in a folder or process name | Outside text is passed as arguments and never becomes shell code |
| Hostile repositories | Unattended `git` calls turn off hooks and `fsmonitor` |
| Credentials in tool results | Values that look like credentials are masked before an MCP tool returns them. The security audit reports names, never values |
| Microphone and Accessibility access | Only the separate dictation helper asks for them, so the assistant and the engine never inherit them |
| Tampered updates | Sparkle checks an EdDSA signature. Bundled Python and Sparkle are pinned by SHA-256 |

The masking is based on patterns and can miss an unusual secret.

## Known limits

- Builds are not notarized yet. Build from source, or check who signed a binary before you open it.
- If you run agents with `--dangerously-skip-permissions`, the two-step token slows a model down but
  cannot prove that a person agreed.
