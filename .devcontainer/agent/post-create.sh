#!/usr/bin/env bash
# Configures git for the agent account, clones the repository and sets the Claude Code permission mode
set -euo pipefail

if [ -z "${GH_TOKEN:-}" ]; then
    echo 'GH_TOKEN is empty. Set KITE_AGENT_GH_TOKEN on the host and recreate the container.' >&2
    exit 1
fi

git config --global user.name 'msckite-agent'
git config --global user.email '363101761+msckite-agent@users.noreply.github.com'

# The empty value drops every inherited credential helper, so only the agent token is used for GitHub
git config --global --replace-all credential.https://github.com.helper ''
git config --global --add credential.https://github.com.helper '!gh auth git-credential'

if [ ! -d .git ]; then
    git clone https://github.com/msckite/az-platform-kite.git .
fi

settings="$CLAUDE_CONFIG_DIR/settings.json"
if [ ! -f "$settings" ]; then
    printf '{\n  "permissions": {\n    "defaultMode": "auto"\n  }\n}\n' > "$settings"
fi
