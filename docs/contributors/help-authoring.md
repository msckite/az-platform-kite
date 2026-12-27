<!-- omit from toc -->
# Help Authoring Workflow

Azure Platform Kite is a **binary** PowerShell module, so `Get-Help` never reads the C# XML doc
comments on cmdlet classes, those only help IntelliSense and readers of the source. Instead,
`Get-Help` reads a compiled MAML file (`MSCKite.Azure.Platform.dll-Help.xml`) that must be
generated from Markdown source and shipped in an `en-US` folder next to the module DLL.

That Markdown-to-MAML pipeline is provided by
[Microsoft.PowerShell.PlatyPS](https://learn.microsoft.com/en-us/powershell/utility-modules/platyps/overview)
and is wrapped by [`platyps.ps1`](../../platyps.ps1) in this repository.

<!-- omit from toc -->
## Table of Contents
- [Modes](#modes)
- [Recurring workflow](#recurring-workflow)
- [Update the help with a workflow](#update-the-help-with-a-workflow)
- [Placeholders](#placeholders)
- [File layout](#file-layout)

## Modes

`platyps.ps1` runs one of four stages via `-Mode`:

| Mode | Requires module loaded | Purpose |
| --- | --- | --- |
| `New` | Yes | Generates Markdown for cmdlets that don't have a file yet under `./docs/MSCKite.Azure.Platform`. Pass `-Command <Name>` to scope it to specific new cmdlets. |
| `Update` | Yes | Refreshes existing Markdown files (and the module page) to reflect parameter/output changes on already-documented cmdlets. |
| `Test` | No | Validates the Markdown files and fails if PlatyPS reports diagnostics, or any `{{ }}` placeholder is still unresolved. |
| `Publish` | No | Converts the Markdown files to MAML and writes `en-US\MSCKite.Azure.Platform.dll-Help.xml`. |

`New` and `Update` reflect over the *loaded* module to discover cmdlets/parameters/output types,
so build the module first, then run `platyps.ps1` in a PowerShell session that has the built DLL
imported. Never import it in the terminal you build in: that session keeps the DLL locked, and the
next build fails (see [CONTRIBUTING.md](../../CONTRIBUTING.md#building-and-testing-locally)). Use one of:

- **A separate `pwsh` process** that imports the DLL, runs the mode, and exits, which releases the
  lock straight away:

  ```powershell
  pwsh -NoProfile -Command 'Import-Module ./src/bin/Debug/netstandard2.0/MSCKite.Azure.Platform.dll; ./platyps.ps1 -Mode Update'
  ```

- **The debug terminal**: start the **PowerShell cmdlets: pwsh** launch configuration (`F5`), which
  builds the module and opens a terminal with it imported, run `./platyps.ps1 -Mode Update` there,
  and stop debugging (`Shift+F5`) when you're done.

`Test` and `Publish` read only the Markdown files, so run them in any terminal.

## Recurring workflow

Use PlatyPS 1.0.3, the version of the [help workflow](#update-the-help-with-a-workflow): another version
can produce different output.

```powershell
Install-Module -Name Microsoft.PowerShell.PlatyPS -RequiredVersion 1.0.3 -Scope CurrentUser
```

PowerShell loads the newest installed version by itself. If you have a newer one, run
`Import-Module Microsoft.PowerShell.PlatyPS -RequiredVersion 1.0.3` before `platyps.ps1`, also inside the
`pwsh -NoProfile -Command` calls below.

Follow this sequence whenever a cmdlet is added or changed:

```powershell
# 1. Build the module (or in VS Code: Tasks: Run Build Task > Build)
Invoke-psake ./build.ps1 -taskList Build

# 2. Only for brand-new cmdlets: generate their Markdown in a separate process that loads the module
pwsh -NoProfile -Command 'Import-Module ./src/bin/Debug/netstandard2.0/MSCKite.Azure.Platform.dll; ./platyps.ps1 -Mode New'

# 3. Refresh Markdown for changed cmdlets, the same way
pwsh -NoProfile -Command 'Import-Module ./src/bin/Debug/netstandard2.0/MSCKite.Azure.Platform.dll; ./platyps.ps1 -Mode Update'

# 4. Ask Copilot (or edit manually) to fill in any {{ }} placeholders flagged by step 3

# 5. Validate before publishing
./platyps.ps1 -Mode Test

# 6. Generate en-US\MSCKite.Azure.Platform.dll-Help.xml
./platyps.ps1 -Mode Publish

# 7. Copy the published help into the build output
Invoke-psake ./build.ps1 -taskList Build
```

Every step runs in the same terminal: the module is only ever imported by the short-lived `pwsh`
processes in steps 2 and 3, so the build in step 7 never finds the DLL locked.

## Update the help with a workflow

The workflow [Update the compiled help](../../.github/workflows/update-help.yaml) regenerates
`src/en-US/MSCKite.Azure.Platform.dll-Help.xml` from the Markdown on `main` and, when the file
changes, opens a pull request as `msckite-agent[bot]`. It does not update the Markdown itself. Start it
in the **Actions** tab, or with:

```powershell
gh workflow run update-help.yaml
```

The workflow rebuilds the branch `agent/update-help` on every run that finds a change, and updates the
pull request that is already open. Don't commit to that branch: the next run overwrites it. When the
help on `main` is up to date, the run does nothing, and an older pull request stays open until you
close it.

It uses PlatyPS 1.0.3. Change the version in the workflow and in this guide in its own pull request,
together with the regenerated file.

The pull request job runs in the environment `kite-agent-app`, which is limited to `main` and holds:

| Name | Kind | Value |
| --- | --- | --- |
| `KITE_AGENT_CLIENT_ID` | Variable | Client ID of the MSCKite Agent App |
| `KITE_AGENT_APP_KEY` | Secret | A private key of the App that is used only here, so it can be revoked on its own |

The job asks for a token for this repository only, with write access to contents and pull requests.

## Placeholders

`Update-MarkdownCommandHelp` and `Update-MarkdownModuleFile` only ever *add* new content; they
never rewrite or remove existing prose. New content is inserted as a `{{ Fill in ... }}`
placeholder. `-Mode Update` reports any placeholders it finds, and `-Mode Test` fails the script
if one is still present, so nothing incomplete reaches `-Mode Publish`.

`-Mode Test` also fails when a cmdlet listed in `CmdletsToExport` of `src/MSCKite.Azure.Platform.psd1`
has no Markdown file in `docs/MSCKite.Azure.Platform/` or no entry on the module page. Run
`-Mode New` for a new cmdlet, then add its entry to `MSCKite.Azure.Platform.md` by hand.

PlatyPS itself isn't idempotent: every `Update` run repeats parameter descriptions, adds a BOM
and CRLF line endings, and bumps `ms.date`. After PlatyPS runs, `-Mode Update` normalizes each file
(one description copy, UTF-8 without BOM, LF) and restores the original file, `ms.date` included,
when nothing else changed. A repeat run on an up-to-date set of files therefore changes nothing.

## File layout

- `docs/MSCKite.Azure.Platform/*.md`: source of truth, hand-edited Markdown help per cmdlet plus
  the module page. Follows the structure described in
  [Edit Markdown help files](https://learn.microsoft.com/en-us/powershell/utility-modules/platyps/step-2-edit-markdown-help).
- `src/en-US/MSCKite.Azure.Platform.dll-Help.xml`: generated MAML output of `-Mode Publish`. Copied
  into the build output by an `ItemGroup` in
  [`MSCKite.Azure.Platform.csproj`](../../src/MSCKite.Azure.Platform.csproj).
