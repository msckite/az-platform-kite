<!-- omit from toc -->
# Agent container

[.devcontainer/agent](../../.devcontainer/agent/) defines a container in which a coding agent can work
unattended. It signs in to GitHub as `msckite-agent`, which can push branches and open pull requests.
The repository rulesets require an approval from a human to merge into `main`, and keep creating `v*`
tags for repository admins.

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
- The agent account's GitHub CLI sign-in in the `kite-agent-gh` volume.
- Claude Code managed settings from
  [managed-settings.json](../../.devcontainer/agent/managed-settings.json), which label the agent's
  commits and pull requests as the MSCKite Assistant. The project's `.claude/settings.json` turns that
  attribution off everywhere else.
- The `kite-workflow` plugin of the `msckite` marketplace, which holds the issue workflow.
- The .NET SDK, PowerShell with the modules for the build and tests, Node.js and the GitHub CLI.
- Claude Code, installed natively in `~/.local/bin` when the container is created. It updates itself,
  and a new container gets the latest version.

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
| Contents, Pull requests, Issues | Read and write |
| Actions, Commit statuses, Metadata | Read-only |

Do not grant Workflows: a human pushes changes to `.github/workflows`.

## Create the container

Run these in PowerShell from the root of your checkout:

```powershell
devcontainer up --workspace-folder . --config .devcontainer/agent/devcontainer.json
devcontainer exec --workspace-folder . --config .devcontainer/agent/devcontainer.json gh auth login --hostname github.com --git-protocol https
```

When `gh` asks how to authenticate, choose **Paste an authentication token** and paste the agent
account's token. Do not sign in with the web browser, which can sign the container in as you. If `gh`
asks to authenticate Git with your GitHub credentials, answer **No**: the container already configures
Git.

> [!WARNING]
> Never put a token in `devcontainer.json`, not even through `${localEnv:...}`: the dev container CLI
> writes `containerEnv` values into the image.

## Test the isolation

Run this after creating the container, and after changing anything in `.devcontainer/agent`:

```powershell
devcontainer exec --workspace-folder . --config .devcontainer/agent/devcontainer.json bash /usr/local/share/kite-agent/test-isolation.sh
```

Every line must start with `PASS`. Do not let an agent work in a container that fails a check.

## Work with the agent

After a reboot, start Docker Desktop, then run these in PowerShell from the root of your checkout:

```powershell
devcontainer up --workspace-folder . --config .devcontainer/agent/devcontainer.json
devcontainer exec --workspace-folder . --config .devcontainer/agent/devcontainer.json claude
```

`devcontainer up` starts the existing container and keeps its volumes, so the clone and the sign-ins
are still there. When the container is already running, the `devcontainer exec` line is enough.

To close the day, end the Claude Code session with `/exit`, then stop the container in Docker Desktop
under **Containers**, or quit Docker Desktop. Stopping the container keeps the volumes, so work the
agent has not pushed is still in the clone the next day.

Sign in to Claude Code the first time. Review the agent's pull requests on GitHub. The agent may merge one
after your approval, as [AGENTS.md](../../AGENTS.md#working-process) describes, so approve when you want it
merged.

The [sandbox maintainer tests](../../.claude/skills/sandbox-maintainer-tests/SKILL.md) need your own
Azure and GitHub sign-in. Run them on the host, not in this container.

## Maintain the container

To replace an expired token, run the `gh auth login` command in
[Create the container](#create-the-container) again.

To apply a change in `.devcontainer/agent`, add `--remove-existing-container` to `devcontainer up`.
The volumes are kept.

To start from a clean clone and new sign-ins, remove the container in Docker Desktop and delete the
volumes:

```powershell
docker volume rm kite-agent-workspace kite-agent-claude kite-agent-gh
```

## Limits

- Network access is not restricted.
- The agent can read its GitHub token and its Claude Code sign-in, so it could send them elsewhere.
- The token is stored unencrypted in the `kite-agent-gh` volume, so anyone who can run Docker on your
  machine can read it.
- The agent can change the files in `.devcontainer/agent` on a branch. Review such changes before you
  approve them, and before you recreate the container from them.
