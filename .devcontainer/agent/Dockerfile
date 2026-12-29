FROM mcr.microsoft.com/devcontainers/dotnet:8.0

# The scripts are part of the image because the workspace volume is empty when the container is created
COPY post-create.sh clone.sh test-isolation.sh /usr/local/share/kite-agent/

# Managed settings override the project's .claude/settings.json, so only the agent's work carries this label
COPY managed-settings.json /etc/claude-code/managed-settings.json

# A new named volume takes over the ownership of the directory it is mounted on
RUN install -d -o vscode -g vscode /workspaces/az-platform-kite /home/vscode/.claude \
    /home/vscode/.config /home/vscode/.config/gh
