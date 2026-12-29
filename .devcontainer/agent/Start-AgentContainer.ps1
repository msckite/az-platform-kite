#Requires -Version 7.2
<#
.SYNOPSIS
Starts the agent container of this repository and opens Claude Code in it.

.DESCRIPTION
Run this from your own terminal. On first use it asks you to sign in to gh inside the container with the token
of msckite-agent. It opens Claude Code only when every isolation check passes.

.PARAMETER Stop
Stops the container. The volumes with the clone and the sign-ins are kept.

.PARAMETER Rebuild
Replaces the container, to apply a change in this folder. The volumes are kept.
#>
[CmdletBinding()]
param(
    [switch]$Stop,
    [switch]$Rebuild
)

$ErrorActionPreference = 'Stop'

# One container per repository, whichever checkout you start it from
$label = 'kite-agent=msckite.az-platform-kite'

foreach ($command in @('docker') + $(if (-not $Stop) { 'devcontainer' })) {
    if (-not (Get-Command $command -ErrorAction SilentlyContinue)) {
        throw "'$command' is not installed. See README.md in $PSScriptRoot."
    }
}

if ($Stop) {
    $containers = @(docker ps --quiet --filter "label=$label")
    if ($LASTEXITCODE) { throw 'Docker does not respond. Is Docker Desktop running?' }
    if (-not $containers) {
        Write-Host 'The container is not running.'
        return
    }
    docker stop @containers | Out-Null
    if ($LASTEXITCODE) { throw 'The container did not stop.' }
    Write-Host 'The container is stopped.'
    return
}

$root = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '../..')).Path
$target = @(
    '--workspace-folder', $root
    '--config', (Join-Path $PSScriptRoot 'devcontainer.json')
    '--id-label', $label
)

$up = $target + $(if ($Rebuild) { '--remove-existing-container' })
devcontainer up @up
if ($LASTEXITCODE) { throw 'The container did not start. Is Docker Desktop running?' }

devcontainer exec @target gh auth status --hostname github.com *> $null
if ($LASTEXITCODE) {
    Write-Host @'

Sign the container in with the fine-grained token of msckite-agent:
- choose "Paste an authentication token", never the web browser, which can sign in as you
- answer No when gh asks to authenticate Git with your GitHub credentials

'@
    devcontainer exec @target gh auth login --hostname github.com --git-protocol https
    if ($LASTEXITCODE) { throw 'The sign-in failed.' }
}

devcontainer exec @target bash /usr/local/share/kite-agent/clone.sh
if ($LASTEXITCODE) { throw 'The clone or restore failed. Does the token cover this repository?' }

devcontainer exec @target claude plugin marketplace update msckite
if (-not $LASTEXITCODE) { devcontainer exec @target claude plugin update kite-workflow@msckite }
if ($LASTEXITCODE) { Write-Warning 'kite-workflow was not updated. The installed version is used.' }

devcontainer exec @target bash /usr/local/share/kite-agent/test-isolation.sh
if ($LASTEXITCODE) { throw 'An isolation check failed, so Claude Code was not started.' }

devcontainer exec @target claude
