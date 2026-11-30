<!-- omit from toc -->
# Agent container

[.devcontainer/agent](../../.devcontainer/agent/) defines a container in which a coding agent can work
unattended. It signs in to GitHub as `msckite-agent`, which can push branches and open pull requests.
The repository rulesets keep merging to `main` and creating `v*` tags for repository admins.

<!-- omit from toc -->
## Table of Contents
- [What the container holds](#what-the-container-holds)
- [Prerequisites](#prerequisites)
- [Create the container](#create-the-container)
- [Test the isolation](#test-the-isolation)
- [Work with the agent](#work-with-the-agent)
- [Maintain the container](#maintain-the-container)
- [Limits](#limits)

## What the container holds

- A clone of the repository in the `kite-agent-workspace` volume. The host checkout is not mounted.
- The Claude Code sign-in and settings in the `kite-agent-claude` volume. The permission mode starts as
  `auto`.
- The agent account's fine-grained token in `GH_TOKEN`.
- The .NET SDK, PowerShell with the modules for the build and tests, Node.js and the GitHub CLI.

> [!IMPORTANT]
> Start the container from a terminal. Do not use **Reopen in Container** or attach VS Code to it: VS
> Code forwards your git credentials and SSH agent into the container, which gives the agent your own
> access.

## Prerequisites

- WSL 2 (`wsl --install`, then restart Windows) and Docker Desktop with the WSL 2 backend.
- The dev container CLI: `npm install -g @devcontainers/cli`.
- A fine-grained token for `msckite-agent`, limited to this repository.

| Repository permission | Access |
| --- | --- |
| Contents, Pull requests, Issues, Workflows | Read and write |
| Actions, Commit statuses, Metadata | Read-only |

## Create the container

Run these in PowerShell from the root of your checkout:

```powershell
$env:KITE_AGENT_GH_TOKEN = Read-Host -MaskInput 'Agent token'
devcontainer up --workspace-folder . --config .devcontainer/agent/devcontainer.json
Remove-Item Env:KITE_AGENT_GH_TOKEN
```

## Test the isolation

Run this after creating the container, and after changing anything in `.devcontainer/agent`:

```powershell
devcontainer exec --workspace-folder . --config .devcontainer/agent/devcontainer.json bash /usr/local/share/kite-agent/test-isolation.sh
```

Every line must start with `PASS`. Do not let an agent work in a container that fails a check.

## Work with the agent

```powershell
devcontainer exec --workspace-folder . --config .devcontainer/agent/devcontainer.json claude
```

Sign in to Claude Code the first time. Review and merge the agent's pull requests on GitHub.

The [sandbox maintainer tests](../../.claude/skills/sandbox-maintainer-tests/SKILL.md) need your own
Azure and GitHub sign-in. Run them on the host, not in this container.

## Maintain the container

To apply a new token or a change in `.devcontainer/agent`, run the commands in
[Create the container](#create-the-container) with `--remove-existing-container` added to
`devcontainer up`. Both volumes are kept.

To start from a clean clone and sign-in, remove the container in Docker Desktop and delete the volumes:

```powershell
docker volume rm kite-agent-workspace kite-agent-claude
```

## Limits

- Network access is not restricted.
- The agent can read its GitHub token and its Claude Code sign-in, so it could send them elsewhere.
- Anyone who can run Docker on your machine can read the token from the container's configuration.
- The agent can change the files in `.devcontainer/agent` on a branch. Review such changes before you
  merge them, and before you recreate the container from them.
