---
name: sandbox-test
description: Run Azure Platform Kite's maintainer tests unattended - local build checks, read-only verification of the sandbox, and the prd lock test.
argument-hint: "[local] [verify] [prd-lock] [all]"
disable-model-invocation: true
---

# Sandbox test

A maintainer tool for this repository. It is not a consumer template and doesn't belong in `templates/`.

## Parts

| Part | What it does | Changes anything? |
| --- | --- | --- |
| `local` | Build, Pester tests, help test, script analysis, Markdown lint | Build output only |
| `verify` | Compares the sandbox repository, Azure and Entra with the configuration on the sandbox's `main` | No |
| `prd-lock` | Tries to reach `prd` from a branch and an unmerged tag, expecting both to be blocked | A test branch, tag and workflow runs in the sandbox |

## Run

Requested parts: `$ARGUMENTS`. Without any, run `all`. Join several parts with commas. Use the Bash tool, from the
repository root, and keep exactly this form without pipes or extra commands, so the permission rule for it applies:

```bash
pwsh -NoProfile -File .claude/skills/sandbox-test/scripts/Invoke-SandboxTest.ps1 -Part local,verify
```

A run with `local` or `prd-lock` can take longer than the default command timeout, so run it in the background.
Run it once; don't repeat a part to get a different result.

Add `-DryRun` only when asked: `prd-lock` then checks its preconditions and changes nothing.

## Report

The script prints one line per check and a summary. Exit code 0 means nothing failed, 1 means a check failed, 2 means
the run couldn't start.

Report a table with one row per part (passed, failed, warnings, skipped), then every `FAIL` and `WARN` with what it
means. Say which parts didn't run. Don't report a part as passed when its checks were skipped.

- **Preflight failure:** pass the message on and stop. Signing in (`Connect-AzAccount`, `gh auth login`) and selecting
  a subscription are the maintainer's actions.
- **Failed check:** investigate with read-only commands and give the likely cause. Don't change the sandbox, Azure,
  Entra or this repository, don't file issues, and don't edit these scripts to make a check pass. Propose the next step
  and wait.
- **Warning after `prd-lock`:** the latest `Infra Release (prd)` run on `main` then shows as failed. That's the
  rejected attempt, so say so.
- **Leftover test branch or tag** (a run was interrupted): name it and ask before deleting it.

## Limits

- The sandbox parts only accept repository `msckite/az-platform-kite-sandbox` and subscription `sub-sandbox`.
- GitHub workflows in the sandbox install the released module from the PowerShell Gallery, so `prd-lock` tests the
  workflows on the sandbox's `main`, not unreleased cmdlet changes.
- Secret values can't be read; `verify` checks that the secrets exist.
