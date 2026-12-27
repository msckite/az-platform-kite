#!/usr/bin/env bash
# Installs Claude Code, configures git for the agent account, clones and restores the repository and
# sets the Claude Code permission mode
set -euo pipefail

# The native install lives in the home directory, so Claude Code can update itself without root
curl -fsSL https://claude.ai/install.sh | bash

# The issue workflow skills that AGENTS.md relies on
"$HOME/.local/bin/claude" plugin marketplace add msckite/az-platform-kite-agent
"$HOME/.local/bin/claude" plugin install kite-workflow@msckite

git config --global user.name 'msckite-agent'
git config --global user.email '363101761+msckite-agent@users.noreply.github.com'

# The empty value drops every inherited credential helper, so only the agent token is used for GitHub
git config --global --replace-all credential.https://github.com.helper ''
git config --global --add credential.https://github.com.helper '!gh auth git-credential'

if [ ! -d .git ]; then
    git clone https://github.com/msckite/az-platform-kite.git .
fi

# The workspace volume keeps src/obj between containers, but a new container has an empty NuGet cache
dotnet restore src/MSCKite.Azure.Platform.csproj

settings="$CLAUDE_CONFIG_DIR/settings.json"
if [ ! -f "$settings" ]; then
    printf '{\n  "permissions": {\n    "defaultMode": "auto"\n  }\n}\n' > "$settings"
fi
