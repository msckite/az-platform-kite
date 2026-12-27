---
name: sandbox-maintainer-tests
description: Run Azure Platform Kite's maintainer tests unattended - local build checks, removal, creation and update of the sandbox, read-only verification of the sandbox, the Release Flow test, the prd lock test, the end-to-end test and the optional status label test.
argument-hint: "[local] [clean-up] [setup] [update] [verify] [status-labels] [release-flow] [prd-lock] [clone] [all] [e2e]"
disable-model-invocation: true
---

# Sandbox maintainer tests

A maintainer tool for this repository. It is not a consumer template and doesn't belong in `templates/`.

## Parts

| Part | What it does | Changes anything? |
| --- | --- | --- |
| `local` | Build, Pester tests, help test, script analysis, Markdown lint | Build output only |
| `clean-up` | Removes the sandbox from Azure and Entra and empties its local clone; you delete the repository | **Deletes** its resource groups, Entra groups, subscription roles and the content of the local clone |
| `setup` | Creates the sandbox from nothing, with this checkout's cmdlets and templates | The repository, Azure and Entra resources, roles on the subscription, releases and deployments up to `prd` |
| `update` | Applies this checkout's cmdlets and pipeline templates to an existing sandbox with the `release` strategy; it refuses the `github` sandbox that `setup` creates | Azure, Entra and GitHub settings, labels, a pull request, which it merges, and deployments to `dev` and `stg` that the merge starts |
| `verify` | Compares the sandbox repository, Azure and Entra with the configuration on the sandbox's `main` | No |
| `status-labels` | Optional: takes a test issue through its statuses and expects the `status:` label to follow | A test issue, branch and pull request, which it merges, and workflow runs in the sandbox |
| `release-flow` | Takes a test change through CI and on to `prd`: with the `release` strategy through `stg` and the release pull requests, with `github` through CI on `dev` and the CD that follows the merge | Merged pull requests, deployments and, with `release`, releases up to `prd` in the sandbox |
| `prd-lock` | Tries to reach `prd` from a branch and an unmerged tag, expecting both to be blocked | A test branch, tag and workflow runs in the sandbox |
| `clone` | Clones the sandbox next to this repository, or brings a clone of it up to date, and checks it is at the sandbox's `main` | The local folder `az-platform-kite-sandbox` only |
| `e2e` | The end-to-end test in two runs: `clean-up` while the repository exists, otherwise `setup`, `verify`, `release-flow`, `prd-lock` and `clone` | What those parts change; the first run **deletes** |

## Run

Requested parts: `$ARGUMENTS`. Without any, run `all`. Join several parts with commas. `all` is every part except
`clean-up`, which deletes the sandbox's resources, `setup`, which creates the sandbox, `update`, which changes it,
`status-labels`, which is optional, `release-flow`, which releases to `prd`, and `clone`, which writes the local
clone: run those only when they're named. Naming `clean-up` or `e2e` is the approval to delete; it asks nothing more. Name `e2e` alone. Use the Bash
tool, from the repository root, and keep exactly this form without pipes or extra commands, so the permission rule for
it applies:

```bash
pwsh -NoProfile -File .claude/skills/sandbox-maintainer-tests/scripts/Invoke-SandboxTest.ps1 -Part local,verify
```

A run with `local`, `clean-up`, `setup`, `update`, `status-labels`, `release-flow`, `prd-lock`, `clone` or `e2e` can take
longer than the default command timeout, so run it in the background. Run it once; don't repeat a part to get a
different result. Running `e2e` again after the repository was deleted isn't a repeat: it's the test's second run,
which starts when the maintainer asks for it.

