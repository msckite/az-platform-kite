<!-- omit from toc -->
# GitHub Flow

GitHub Flow is the short path to production: you open a pull request, it is checked and tried in
`dev`, and when you merge it to `main` the change is deployed to `prd`. Choose it with
`"branchStrategy": "github"` in `config/global-config.jsonc`. See the
[workflows overview](./README.md) for how to choose between the strategies.

<!-- omit from toc -->
## Table of Contents

- [What happens when](#what-happens-when)
- [Workload and infra](#workload-and-infra)
- [One build, deployed everywhere](#one-build-deployed-everywhere)
- [Entries GitHub Flow does not use](#entries-github-flow-does-not-use)

## What happens when

```mermaid
flowchart LR
  PR["pull request"] --> CI["CI<br/>check, build, test"]
  CI --> DEV["deploy to dev"]
  PR --> M["merge to main"]
  M --> CD["CD<br/>build once"]
  CD --> PRD["deploy to prd"]
```

| Event | What runs |
| --- | --- |
| A pull request to `main` | CI checks, builds and tests the change and deploys it to `dev`. |
| A push to `main` | CD builds the change once and deploys that build to `prd`. |

A pull request never signs in to `prd`: the `prd` environments only accept runs from `main`. See
[production runs from main only](./identities-and-environments.md#production-runs-from-main-only).

## Workload and infra

Workload and infra work the same way, but each reacts only to its own folder, so they never trigger
each other.

> [!IMPORTANT]
> The order of the two deployments is up to you. When a workload change needs an infra change:
>
> 1. Put the changes in separate pull requests.
> 2. Merge the infra pull request first and wait until **Infra CD (prd)** succeeds.
> 3. Then open the workload pull request. If it's already open, run its CI again before you merge it.

| | Workload | Infra |
| --- | --- | --- |
| Reacts to changes in | `src/` and `.github/workflows/workload-*.yml` | `iac/` and `.github/workflows/infra-*.yml` |
| Signs in with | The `dev-workload`, `prd-workload` environments | The `dev-infra`, `prd-infra` environments |
| CI checks | Builds and tests the code | Checks and builds the Bicep files |

Changes to the platform files never run either of them.

## One build, deployed everywhere

The workload builds each change once and deploys that exact, tested package to every environment,
instead of building again for each one. The package is kept as a run artifact named
`workload-package`.

- Put your build output in the folder named by the `PACKAGE_PATH` environment variable. The sample
  writes a small placeholder file there (commit, branch, run id and build time), so the flow works
  before you have a real build.
- The deploy step never builds. It downloads the package and deploys it.

Run artifacts are kept for your repository's retention period (**Settings > Actions > General >
Artifact and log retention**, 90 days by default).

## Entries GitHub Flow does not use

GitHub Flow deploys to `dev` and `prd` only. Scaffold the configuration with
`New-PlatformConfigStructure -BranchStrategy github`, as described in the
[README](../../../README.md#staged-platform-setup), and it leaves out everything for `stg`, so
`Set-PlatformProject` creates no idle resource group, identities, role assignments or GitHub environments.
`New-PlatformWorkflow` copies no `params/stg.bicepparam` either.

If you started from a full copy of the templates, remove these entries by hand:

| File in `config/platform/` | Remove |
| --- | --- |
| `resource-groups.jsonc` | The resource group with `"environmentCode": "stg"`. |
| `environments.jsonc` | The environment with `"environmentCode": "stg"`. |
| `security-groups.jsonc` | Every role assignment with `"environmentCode": "stg"`. |

Also delete `iac/res/sample/params/stg.bicepparam`.
