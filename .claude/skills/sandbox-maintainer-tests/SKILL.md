---
name: sandbox-maintainer-tests
description: Run Azure Platform Kite's maintainer tests unattended - local build checks, read-only verification of the sandbox, the status label test and the prd lock test.
argument-hint: "[local] [verify] [status-labels] [prd-lock] [all]"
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
| `prd-lock` | Tries to reach `prd` from a branch and an unmerged tag, expecting both to be blocked | A test branch, tag and workflow runs in the sandbox |

## Run

Requested parts: `$ARGUMENTS`. Without any, run `all`. Join several parts with commas. Use the Bash tool, from the
repository root, and keep exactly this form without pipes or extra commands, so the permission rule for it applies:

```bash
pwsh -NoProfile -File .claude/skills/sandbox-maintainer-tests/scripts/Invoke-SandboxTest.ps1 -Part local,verify
```

A run with `local`, `status-labels` or `prd-lock` can take longer than the default command timeout, so run it in
the background. Run it once; don't repeat a part to get a different result.

Add `-DryRun` only when asked: `status-labels` and `prd-lock` then check their preconditions and change nothing.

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

## Limits

- The sandbox parts only accept repository `msckite/az-platform-kite-sandbox` and subscription `sub-sandbox`.
- `status-labels` merges only the pull request it created, and only while that changes nothing but
  `.github/sandbox-test/status-labels.txt`. Each run leaves a closed issue and a merged pull request behind.
- `status-labels` needs the label workflow and the seven `status:` labels in the sandbox and doesn't install them. It
  doesn't cover the Duplicate status.
- GitHub workflows in the sandbox install the released module from the PowerShell Gallery, so `prd-lock` tests the
  workflows on the sandbox's `main`, not unreleased cmdlet changes.
- Secret values can't be read; `verify` checks that the secrets exist.