Add `-DryRun` only when asked: `clean-up`, `setup`, `update`, `status-labels`, `release-flow`, `prd-lock` and `clone`
then check their preconditions and change nothing in GitHub, Azure, Entra or the local clone. `clean-up` also lists everything it would
delete. `setup` also builds the module, creates the config set locally, previews `Set-PlatformProject` while a repository
exists and copies the pipelines to a temporary folder. `update` also builds the module, previews `Set-PlatformProject` and
lists the files it would merge. `e2e` does the dry run of `clean-up` while the repository exists, and of `setup`
without one.

`setup`, also within `e2e`, and `update` make the pipelines install the latest released module. Add `-KiteVersion <version>` only when a
version is named, such as a prerelease.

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
- **`clean-up`:** list what it deleted, or in a dry run would delete, including the local clone. List what it didn't remove and ask before
  removing any of it. Say whether the repository can be deleted now. Deleting it is the maintainer's step: don't do it.
- **`update`:** list the platform changes and the files it merged, or in a dry run would merge, and everything it
  reported as left unchanged.
- **Stopped `update`:** it ends at the first stage that fails. The platform can already be changed while `main` isn't.
  Name an open update pull request and its `update/` branch, and ask before closing or deleting them. A new run needs
  both gone.
- **`e2e`:** say which of its two runs this was, and report its parts by the rules for each. After the first run, say
  whether the repository can be deleted now and that running `e2e` again then continues the test. After the second,
  name the parts that didn't run because an earlier one failed. Don't call the test passed before the second run passed
  every part.
- **Open release pull request** (`release-flow` or `setup` stopped before merging it): name it and don't merge or
  close it. `release-flow` refuses to start while it's open.
- **Stopped `release-flow` or `setup`:** it ends at the first stage that fails, so say which stages didn't run. A
  deployment that was still running continues.
- **Stopped `setup`:** nothing is removed. Say what exists, that identities can hold roles on the whole subscription,
  and that a new run needs `clean-up` and the repository deleted by hand first. CI starts minutes after the identities
  and role assignments are created, so a failed Azure sign-in or authorization there can be slow propagation rather
  than a bug: say so, without concluding either way.

## Limits

- The sandbox parts only accept repository `msckite/az-platform-kite-sandbox` and three subscriptions, each hard-coded
  in `Common.ps1`: `platform`, `dev` and `prd`.
- `setup`, also within `e2e`, takes `-BranchStrategy github|release` (default `github`, which has no `stg`) and
  `-Subscriptions multiple|single` (default `single`). With `multiple`, the `platform`, `dev` and `prd` resource groups
  each live in the subscription of that name, and `stg` in the `dev` one. With `single`, all of them live in the `prd`
  subscription. The other parts follow the configuration of the sandbox, so give both options only on the run that
  runs `setup`: `-Part e2e -BranchStrategy release`.
- With `multiple`, `setup` gives the `platform` and `platform-plan` identities their subscription roles on every
  subscription, since they provision the other resource groups too. The signed-in account needs rights to assign roles
  on each of them. With `single`, they have them on the one subscription.
- `clean-up` and `verify` look in all three subscriptions. `clean-up` removes subscription roles at the scope they sit on.
- `clean-up` deletes what carries `kitesbx` and the `uniqueId` of the configuration on the sandbox's `main`. It refuses
  a configuration with another repository, subscription, tenant or `serviceShort`. Other `kitesbx` resources, and all
  of them when there's no configuration, are only listed.
- `clean-up` empties the folder `az-platform-kite-sandbox` next to this repository, but only when its `origin` is the
  sandbox repository and Azure and Entra are clean. The folder itself stays, since a terminal or editor may have it
  open. Another folder with that name is left alone and reported.
- `clean-up` starts only without an active workflow run, and doesn't remove resource locks. It doesn't delete the
  repository or its GitHub environments. Delete the repository by hand, and only after Azure and Entra are clean: its
  configuration says what to remove.
- `setup` starts only when the repository doesn't exist and no `kitesbx` resource group or Entra group is left. It
  creates a public repository with a new `uniqueId`, which deletes the head branch of a merged pull request, and pushes
  the config set to `main` before creating anything in Azure or Entra, so `clean-up` can find what it created.
