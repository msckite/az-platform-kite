<!-- omit from toc -->
# Azure Platform Kite

[![github-latest](https://img.shields.io/github/v/release/msckite/az-platform-kite?include_prereleases&color=blue&logo=github&label=release)](https://github.com/msckite/az-platform-kite/releases)
[![ps-gallery-downloads](https://img.shields.io/endpoint?url=https%3A%2F%2Fraw.githubusercontent.com%2Fmsckite%2Faz-platform-kite%2Fbadges%2Fgallery-downloads.json)](https://www.powershellgallery.com/packages/MSCKite.Azure.Platform)
[![github-issues](https://img.shields.io/github/issues/msckite/az-platform-kite?logo=github)](https://github.com/msckite/az-platform-kite/issues)

</br>

<!-- markdownlint-disable-next-line MD033 -->
<p><img src=".assets/msckite-logo-xsmall.png" alt="Logo" width="auto" height="120"></p>

By **MSCKite™**  
_Lighter Work. Higher Impact._

</br>

> [!IMPORTANT]
> This module is intended primarily for personal use and is currently under active development.

**Azure Platform Kite** sets up a safe, repeatable way to build software on Azure. You describe your environments
and who may do what in a few configuration files, your **config set**. PowerShell commands create everything from
those files, and you can safely run them again whenever they change.

## What do you get?

A PowerShell module (`MSCKite.Azure.Platform`) and starter templates for the configuration and for GitHub Actions
workflows that you copy and own.

```mermaid
flowchart LR
    A["<b>GitHub</b><br/>pull requests, reviews,<br/>environments and approvals"]
    B["<b>Microsoft Entra ID</b><br/>people groups and<br/>pipeline identities"]
    C["<b>Azure Resource Manager</b><br/>resource groups and<br/>role assignments"]
    A -- "pipeline signs in<br/>without secrets" --> B
    B -- "least-privilege<br/>role per environment" --> C
```

Kite sets up your platform in four steps:

1. **Resource groups**: an isolated, tagged Azure resource group per environment.
2. **Security groups**: Entra groups for developers, administrators and stakeholders, with their Azure roles.
3. **Pipeline identities**: an identity per environment that GitHub uses to sign in to Azure without stored secrets (OIDC).
4. **GitHub environments**: `dev`, `stg` and `prd` with the values pipelines need. `prd` only accepts runs from `main`.

The starter configuration gives these defaults, which you can change:

- Developers are Contributor on `dev` and `stg`, and Reader on `prd`, so production changes go through the pipeline.
- Administrators are Owner and stakeholders are Reader on every environment.
- Application code and infrastructure are deployed by different identities, each limited to its own environment.

## Before you start

A private repository needs a paid GitHub plan on the account that owns it. Kite does not check this for you.

| GitHub feature that Kite uses | Private repository |
| ----------------------------- | ------------------ |
| Environments with secrets and variables, deployment branch policies, branch protection | Pro, Team or Enterprise |
| Required reviewers and wait timers (optional, off by default) | Enterprise |

A public repository has all of these on any plan. Pro is a plan for personal accounts, Team a plan for
organizations. An organization owner can check the plan with `gh api orgs/<organization> --jq .plan.name`.

You also need PowerShell 7 (7.4 or later for `kite-agent`), Git, the [GitHub CLI](https://cli.github.com/), administrator access to
the repository, permission to create Entra ID security groups, and Owner (or Contributor with User Access
Administrator) on your Azure subscriptions.

## Quickstart with Claude Code

The MSCKite plugins for [Claude Code](https://claude.com/claude-code) guide you through the setup. Add their
[marketplace](https://github.com/msckite/az-platform-kite-agent) once, install the plugins and start a new session
in your repository:

```bash
claude plugin marketplace add msckite/az-platform-kite-agent
claude plugin install kite-agent@msckite
claude plugin install kite-workflow@msckite
claude plugin install kite-container@msckite
```

### Set up a new platform project

```text
/kite-agent:start-platform-project A webshop with a test and a production environment
```

The agent checks what you need, explains the choices, creates the config set and previews the result. You apply it
yourself. See [`kite-agent`](https://github.com/msckite/az-platform-kite-agent/tree/main/plugins/kite-agent).

### Use the Kite workflow

Work goes from a GitHub issue with an agreed plan to a merged pull request, and a human approves the start and the merge.

```text
/kite-workflow:setup-issue-workflow     # Once per repository
/kite-workflow:create-issue <your need>
/kite-workflow:work-on-issue <number>   # After you approved the issue
```

When you set up merge protection and use a machine account, list it in `.github/kite-workflow.json`, so its approval
never counts as human.

See [`kite-workflow`](https://github.com/msckite/az-platform-kite-agent/tree/main/plugins/kite-workflow).

### Run Claude isolated in a dev container

```text
/kite-container:setup-agent-container
```

This gives your repository a dev container in which Claude Code works on its own clone, without your sign-ins. It
needs Docker Desktop, the dev container CLI and a GitHub
[machine account](https://github.com/msckite/az-platform-kite-agent/blob/main/plugins/kite-container/skills/setup-agent-container/assets/README.md#the-machine-account)
that you create and control, including its tokens. The repository has to belong to an organization that this account
is a member of. See [`kite-container`](https://github.com/msckite/az-platform-kite-agent/tree/main/plugins/kite-container).

> [!IMPORTANT]
> The plugins instruct the agent, but do not enforce anything. Read a command before you approve it, and protect
> your default branch.

## Staged platform setup

To set up the platform by hand, install the module, sign in and check that you are connected to the right platforms:

```powershell
Install-Module -Name 'MSCKite.Azure.Platform' -Scope CurrentUser
Connect-AzAccount
gh auth login
Get-PlatformContext
```

Then run these from your repository to download the templates and create your config set:

```powershell
Get-PlatformTemplate -IncludedFolders 'templates' -OutputFolder ./.tmp
New-PlatformConfigStructure -InputFolder ./.tmp/templates/config -OutputFolder ./config -BranchStrategy github
```

- `-BranchStrategy` is `github` (GitHub Flow, `dev` and `prd`) or `release` (Release Flow, which adds `stg`).
- Add `-PlatformWorkflow` when you want to run the platform itself through GitHub Actions.
- The command pins `kiteVersion` to your module version (see [Pinning the Kite version](docs/consumers/workflows/pinning-kite-version.md)) and never overwrites your edits.

Fill in the config set, but leave the `${placeholder}` tokens in `config/platform/` intact. Then preview and apply:

```powershell
Set-PlatformProject -WhatIf # Preview every phase first
Set-PlatformProject         # Then apply them
New-PlatformWorkflow        # Copy the CI/CD workflows for your branch strategy into .github
```

The platform workflows are optional and need a one-time setup, including a token that you add by hand. See the
[platform flow](docs/consumers/workflows/platform-flow.md).

## Documentation

- [Cmdlet help](docs/MSCKite.Azure.Platform/MSCKite.Azure.Platform.md): every cmdlet with parameters and examples.
- [Workflows](docs/consumers/workflows/README.md): the starter workflows.
- [Upgrade path](docs/consumers/upgrade-path/README.md): what to change when you move to a newer release.
- [Contributing](CONTRIBUTING.md): how to work on Kite.

## License

Copyright (c) 2026 Martin Swinkels

All Rights Reserved

<!-- omit from toc -->
## Disclaimer

This repository is provided "**as is**" and is subject to **limited support**. While reasonable efforts
have been made to ensure its usefulness, there are **no warranties or guarantees** regarding accuracy,
reliability, security, or ongoing maintenance. By using this code, you acknowledge and agree that you
do so at your own risk. It is your responsibility to validate, test, and ensure suitability for your specific
use case, particularly in production environments. We welcome community contributions and feedback to improve
the project; however, official support will limited.

<!-- omit from toc -->
## Liability

Under no circumstances shall the authors, contributors, or affiliated organizations be held liable for
any direct, indirect, incidental, or consequential damages arising from the use of this repository, including
but not limited to loss of data, business interruption, or system failures.
Use of this code implies acceptance of these terms.

<!-- omit from toc -->
## Trademarks

This project may contain trademarks or logos for projects, products, or services. Authorized use of Microsoft
trademarks or logos is subject to and must follow
[Microsoft's Trademark & Brand Guidelines](https://www.microsoft.com/legal/intellectualproperty/trademarks/usage/general).
Use of Microsoft trademarks or logos in modified versions of this project must not cause confusion or imply Microsoft
sponsorship. Any use of third-party trademarks or logos are subject to those third-party's policies.

</br>

<!-- markdownlint-disable-next-line MD033 -->
<p><img src=".assets/msckite-line-xsmall.png" alt="Logo" width="auto" height="auto"></p>

**MSCKite™**  
_Lighter Work. Higher Impact._
