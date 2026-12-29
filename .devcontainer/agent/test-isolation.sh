#!/usr/bin/env bash
# Checks that the container holds the agent account's credentials and none from the host, and that the
# repository keeps the agent from changing the default branch on its own
set -uo pipefail

repository='msckite/az-platform-kite'
workspace='/workspaces/az-platform-kite'
# Ignored files and folders of the host checkout. A clone does not have them
host_only_paths=('config')
warn_days=14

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

account_can_write() {
    [ "$(gh api "repos/$repository" --jq .permissions.push 2>/dev/null)" = 'true' ]
}

# An administrator can bypass or remove the rules of the default branch
account_is_no_admin() {
    [ "$(gh api "repos/$repository" --jq .permissions.admin 2>/dev/null)" = 'false' ]
}

default_branch() {
    gh api "repos/$repository" --jq .default_branch 2>/dev/null
}

# Only rulesets count: reading classic branch protection needs administrator access
pull_request_approvals() {
    gh api "repos/$repository/rules/branches/$(default_branch)" \
        --jq '[.[] | select(.type == "pull_request") | .parameters.required_approving_review_count] | max // "none"' 2>/dev/null
}

default_branch_needs_pull_request() {
    [[ "$(pull_request_approvals)" =~ ^[0-9]+$ ]]
}

no_forwarding_variables() {
    ! env | grep -qE '^(REMOTE_CONTAINERS_IPC|SSH_AUTH_SOCK|VSCODE_GIT|VSCODE_IPC)'
}

no_forwarding_sockets() {
    [ -z "$(find /tmp -maxdepth 2 -name 'vscode-*.sock' 2>/dev/null)" ]
}

no_host_files() {
    # Loading the Az modules creates an empty context file, so look for an account in it
    ! grep -qs '"Account"' "$HOME/.Azure/AzureRmContext.json" || return 1
    [ -z "$(find "$HOME/.ssh" -name 'id_*' 2>/dev/null)" ] || return 1
    local path
    for path in "${host_only_paths[@]}"; do
        [ ! -e "$workspace/$path" ] || return 1
    done
}

warn_when_token_expires() {
    local expires seconds days
    expires=$(gh api -i user 2>/dev/null | tr -d '\r' |
        sed -n 's/^github-authentication-token-expiration: //Ip')
    [ -n "$expires" ] || return 0
    seconds=$(date -d "$expires" +%s 2>/dev/null) || return 0
    days=$(((seconds - $(date +%s)) / 86400))
    if [ "$days" -lt "$warn_days" ]; then
        echo "WARN  the token expires in $days days ($expires)"
    fi
}

check 'gh is signed in as msckite-agent' gh_is_agent
check 'gh has exactly one login' gh_has_one_login
check 'gh uses a fine-grained token' token_is_fine_grained
check 'git authenticates with the same token' git_uses_agent_token
check "the account can write to $repository" account_can_write
check "the account is no administrator of $repository" account_is_no_admin
check 'the default branch requires a pull request' default_branch_needs_pull_request
check 'no VS Code or SSH forwarding variables' no_forwarding_variables
check 'no VS Code forwarding sockets' no_forwarding_sockets
check 'no Azure context, SSH keys or host-only files' no_host_files

if [ "$(pull_request_approvals)" = '0' ]; then
    echo 'WARN  the default branch needs no approval, so the agent can merge its own pull request'
fi
warn_when_token_expires

exit "$failed"
