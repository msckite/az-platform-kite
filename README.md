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

<!-- omit from toc -->
## Table of Contents

- [What's this repo about?](#whats-this-repo-about)
- [How it works](#how-it-works)
- [Who can do what](#who-can-do-what)
- [What do you get?](#what-do-you-get)
- [Why use Kite?](#why-use-kite)
- [Before you start](#before-you-start)
- [How to use it?](#how-to-use-it)
- [Upgrade path](#upgrade-path)
- [License](#license)

## What's this repo about?

**Azure Platform Kite** helps a team set up a safe, repeatable way to build software on Azure:
separate environments for development, testing and production, and a governed path that carries every
change from a developer's pull request all the way to Azure.

Setting this up by hand is slow and easy to get wrong. People end up with shared credentials, environments
that drift apart, and nobody quite sure who is allowed to change what. Kite replaces that with a small
set of configuration files that describe your environments and who may do what in them. A set of PowerShell
commands then creates everything from those files, and you can safely run them again whenever they change.

The result is a foundation where:

- every environment (`dev`, `stg`, `prd`) is created the same way, every time;
- people and pipelines only get the access they need, in the environment where they need it;
- changes reach production through reviewed pull requests and approvals, not through someone's laptop.

## How it works

Kite connects three places, and keeps the permissions consistent across all of them:

```mermaid
flowchart LR
    A["<b>GitHub</b><br/>pull requests, reviews,<br/>environments and approvals"]
    B["<b>Microsoft Entra ID</b><br/>people groups and<br/>pipeline identities"]
    C["<b>Azure Resource Manager</b><br/>resource groups and<br/>role assignments"]
    A -- "pipeline signs in<br/>without secrets" --> B
    B -- "least-privilege<br/>role per environment" --> C
```

You describe your platform once, in a set of configuration files that this README calls your **config set**: `global-config.jsonc` for the settings of the whole repository, and one file each for resource groups, security groups and environments in `config/platform/`. Kite then sets it up in four ordered steps:

| Step | What Kite creates | Why it matters |
| ---- | ----------------- | -------------- |
| 1. Resource groups | One Azure resource group per environment | Each environment is isolated and tagged for ownership and cost |
| 2. Security groups | Groups for developers, administrators and stakeholders, with their Azure roles | People get access through group membership, not one-off grants |
| 3. Pipeline identities | One identity per environment that GitHub can use to sign in to Azure | No passwords or keys stored in GitHub; access exists only while a pipeline runs |
| 4. GitHub environments | `dev`, `stg` and `prd` environments with the values pipelines need | `prd` only accepts runs from `main`; approvals and further branch rules can be switched on in the config |

> [!IMPORTANT]
> A private repository needs a paid GitHub plan for step 4 and the workflows. See
> [Before you start](#before-you-start).

From there, ready-made GitHub Actions workflows move changes through the stages. You choose a branching
model: a simple one that promotes through `dev` to `prd`, or a release-based one that adds a `stg` stage
for verification before production.

## Who can do what

Access is enforced at every link of the chain, from the person writing code to the Azure resource being changed.

| Who or what | `dev` | `stg` | `prd` |
| ----------- | :---: | :---: | :---: |
| Developers | Contributor | Contributor | Reader |
| Administrators | Owner | Owner | Owner |
| Stakeholders | Reader | Reader | Reader |
| Application pipeline | Deploy code | Deploy code | Deploy code |
| Infrastructure pipeline | Deploy infrastructure | Deploy infrastructure | Deploy infrastructure |

These roles are the defaults in the starter configuration. You can change them in `config/platform/security-groups.jsonc`.

What this gives you:

- **Developers can build, but cannot change production directly.** They have read-only access to `prd` and
  reach it only through the pipeline.
- **Code and infrastructure are deployed by different identities.** The application pipeline can deploy code but
  cannot change infrastructure; only the infrastructure pipeline can. Application changes cannot quietly alter
  your cloud setup.
- **Each environment has its own identity.** An identity for `dev` cannot touch `prd`, and a pipeline run is
  tied to a specific GitHub environment, so GitHub protection rules (such as required approvals, which you can switch on per environment where [your plan allows it](#before-you-start)) apply before it can sign in to Azure.
- **The platform itself is governed too.** Changes to the platform configuration are previewed in a pull request
  (read-only) and applied only from `main`, by a separate, more privileged identity.
- **No stored secrets for Azure access.** Pipelines sign in with short-lived tokens (OIDC federation) instead of passwords.

## What do you get?

Kite ships as a PowerShell module and a set of starter templates:

- **The module** (`MSCKite.Azure.Platform`): commands that create the resource groups, Entra security groups, pipeline identities and GitHub environments described above, plus commands to inspect your current platform context.
- **Configuration templates**: a starting point for your config set, the files that describe your environments and who may do what.
- **Workflow templates**: GitHub Actions pipelines for the platform itself, application code and infrastructure, staged across your environments.

<!-- omit from toc -->
### Key Capabilities

- Provision Azure and Microsoft Entra resources from configuration files
- Configure GitHub environments, secrets and variables to match
- Run the same provisioning from a pipeline, with changes previewed in pull requests
- Support Internal Developer Platform (IDP) and self-service initiatives

> [!NOTE]
> Although this toolkit is designed with Azure DevOps integration in mind, the first release focuses on Azure with GitHub integration. Azure DevOps commands are planned for a later major release. Until then, you can still use the easy `Get-*` and `Disconnect-PlatformContext` commands to inspect and clear your platform context.

## Why use Kite?

> _Just as a kite harnesses the power of the wind to move efficiently with minimal effort, Azure Platform Kite helps engineers harness the power of the cloud through automation, standardization, and reusable building blocks._

<!-- omit from toc -->
### Built with AI, Designed for Automation

Azure Platform Kite is built and maintained with AI assistance, but designed to reduce dependency on AI for routine operational tasks. Knowledge and workflows are captured in reusable automation so that common platform activities can be executed consistently, reliably, and without repeatedly spending time or tokens on the same questions.

<!-- ## The Kite Philosophy

AI is an excellent co-pilot, but repetitive operational work should not require a conversation every time.

Azure Platform Kite transforms knowledge, experience, and AI-assisted engineering into reusable automation that can be executed on demand. The goal is simple: use AI to create better tools, then use those tools to work faster, more consistently, and with less friction. -->

## Before you start

Kite relies on GitHub features that depend on the GitHub plan of the account that owns your
repository. Check this first.

| GitHub feature | Kite uses it for | Public repository | Private repository |
| -------------- | ---------------- | ----------------- | ------------------ |
| [Environments](https://docs.github.com/en/actions/how-tos/deploy/configure-and-manage-deployments/manage-environments), with their secrets and variables | Step 4, and every workflow that signs in to Azure | Any plan | Pro, Team or Enterprise |
| Deployment branch and tag policies | Limiting the `platform` and `prd` environments to `main` | Any plan | Pro, Team or Enterprise |
| Branch protection and rulesets | Requiring checks on pull requests to `main` | Any plan | Pro, Team or Enterprise |
| Required reviewers and wait timers | Optional approval before a deployment, off by default | Any plan | Enterprise |

Pro is a plan for personal accounts, Team a plan for organizations.

> [!IMPORTANT]
> A private repository on GitHub Free cannot use Kite's GitHub environments or workflows. Upgrade the
> account that owns the repository, or make the repository public. A paid plan on your personal account,
> or on another organization, does not count.

Kite does not check the plan for you, so verify it before your first run. An organization owner can
look it up with the GitHub CLI:

```powershell
gh api orgs/<organization> --jq .plan.name
```

## How to use it?

> [!TIP]
> Explore all available cmdlets in the [help documentation](docs/MSCKite.Azure.Platform/MSCKite.Azure.Platform.md), including detailed usage, parameters, and examples.

### Quickstart

<!-- omit from toc -->
#### 1. Install from the PowerShell Gallery

```powershell
Install-Module -Name 'MSCKite.Azure.Platform' -Scope CurrentUser
```

<!-- omit from toc -->
#### 2. Log in to each platform you'll be working with

```powershell
Connect-AzAccount       # Azure
Connect-AdoOrganization # Azure DevOps
gh auth login           # GitHub
```

<!-- omit from toc -->
#### 3. Verify you're connected to the right platforms

```powershell
Get-PlatformContext
```

`Get-PlatformContext` combines your _Azure_, _Azure DevOps_, and _GitHub_ connectivity state into a single object, so you can confirm everything lines up before running deployments across platforms.

<!-- omit from toc -->
#### Sample json output

```json
{
  "Azure": {
    "Account": "user@contoso.com",
    "Tenant": "00000000-0000-0000-0000-000000000000",
    "SubscriptionId": "00000000-0000-0000-0000-000000000000",
    "SubscriptionName": "sub-contoso-workloads",
    "Environment": "AzureCloud",
    "IsSignedIn": true
  },
  "GitHub": {
    "Account": "github-user",
    "Host": "github.com",
    "Protocol": "https",
    "TokenScopes": "'gist', 'read:org', 'repo', 'workflow'",
    "IsSignedIn": true
  }
}
```

<!-- omit from toc -->
#### 4. (Optional) Set the default GitHub _Owner_ and _Repository_

If you're about to run several GitHub commands, set a default owner/repository so you don't have to pass them on every call.

```powershell
Set-GitHubDefault -Owner 'msckite' -Repository 'az-platform-kite'
```

Use `Get-GitHubDefault` at any time to see what's currently stored:

```powershell
Get-GitHubDefault
```

```text
Owner   Repository       RepositoryUri
-----   ----------       -------------
msckite az-platform-kite https://github.com/msckite/az-platform-kite
```

Reset the defaults by passing `$null`:

```powershell
Set-GitHubDefault $null
```

> [!TIP]
> The same pattern applies to Azure DevOps, using `Set-AdoDefault` and `Get-AdoDefault` to manage your default organization/project instead.

### Staged platform setup

Working from your local repository, download the templates, scaffold the configuration folder from them, and fill in your config set:

```powershell
Get-PlatformTemplate -IncludedFolders 'templates' -OutputFolder ./.tmp
New-PlatformConfigStructure -InputFolder ./.tmp/templates/config -OutputFolder ./config -BranchStrategy github
```

`Get-PlatformTemplate` downloads the templates of the Kite release you are running (its release tag, not `main`) into `.tmp`. `New-PlatformConfigStructure` seeds your repository's `config` folder with the downloaded `global-config.jsonc` and the `platform` templates next to it. Together they are your config set, and nothing you edit later is ever overwritten by a new download. `New-PlatformConfigStructure` also sets `kiteVersion` to the module version you are running, which pins your pipelines to this Kite release until you change it in a pull request (see [Pinning the Kite version](docs/consumers/workflows/pinning-kite-version.md)).

Set `-BranchStrategy` to `github` (GitHub Flow) or `release` (Release Flow). The command writes it to `global-config.jsonc` and copies only the platform entries that strategy uses: the `stg` resource group, environments and role assignments exist only with `release`. Add `-PlatformWorkflow` when you run the platform through GitHub Actions; it keeps the `platform` and `platform-plan` entries that those workflows sign in with. Without it, no identity with subscription-wide `Contributor` and `User Access Administrator` is created. The entries you keep are copied unchanged, comments included.

<br/>

> [!IMPORTANT]
> Leave the `${placeholder}` tokens in the `config/platform/` files intact: they are resolved at runtime against `global-config.jsonc` and the environment being provisioned, which is what keeps names, tags and secrets consistent across every phase. Replacing them with literal values breaks that single source of truth.

<br/>

Then deploy the platform with one command:

```powershell
Set-PlatformProject -WhatIf # Preview every phase first
Set-PlatformProject         # Then apply them
```

`Set-PlatformProject` checks your config set and your Azure and GitHub sign-ins before it changes anything, then runs the four provisioning phases in order and hands each phase's results to the next. It stops when a phase that later phases depend on reports errors. Add `-Verbose` to see detailed progress.

You can also run the phases one at a time, in this order:

```powershell
Set-PlatformResourceGroup       # Phase 1: Azure resource groups
Set-PlatformSecurityGroup       # Phase 2: Entra security groups and their RBAC roles
Set-PlatformEnvironmentIdentity # Phase 3: Federated user-assigned identities and their RBAC roles
Set-PlatformGitHubEnvironment   # Phase 4: GitHub environments, secrets and variables
```

Run on their own, the later phases read what the earlier phases created back from Azure, so `-WhatIf` only previews phase 2 onwards once phase 1 has really run. Every phase is idempotent, so you can safely rerun `Set-PlatformProject` or the whole sequence after changing the configuration.

Once the first run has completed, hand the recurring runs over to GitHub Actions:

```powershell
New-PlatformWorkflow
```

`New-PlatformWorkflow` reads the workflow manifest from `.tmp/templates` and copies the [workflow templates](docs/consumers/workflows/README.md) for your `sourceControl.branchStrategy` into `.github` of your repository. That ships a CI/CD pipeline staged across `dev`/`prd` (`github`) or `dev`/`stg`/`prd` (`release`), running the same four phases in dependency order. Existing files are left untouched unless you pass `-Force`.

> [!NOTE]
> The platform workflows are optional. Many teams run the four phases locally once and change the platform only now and then. Install the platform bundle (`New-PlatformWorkflow -WorkflowType platform`) if you want later platform changes reviewed in pull requests and reconciled by GitHub Actions, or leave it out and keep running the phases locally. See [Platform flow](docs/consumers/workflows/platform-flow.md#should-you-use-it).

> [!IMPORTANT]
> Before the pipeline can run phase 4, add `PLATFORM_GITHUB_TOKEN` by hand as an **environment secret** on the `platform` GitHub environment; the built-in `GITHUB_TOKEN` cannot manage environment secrets. See the [one-time setup](docs/consumers/workflows/platform-flow.md#one-time-setup) in the platform flow guide for the full steps.

> [!IMPORTANT]
> The platform pipeline signs in as dedicated environments declared in `config/platform/environments.jsonc`, not one of your app environments. `platform-cd.yml` uses `platform`, whose identity holds subscription-level RBAC (`Contributor` and `User Access Administrator`, both scoped to `subscription`) and which only accepts runs from `main`. `platform-ci.yml` previews pull requests as `platform-plan`, a read-only twin with subscription-level `Reader`. See the [one-time setup](docs/consumers/workflows/platform-flow.md#one-time-setup) for both.

## Upgrade path

Moving to a newer release can require changes in your configuration. See the [upgrade path](docs/consumers/upgrade-path/README.md).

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
