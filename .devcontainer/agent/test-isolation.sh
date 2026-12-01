#!/usr/bin/env bash
# Checks that the container holds the agent account's credentials and none from the host
set -uo pipefail

failed=0

check() {
    local description=$1
    shift
    if "$@"; then
        echo "PASS  $description"
    else
        echo "FAIL  $description"
        failed=1
    fi
}

gh_is_agent() {
    [ "$(gh api user --jq .login 2>/dev/null)" = 'msckite-agent' ]
}

gh_has_one_login() {
    [ "$(gh auth status 2>&1 | grep -c 'Logged in to')" -eq 1 ]
}

# Compares without printing, so no token ends up in the output
git_uses_agent_token() {
    local token password
    token=$(gh auth token 2>/dev/null)
    password=$(printf 'protocol=https\nhost=github.com\n\n' |
        GIT_TERMINAL_PROMPT=0 git credential fill 2>/dev/null | sed -n 's/^password=//p')
    [ -n "$token" ] && [ "$password" = "$token" ]
}

# A classic or OAuth token carries far more access than the fine-grained token the agent should use
token_is_fine_grained() {
    [[ "$(gh auth token 2>/dev/null)" == github_pat_* ]]
}

no_forwarding_variables() {
    ! env | grep -qE '^(REMOTE_CONTAINERS_IPC|SSH_AUTH_SOCK|VSCODE_GIT|VSCODE_IPC)'
}

no_forwarding_sockets() {
    [ -z "$(find /tmp -maxdepth 2 -name 'vscode-*.sock' 2>/dev/null)" ]
}

no_host_files() {
    # Loading the Az modules creates an empty context file, so look for an account in it
    ! grep -qs '"Account"' "$HOME/.Azure/AzureRmContext.json" &&
        [ -z "$(find "$HOME/.ssh" -name 'id_*' 2>/dev/null)" ] &&
        [ ! -e /workspaces/az-platform-kite/config ]
}

check 'gh is signed in as msckite-agent' gh_is_agent
check 'gh has exactly one login' gh_has_one_login
check 'gh uses a fine-grained token' token_is_fine_grained
check 'git authenticates with the same token' git_uses_agent_token
check 'no VS Code or SSH forwarding variables' no_forwarding_variables
check 'no VS Code forwarding sockets' no_forwarding_sockets
check 'no Azure context, SSH keys or local config folder' no_host_files

exit "$failed"
