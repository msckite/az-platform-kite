FROM mcr.microsoft.com/devcontainers/dotnet:8.0

# The scripts are part of the image because the workspace volume is empty when the container is created
COPY post-create.sh test-isolation.sh /usr/local/share/kite-agent/

# A new named volume takes over the ownership of the directory it is mounted on
RUN install -d -o vscode -g vscode /workspaces/az-platform-kite /home/vscode/.claude \
    /home/vscode/.config /home/vscode/.config/gh
