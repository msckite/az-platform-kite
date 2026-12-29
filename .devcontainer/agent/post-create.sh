#!/usr/bin/env bash
# Installs Claude Code, configures git for the agent account and sets the Claude Code permission mode.
# The repository is cloned later by clone.sh, because a private repository needs the sign-in first
set -euo pipefail

# The native install lives in the home directory, so Claude Code can update itself without root
curl -fsSL https://claude.ai/install.sh | bash

# The issue workflow skills
"$HOME/.local/bin/claude" plugin marketplace add msckite/az-platform-kite-agent
"$HOME/.local/bin/claude" plugin install kite-workflow@msckite

git config --global user.name 'msckite-agent'
git config --global user.email '363101761+msckite-agent@users.noreply.github.com'

# The empty value drops every inherited credential helper, so only the agent token is used for GitHub
git config --global --replace-all credential.https://github.com.helper ''
git config --global --add credential.https://github.com.helper '!gh auth git-credential'

settings="$CLAUDE_CONFIG_DIR/settings.json"
if [ ! -f "$settings" ]; then
    printf '{\n  "permissions": {\n    "defaultMode": "auto"\n  }\n}\n' > "$settings"
fi