- `setup` ends with the pipeline pull request: with `github` its merge deploys `prd`, with `release` it also merges the
  release pull requests.
- `setup` pushes that first commit to `main` directly, then protects `main` and merges its pipeline pull request and
  the first release pull requests.
- `setup` uses the shipped templates, including the `platform` environments, whose identity has `Contributor` and
  `User Access Administrator` on the subscription. It doesn't install the platform workflows.
- `setup` tests the cmdlets and templates of this checkout; its pipelines install a released module. Local clones of an
  earlier sandbox are stale afterwards.
- `update` starts only without an active workflow run, an open or pending release and an `update/` branch, and only for
  a configuration with the sandbox's `serviceShort` and the `release` branch strategy, so it refuses a `github` sandbox.
- `update` runs this checkout's `Set-PlatformProject` against the configuration on the sandbox's `main` and adds the status
  labels.
- `update` merges what differs from the pipeline files `New-PlatformWorkflow` copies for the configuration's branch
  strategy, including the sample code under `iac` and `src`, overwriting changes made to those files in the sandbox.
  It never replaces the release-please manifest or removes a file.
- Of the configuration, `update` changes only `kiteVersion` and the release in the `$schema` address of
  `global-config.jsonc`. Differences between `config/platform` and the templates are only reported.
- The `update` pull request is a `chore`, so nothing is released: `release-flow` takes its changes to `prd`. A change
  that starts no CI or CD run, such as one to the setup action or the release-please configuration, stays untested
  until then.
- `status-labels` merges only the pull request it created, and only while that changes nothing but
  `.github/sandbox-test/status-labels.txt`. Each run leaves a closed issue and a merged pull request behind.
- `status-labels` needs the label workflow and the seven `status:` labels in the sandbox and doesn't install them. It
  doesn't cover the Duplicate status.
- With the `github` strategy `release-flow` starts only when no CD run is active. Its test pull request runs CI, which
  deploys `dev`, and merging it must make the CD of infra and workload deploy `prd` and update the `prd` stacks. It
  creates no releases or tags.
- With the `release` strategy `release-flow` starts only when no release is open or pending, no CD or release run is
  active and the sandbox's release-please configuration sets `always-update`. It merges its own pull request while that changes nothing but
  `iac/sandbox-test/release-flow.txt` and `src/sandbox-test/release-flow.txt`.
- `release-flow` merges a release pull request only when GitHub Actions opened it during the run, it lists the test
  change and it changes nothing but the deliverable's `CHANGELOG.md` and `version.txt` and the release-please
  manifest.
- Each `release-flow` run leaves a new patch version of infra and workload in the sandbox, with changelog entries,
  tags, GitHub releases and deployments to `dev`, `stg` and `prd`. Nothing removes these.
- `release-flow` recognizes the workload package by what the sample build writes into it, so it needs that sample
  step in the sandbox.
- GitHub workflows in the sandbox install the module version its configuration pins from the PowerShell Gallery, so
  `release-flow` and `prd-lock` test the workflows on the sandbox's `main`, not unreleased cmdlet changes.
- Secret values can't be read; `verify` checks that the secrets exist.
- `e2e` chooses its run by whether the sandbox repository exists. With one, it removes the sandbox, also a new or a
  passing one.
- The second run of `e2e` starts no part after a failed one. Before each part after `setup` it waits up to ten minutes
  for the sandbox's workflow runs to finish.
- `clone` clones into the folder `az-platform-kite-sandbox` next to this repository when it doesn't exist or is empty,
  which `clean-up` leaves it as. A clone of the sandbox without changes of its own is fast-forwarded to `main`. Any
  other content makes it fail and nothing is written. In `e2e` it runs last, so the clone holds what the other parts
  left on `main`.
- `e2e` doesn't include `local` or `update`.
