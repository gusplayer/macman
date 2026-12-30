# MCP server

`bin/mcp_server.py` lets any MCP client ask about this Mac: "why is it slow?", "which sessions are
idle?", "what happened before the last reboot?". It speaks JSON-RPC over stdio and has no dependencies.

## Set up

**Claude Code**, in every account:

```bash
mac-care mcp-install
```

**Claude Desktop** (`claude_desktop_config.json`):

```json
{
  "mcpServers": {
    "mac-care": {
      "command": "/usr/bin/python3",
      "args": ["-I", "/path/to/macman/bin/mcp_server.py"]
    }
  }
}
```

**Codex** (`~/.codex/config.toml`):

```toml
[mcp_servers.mac-care]
command = "/usr/bin/python3"
args = ["-I", "/path/to/macman/bin/mcp_server.py"]
```

## Tools

| Tool | What it returns |
|---|---|
| `mac_health` | Memory, swap, disk, CPU, uptime, battery, and a level for each |
| `top_apps` | Memory and CPU grouped by app |
| `mac_specs` | Model, chip, RAM, displays, battery health. No serial numbers |
| `active_time` | Your time at the Mac: today's stretches, and hours, first and last use per day |
| `metrics_history` | Samples from the last hours, to explain a past slowdown |
| `recent_alerts` | Last lines of the watchman's log |
| `crash_history` | Reboots, reset reports and the last panic |
| `recommendations` | Ranked advice |
| `process_info` | One process: command, folder, children, which AI session launched it |
| `list_agents` | Live AI sessions, orphans and recent spend |
| `ai_usage` | Spend by day, account, project and model |
| `plan_limits` | Real plan usage per account |
| `disk_space` | Disk use by category |
| `disk_report` | What can be cleaned and what needs review (about 1 min) |
| `explore_projects`, `explore_worktrees` | Repos and git worktrees |
| `explore_databases`, `explore_docker` | Local databases; Docker containers, volumes and images |
| `explore_ports` | Open ports, with their process, project and session |
| `security_audit` | Security findings, without secret values |
| `smart_care_report` | The last weekly report |
| `stop_process` | **Action.** Asks one of your processes to quit |
| `pause_process` | **Action.** Freezes what the memory guard is allowed to touch; it resumes by itself |
| `resume_process` | **Action.** Resumes everything that is paused |
| `clean_regenerable` | **Action.** Deletes files that rebuild themselves |

With `--app`, the server adds `island_settings`, `propose_island` and `propose_sessions` for the app's
own assistant. They change nothing: the app shows the proposal with a button.

## Two-step actions

Many people run agents with permission prompts turned off, so the server does not rely on the client to
ask.

1. The first call only describes what would happen and returns a `confirm_token`.
2. The second call must send that token with `confirm: true` (or `dry_run: false`).

The token works once, expires in 10 minutes and is tied to that exact process or those categories.
`stop_process` also refuses system processes, other users' processes and live Claude Code sessions.

## Try it by hand

```bash
printf '%s\n' \
  '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}' \
  '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"mac_health","arguments":{}}}' \
  | /usr/bin/python3 -I bin/mcp_server.py
```

A tool that fails returns a result with `isError: true` instead of stopping the server.

What a tool returns goes to your AI provider. See [Privacy](privacy.md).
