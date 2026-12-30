#!/bin/bash
# Installs mac-care for the current user: terminal command, Claude Code skill, background watcher.
set -e
ROOT="$(cd "$(dirname "$0")" && pwd)"
chmod +x "$ROOT"/bin/*

mkdir -p "$HOME/.local/bin"
ln -sfn "$ROOT/bin/mac-care" "$HOME/.local/bin/mac-care"
echo "comando:   ~/.local/bin/mac-care -> $ROOT/bin/mac-care"

# skill in every Claude account (~/.claude and ~/.claude-<name>)
for cfg in "$HOME/.claude" "$HOME"/.claude-*; do
  [ -d "$cfg/projects" ] || continue
  mkdir -p "$cfg/skills"
  if [ -e "$cfg/skills/mac-care" ] && [ ! -L "$cfg/skills/mac-care" ]; then
    echo "$cfg/skills/mac-care existe y no es un enlace: revísalo a mano"; continue
  fi
  ln -sfn "$ROOT/skill" "$cfg/skills/mac-care"
  echo "skill:     $cfg/skills/mac-care -> $ROOT/skill"
done

"$ROOT/bin/mac-care" watch-install
command -v claude >/dev/null && "$ROOT/bin/mac-care" mcp-install
