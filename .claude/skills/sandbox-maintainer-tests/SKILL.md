---
name: sandbox-maintainer-tests
description: Run Azure Platform Kite's maintainer tests unattended - local build checks, read-only verification of the sandbox, the status label test, the clean setup test, the Release Flow test and the prd lock test.
argument-hint: "[local] [verify] [status-labels] [clean-setup] [release-flow] [prd-lock] [all]"
disable-model-invocation: true
---

# Sandbox maintainer tests

A maintainer tool for this repository. It is not a consumer template and doesn't belong in `templates/`.

## Parts

| Part | What it does | Changes anything? |
| --- | --- | --- |
| `local` | Build, Pester tests, help test, script analysis, Markdown lint | Build output only |
| `verify` | Compares the sandbox repository, Azure and Entra with the configuration on the sandbox's `main` | No |
| `status-labels` | Takes a test issue through its statuses and expects the `status:` label to follow | A test issue, branch and pull request, which it merges, and workflow runs in the sandbox |
| `clean-setup` | Builds the module, sets up a new platform from this checkout, checks it and removes it | Resource groups, Entra groups, identities, role assignments and GitHub environments, all removed again |
| `release-flow` | Takes a test change through CI, `stg`, the infra and workload release pull requests and `prd` | Merged pull requests, releases and deployments up to `prd` in the sandbox |
| `prd-lock` | Tries to reach `prd` from a branch and an unmerged tag, expecting both to be blocked | A test branch, tag and workflow runs in the sandbox |

## Run

Requested parts: `$ARGUMENTS`. Without any, run `all`. Join several parts with commas. `all` is every part except
`clean-setup`, which creates a platform with roles on the subscription, and `release-flow`, which releases to `prd`:
run those only when they're named. Use the Bash tool, from the repository root, and keep exactly this form without
pipes or extra commands, so the permission rule for it applies:

```bash
pwsh -NoProfile -File .claude/skills/sandbox-maintainer-tests/scripts/Invoke-SandboxTest.ps1 -Part local,verify
```

A run with `local`, `status-labels`, `clean-setup`, `release-flow` or `prd-lock` can take longer than the default
command timeout, so run it in the background. Run it once; don't repeat a part to get a different result.

Add `-DryRun` only when asked: `status-labels`, `clean-setup`, `release-flow` and `prd-lock` then check their
preconditions and change nothing in GitHub, Azure or Entra. `clean-setup` also builds the module, previews the setup
and checks the workflow files; if that preview creates something by mistake, it removes it again.

## Report

The script prints one line per check and a summary. Exit code 0 means nothing failed, 1 means a check failed, 2 means
the run couldn't start.

Report a table with one row per part (passed, failed, warnings, skipped), then every `FAIL` and `WARN` with what it
means. Say which parts didn't run. Don't report a part as passed when its checks were skipped.

- **Preflight failure:** pass the message on and stop. Signing in (`Connect-AzAccount`, `gh auth login`) and selecting
  a subscription are the maintainer's actions.
- **Failed check:** report it with the script's detail and stop. Investigate only when asked. Don't change the sandbox,
  Azure, Entra or this repository, don't file issues, and don't edit these scripts to make a check pass.
- **Warning after `prd-lock`:** the latest `Infra Release (prd)` run on `main` then shows as failed. That's the
  rejected attempt, so say so.
- **Failed status check:** GitHub moves most statuses itself and issue statuses are in public preview, so a failure
  can be GitHub's as well as the workflow's.
- **Leftover test branch, tag or issue** (a run was interrupted): name it and ask before deleting or closing it.
- **Something left of a `clean-setup` run** (`Nothing is left of the run` fails, `verify` warns about it, or the next
  run refuses to start): list every item and say that the identities can hold roles on the whole subscription until
  they're removed. Ask before removing anything.
- **Open release pull request** (`release-flow` stopped before merging it): name it and don't merge or close it.
  `release-flow` refuses to start while it's open.
- **Stopped `release-flow`:** it ends at the first stage that fails, so say which stages didn't run. A deployment that
  was still running continues.

## Limits

- The sandbox parts only accept repository `msckite/az-platform-kite-sandbox` and subscription `sub-sandbox`.
  `clean-setup` takes the tenant and subscription from there and sets up repository
  `msckite/az-platform-kite-autotests`, which has to exist and be public.
- `clean-setup` starts only when nothing of an earlier run is left: no `rg-kiteauto*` resource group, no
  `sg-kiteauto*` Entra group and no GitHub environment in its repository. It removes only what carries its new
  `uniqueId`, and the configured environments of its repository.
- `clean-setup` uses the shipped templates, including the `platform` environments. While it runs, an identity has
  `Contributor` and `User Access Administrator` on the subscription.
- `clean-setup` tests the cmdlets and templates of this checkout. It runs no workflows and deploys nothing, and it
  doesn't test an upgrade of an existing repository.
- `status-labels` merges only the pull request it created, and only while that changes nothing but
  `.github/sandbox-test/status-labels.txt`. Each run leaves a closed issue and a merged pull request behind.
- `status-labels` needs the label workflow and the seven `status:` labels in the sandbox and doesn't install them. It
  doesn't cover the Duplicate status.
- `release-flow` starts only when no release is open or pending, no CD or release run is active and the sandbox's
  release-please configuration sets `always-update`. It merges its own pull request while that changes nothing but
  `iac/sandbox-test/release-flow.txt` and `src/sandbox-test/release-flow.txt`.
- `release-flow` merges a release pull request only when GitHub Actions opened it during the run, it lists the test
  change and it changes nothing but the deliverable's `CHANGELOG.md` and `version.txt` and the release-please
  manifest.
- Each `release-flow` run leaves a new patch version of infra and workload in the sandbox, with changelog entries,
  tags, GitHub releases and deployments to `dev`, `stg` and `prd`. Nothing removes these.
- `release-flow` recognizes the workload package by what the sample build writes into it, so it needs that sample
  step in the sandbox.
- GitHub workflows in the sandbox install the released module from the PowerShell Gallery, so `release-flow` and
  `prd-lock` test the workflows on the sandbox's `main`, not unreleased cmdlet changes.
- Secret values can't be read; `verify` checks that the secrets exist.
