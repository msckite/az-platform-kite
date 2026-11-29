---
name: sandbox-maintainer-tests
description: Run Azure Platform Kite's maintainer tests unattended - local build checks, removal of the sandbox's Azure and Entra resources, read-only verification of the sandbox, the status label test, the Release Flow test and the prd lock test.
argument-hint: "[local] [clean-up] [verify] [status-labels] [release-flow] [prd-lock] [all]"
disable-model-invocation: true
---

# Sandbox maintainer tests

A maintainer tool for this repository. It is not a consumer template and doesn't belong in `templates/`.

## Parts

| Part | What it does | Changes anything? |
| --- | --- | --- |
| `local` | Build, Pester tests, help test, script analysis, Markdown lint | Build output only |
| `clean-up` | Removes the sandbox from Azure and Entra; you delete the repository | **Deletes** its resource groups, Entra groups and subscription roles |
| `verify` | Compares the sandbox repository, Azure and Entra with the configuration on the sandbox's `main` | No |
| `status-labels` | Takes a test issue through its statuses and expects the `status:` label to follow | A test issue, branch and pull request, which it merges, and workflow runs in the sandbox |
| `release-flow` | Takes a test change through CI, `stg`, the infra and workload release pull requests and `prd` | Merged pull requests, releases and deployments up to `prd` in the sandbox |
| `prd-lock` | Tries to reach `prd` from a branch and an unmerged tag, expecting both to be blocked | A test branch, tag and workflow runs in the sandbox |

## Run

Requested parts: `$ARGUMENTS`. Without any, run `all`. Join several parts with commas. `all` is every part except
`clean-up`, which deletes the sandbox's resources, and `release-flow`, which releases to `prd`: run those only when they're named.
Naming `clean-up` is the approval to delete; it asks nothing more. Use the Bash tool, from the repository root, and
keep exactly this form without pipes or extra commands, so the permission rule for it applies:

```bash
pwsh -NoProfile -File .claude/skills/sandbox-maintainer-tests/scripts/Invoke-SandboxTest.ps1 -Part local,verify
```

A run with `local`, `clean-up`, `status-labels`, `release-flow` or `prd-lock` can take longer than the default command
timeout, so run it in the background. Run it once; don't repeat a part to get a different result.

Add `-DryRun` only when asked: `clean-up`, `status-labels`, `release-flow` and `prd-lock` then check their
preconditions and change nothing. `clean-up` also lists everything it would delete.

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
- **`clean-up`:** list what it deleted, or in a dry run would delete. List what it didn't remove and ask before
  removing any of it. Say whether the repository can be deleted now. Deleting it is the maintainer's step: don't do it.
- **Open release pull request** (`release-flow` stopped before merging it): name it and don't merge or close it.
  `release-flow` refuses to start while it's open.
- **Stopped `release-flow`:** it ends at the first stage that fails, so say which stages didn't run. A deployment that
  was still running continues.

## Limits

- The sandbox parts only accept repository `msckite/az-platform-kite-sandbox` and subscription `sub-sandbox`.
- `clean-up` deletes what carries `prekite` and the `uniqueId` of the configuration on the sandbox's `main`. It refuses
  a configuration with another repository, subscription, tenant or `serviceShort`. Other `prekite` resources, and all
  of them when there's no configuration, are only listed.
- `clean-up` starts only without an active workflow run, and doesn't remove resource locks. It doesn't delete the
  repository or its GitHub environments. Delete the repository by hand, and only after Azure and Entra are clean: its
  configuration says what to remove.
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
