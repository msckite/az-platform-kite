<!-- omit from toc -->
# GitHub App in workflows

A workflow in this repository can act as the MSCKite Agent App (`msckite-agent[bot]`) instead of the
built-in `GITHUB_TOKEN`. No workflow does at the moment. This guide describes the approach, so you can
apply it when a use case is worth it.

<!-- omit from toc -->
## Table of Contents

- [When to use the App](#when-to-use-the-app)
- [Limits](#limits)
- [Set up the credentials](#set-up-the-credentials)
- [Workflow pattern](#workflow-pattern)
- [Proven example](#proven-example)
- [Possible use cases](#possible-use-cases)

## When to use the App

Use `GITHUB_TOKEN` unless it can't do the job. The App is worth its private key when you need one of these:

- **CI on the pull request.** A pull request that a workflow opens with `GITHUB_TOKEN` doesn't start CI
  by itself.
- **Events that start other workflows.** Most changes made with `GITHUB_TOKEN` start no new run.
- **The agent's identity.** Commits and pull requests show `msckite-agent[bot]`, the same as agent
  sessions on a maintainer's machine.
- **Another repository.** `GITHUB_TOKEN` only reaches the repository that the workflow runs in.

## Limits

The App and the repository rules limit what a workflow can do. See the
[App permissions](https://github.com/msckite/az-platform-kite-agent/blob/main/docs/contributors/github-app-setup.md#permissions)
and [agent identity](https://github.com/msckite/az-platform-kite-agent/blob/main/docs/contributors/agent-identity.md).

- It has write access to contents, pull requests and issues, and no other write access.
- It can't change files in `.github/workflows`, because it has no permission for workflows.
- It can't push to `main`, and it can merge a pull request only after a human approved it: the rulesets of
  this repository require that.
- It uses `agent/**` branches. The rulesets of this repository require a pull request with a human
  approval to change any other branch, except `badges`.
- It reaches only the repositories that it is installed on.

A branch without an issue number is an exception to the naming rule in [AGENTS.md](../../AGENTS.md), so
add the branch of a new workflow there.

## Set up the credentials

A maintainer does this once, in the repository settings.

1. Create the environment `kite-agent-app`. Limit its deployment branches to `main` and don't let
   administrators bypass the rule.
2. In that environment, add:

   | Name | Kind | Value |
   | --- | --- | --- |
   | `KITE_AGENT_CLIENT_ID` | Variable | Client ID of the MSCKite Agent App |
   | `KITE_AGENT_APP_KEY` | Secret | A private key of the App that is used only here, so it can be revoked on its own |

A job that runs for a tag, such as one started by a published release, can't use an environment that is
limited to `main`.

## Workflow pattern

Split the work over two jobs, so the job that runs the repository's scripts and installs modules never
sees the key:

1. A **build job** with `contents: read` and no secrets produces the files and uploads them as an artifact.
2. A **pull request job** in the environment `kite-agent-app` downloads them, pushes a branch and opens
   the pull request. It runs only when something changed.

The second job looks like this:

```yaml
  pull-request:
    needs: build
    if: needs.build.outputs.changed == 'true'
    runs-on: ubuntu-latest
    environment: kite-agent-app
    permissions:
      contents: read

    steps:
      - name: Create an App token
        id: app-token
        uses: actions/create-github-app-token@acaece7d8da19e4b5d04e168913c70a76932682e # v3
        with:
          client-id: ${{ vars.KITE_AGENT_CLIENT_ID }}
          private-key: ${{ secrets.KITE_AGENT_APP_KEY }}
          permission-contents: write
          permission-pull-requests: write

      - name: Checkout
        uses: actions/checkout@v6
        with:
          ref: ${{ needs.build.outputs.sha }}
          token: ${{ steps.app-token.outputs.token }}

      - name: Download the files
        uses: actions/download-artifact@v7
        with:
          name: generated-files
          path: <folder>

      - name: Push the branch and open the pull request
        shell: pwsh
        env:
          GH_TOKEN: ${{ steps.app-token.outputs.token }}
          APP_SLUG: ${{ steps.app-token.outputs.app-slug }}
          BRANCH: agent/<name>
          TITLE: 'chore: <Summary>'
        run: |
          $ErrorActionPreference = 'Stop'
          $PSNativeCommandUseErrorActionPreference = $true

          $login = "$env:APP_SLUG[bot]"
          $userId = gh api "users/$login" --jq .id
          git config user.name $login
          git config user.email "$userId+$login@users.noreply.github.com"

          git switch -C $env:BRANCH
          git add -- <files>
          git commit -m $env:TITLE
          git push --force origin $env:BRANCH

          # A pull request from a fork can use the same branch name
          $open = gh pr list --head $env:BRANCH --base main --state open --json 'url,isCrossRepository' --jq 'map(select(.isCrossRepository | not)) | .[0].url // empty'
          if (-not $open) {
              gh pr create --base main --head $env:BRANCH --title $env:TITLE --body '<body>'
          }
```

Keep these points:

- Pin `actions/create-github-app-token` to a commit SHA, because it receives the private key.
- Ask the token for only the permissions that the job needs.
- Check out with the App token, so that the push and the pull request start CI.
- Check out the commit that the build job used, so a repeated run stays consistent.
- Rebuild the branch on every run, and give the workflow a `concurrency` group so runs take turns.
- Fill in [the pull request template](../../.github/pull_request_template.md) in the body.
- CI runs only for the paths in [ci.yaml](../../.github/workflows/ci.yaml). A pull request that changes
  other files, such as `templates/**`, gets no CI.

A maintainer pushes the workflow file itself, because an agent has no permission for workflows.

## Proven example

A manually started workflow regenerated the compiled cmdlet help and opened a pull request when it had
changed:

- [The workflow file](https://github.com/msckite/az-platform-kite/blob/1e9949925cda604da8d43592938f43f81fcfcb62/.github/workflows/update-help.yaml),
  complete with both jobs and the pull request body.
- [The pull request that it opened](https://github.com/msckite/az-platform-kite/pull/127), by
  `msckite-agent[bot]`, with CI.

## Possible use cases

Ideas, not plans. Each one starts with an approved issue.

| Use case | What the workflow does | Also needed |
| --- | --- | --- |
| Upgrade path draft | Before a release, an AI step drafts the [upgrade path](../consumers/upgrade-path/README.md) page from the changes since the last tag. | A credential for the AI service. |
| Agent run for an approved issue | When a maintainer sets `approved :+1:`, an agent works on the issue on GitHub and opens the pull request. | A credential for the AI service, and a check of who set the label. |
| Azure Verified Modules updates | On a schedule, raise the module versions in `templates/iac` and open a pull request. Dependabot doesn't list Bicep as a supported ecosystem. | `templates/**` in the CI paths. |
| Sandbox refresh | After templates change, open a pull request in the sandbox repository with the new files, except workflows. | The App installed on that repository, and the `owner` and `repositories` inputs on the token step, which otherwise gives a token for this repository only. |

A job that only comments on or labels issues doesn't need the App: `GITHUB_TOKEN` can do that.
