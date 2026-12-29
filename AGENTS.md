# Agent instructions

Azure Platform Kite is a PowerShell **binary** module (C#, `netstandard2.0`) plus starter templates
for GitHub workflows and platform configuration. This file is the entry point for coding agents;
human contributors should read [CONTRIBUTING.md](./CONTRIBUTING.md), which this file builds on.

## Repository map

- `src/` - the module: cmdlets in `src/Commands`, helpers in `src/Internal`, models in `src/Models`,
  compiled help in `src/en-US`.
- `tests/` - Pester tests.
- `docs/` - contributor documentation (`docs/contributors`) and generated cmdlet help (`docs/MSCKite.Azure.Platform`).
- `templates/` and `schemas/` - what consumers copy into their own repositories.
- `.claude/skills/sandbox-maintainer-tests/` - maintainer skill that runs the checks and sandbox tests unattended; not a template.
- `.devcontainer/agent/` - container for unattended agents; see [its README](./.devcontainer/agent/README.md).
- `config/` - git-ignored local test configuration that mirrors the sandbox repository. It is not part of the repository; never commit it or treat it as a reference configuration.
- `build.ps1` (psake) and `platyps.ps1` (help generation) - the build entry points.

## Working process

Humans approve every plan and every merge. The `kite-workflow` plugin holds the steps; the
[process of MSCKite Agent](https://github.com/msckite/az-platform-kite-agent/blob/main/docs/contributors/process.md)
describes them. Where that document differs from this file, this file applies.

- Work starts on a GitHub issue with the label `approved :+1:`. Never set that label on your own initiative.
- That label lets an agent commit, push and open a pull request for that issue without asking again, on its
  `agent/<issue-number>-<slug>` branch only. Never approve a pull request.
- The agent may squash-merge its own pull request after a human approved it on GitHub. The merge conditions of the
  `work-on-issue` skill apply. Never merge in any other case, and never bypass a rule that blocks the merge.
- Every change has a smoke test that a human can run, written in PowerShell. Post its result on the issue
  before the review and after the merge.
- Issue statuses have a matching `status:` label, which a workflow sets. Never set it by hand.
- On a maintainer's machine, agents use GitHub as the MSCKite App (`msckite-app[bot]`), with a
  token limited to this repository; see
  [agent identity](https://github.com/msckite/az-platform-kite-agent/blob/main/docs/contributors/agent-identity.md).
  Start the session from this repository with a checkout of MSCKite Agent next to it:
  `& ../az-platform-kite-agent/scripts/Start-Agent.ps1 -Repository az-platform-kite`. The App has no
  permission for workflows, so a human pushes changes to `.github/workflows`.
- The [agent container](./.devcontainer/agent/README.md) signs in as the user account
  `msckite-agent`, the machine account of this repository only; consumers of `kite-container` use their own.
  Its token has no permission for workflows either. The
  [sandbox maintainer tests](./.claude/skills/sandbox-maintainer-tests/SKILL.md) need your own Azure and GitHub
  sign-in, so run them on the host, not in this container.

Install the plugin once; it then applies to all your repositories. `.claude/settings.json` names the
`msckite` marketplace that holds it.

```powershell
claude plugin install kite-workflow@msckite
```

## Checks

Run these before opening a pull request:

```powershell
Invoke-psake ./build.ps1 -taskList Test        # expect 144 passed, 3 skipped
./platyps.ps1 -Mode Test
Invoke-ScriptAnalyzer -Path . -Recurse -Settings ./scripts/PSScriptAnalyzerSettings.psd1
npx markdownlint-cli "**/*.md"
```

> [!IMPORTANT]
> Never `Import-Module` the module DLL in the terminal you build in; the session keeps the DLL
> locked and the next build fails. Load it in a separate process instead, for example when
> regenerating help:
>
> ```powershell
> pwsh -NoProfile -Command 'Import-Module ./src/bin/Debug/netstandard2.0/MSCKite.Azure.Platform.dll; ./platyps.ps1 -Mode Update'
> ```

Help is generated from Markdown with PlatyPS, not from C# doc comments. After changing a cmdlet's
parameters or description, update the help as described in
[docs/contributors/help-authoring.md](./docs/contributors/help-authoring.md) and commit the regenerated files.

## Conventions

- File format and style follow `.vscode/settings.json`: UTF-8 without BOM, LF line endings (see
  [docs/contributors/line-endings.md](./docs/contributors/line-endings.md)), four spaces in PowerShell and C#, two spaces in
  JSON, JSONC and YAML. Naming rules are in [CONTRIBUTING.md](./CONTRIBUTING.md#formatting-guidelines).
- Windows with Git Bash has no Python. Use PowerShell or your editor tooling for scripted edits.
- Write docs, templates, skills and comments for the current state only, without notes about former names
  or behavior (such as "replaces X"). The [upgrade path](./docs/consumers/upgrade-path/README.md) and
  release notes are where changes between versions belong.
- Split work into logical commits. Commit and pull request titles are Conventional Commits:
  `<type>: <Capitalized summary>` (for example `fix: Make platyps Update idempotent`). Pull requests
  are squash-merged and the pull request title becomes the commit title on `main`.
- Fill in [.github/pull_request_template.md](./.github/pull_request_template.md).

## Rules that must not be broken

- The files in `templates/` are **starter samples**. Consumers copy them (`Get-PlatformTemplate`,
  `New-PlatformWorkflow`) and own their copies. Do not replace copies with cross-repo
  `uses: msckite/az-platform-kite/...@vX` references.
- Publishing a GitHub Release publishes the module to the PowerShell Gallery and cannot be undone.
  Do not create releases or tags without explicit approval from a maintainer.
- Do not push to `main`; open a pull request for a maintainer to review.
