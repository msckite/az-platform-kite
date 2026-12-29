# Agent container

A container in which a coding agent works on `msckite/az-platform-kite`. It signs in to GitHub as the machine
account `msckite-agent`, clones the repository into its own volume and mounts nothing from your checkout.

> [!IMPORTANT]
> Start it from a terminal. Do not use **Reopen in Container** or attach VS Code to it: VS Code forwards your
> git credentials and SSH agent into the container, which gives the agent your own access.

## Prepare once

1. Install [Docker Desktop](https://docs.docker.com/desktop/) (on Windows with the WSL 2 backend),
   PowerShell 7.2 or later and the dev container CLI: `npm install -g @devcontainers/cli`.
2. Give `msckite-agent` the **Write** role on `msckite/az-platform-kite`, never Admin. For a repository of an
   organization, the account has to be a member: an outside collaborator can't use a fine-grained token. A
   repository of another personal account does not work for the same reason. A repository of `msckite-agent`
   itself does not work either: an owner is an administrator.
3. Protect the default branch with a ruleset that requires a pull request and an approval. Classic branch
   protection is not enough, because the agent account can't read it.
4. Sign in as `msckite-agent` and create a fine-grained token with this repository's owner as resource owner,
   limited to **this repository only**. Create one token per repository.

| Repository permission | Access |
| --- | --- |
| Contents, Pull requests, Issues | Read and write |
| Actions, Commit statuses, Metadata | Read-only |

Do not grant Workflows: a human pushes changes to `.github/workflows`.

## Use

From the root of your checkout:

```powershell
./.devcontainer/agent/Start-AgentContainer.ps1          # start, check and open Claude Code
./.devcontainer/agent/Start-AgentContainer.ps1 -Stop    # stop the container
./.devcontainer/agent/Start-AgentContainer.ps1 -Rebuild # apply a change in this folder
```

The first time, paste the token when `gh` asks and sign in to Claude Code. Claude Code starts only when every
check shows `PASS`. When your token has expired, the script asks for a new one. To replace it earlier, sign out
first and run the script again:

```powershell
docker exec -it $(docker ps -q --filter label=kite-agent=msckite.az-platform-kite) gh auth logout --hostname github.com
```

If the first run writes `devcontainer-lock.json` in this folder, commit it to pin the features.

To start from a clean clone and new sign-ins, stop the container, remove it and delete its volumes. Work that
the agent did not push is lost:

```powershell
docker rm $(docker ps -aq --filter label=kite-agent=msckite.az-platform-kite)
docker volume rm kite-agent-msckite.az-platform-kite-workspace kite-agent-msckite.az-platform-kite-claude kite-agent-msckite.az-platform-kite-gh
```

## Limits

- Network access is not restricted.
- The agent can read its GitHub token and its Claude Code sign-in, so it could send them elsewhere.
- The token is stored unencrypted in a volume, so anyone who can run Docker on your machine can read it.
- The checks can't prove that the token is limited to this repository.
- The agent can change the files in this folder on a branch. Review such changes before you merge them, and
  before you rebuild the container from them.
