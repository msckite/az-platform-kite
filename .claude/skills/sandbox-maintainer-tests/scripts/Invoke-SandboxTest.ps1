#Requires -Version 7.0
<#
.SYNOPSIS
    Runs the maintainer tests of Azure Platform Kite unattended.

.DESCRIPTION
    Parts:

    - local     Build, Pester tests, help test, script analysis and Markdown lint of this repository.
    - clean-up  Removes the sandbox from Azure and Entra: its resource groups, Entra groups and subscription roles.
                Deleting the repository stays a manual step. Not part of all.
    - verify    Read-only comparison of the sandbox repository, Azure and Entra with the sandbox configuration.
    - status-labels
                Takes a test issue in the sandbox through its statuses, expects the status label to follow, merges the
                test pull request it created for that and deletes the test branch.
    - release-flow
                Takes a test change in the sandbox through CI, stg, the infra and workload release pull requests and
                prd, merging the pull requests on the way. Leaves new releases and deployments behind. Not part of all.
    - prd-lock  Tries to reach prd from a branch and from an unmerged tag in the sandbox, expects both to be blocked,
                and deletes the test branch and tag.

    Exit code 0 means no check failed, 1 means at least one failed, 2 means the run could not start.

.PARAMETER Part
    One or more of local, clean-up, verify, status-labels, release-flow, prd-lock, or all (the default). Separate
    several with commas. 'all' is every part except clean-up and release-flow, which only run when named.

.PARAMETER DryRun
    For clean-up, status-labels, release-flow and prd-lock: check the preconditions and report what would be created
    or deleted, without changing anything.

.EXAMPLE
    pwsh -NoProfile -File .claude/skills/sandbox-maintainer-tests/scripts/Invoke-SandboxTest.ps1 -Part local,verify
#>
[CmdletBinding()]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification = 'Progress and results are console output.')]
param(
    [string[]]$Part = 'all',

    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
$WarningPreference = 'SilentlyContinue'
$PSNativeCommandUseErrorActionPreference = $false
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)

. "$PSScriptRoot/Common.ps1"
. "$PSScriptRoot/Test-Local.ps1"
. "$PSScriptRoot/Test-CleanUp.ps1"
. "$PSScriptRoot/Test-Verify.ps1"
. "$PSScriptRoot/Test-StatusLabels.ps1"
. "$PSScriptRoot/Test-ReleaseFlow.ps1"
. "$PSScriptRoot/Test-PrdLock.ps1"

# 'pwsh -File' passes 'local,verify' as one string. The order here is the run order: prd-lock leaves a failed
# release run behind, so it comes after verify and release-flow.
$allParts = 'local', 'clean-up', 'verify', 'status-labels', 'release-flow', 'prd-lock'
# These delete the sandbox's resources, or release and deploy for real, so 'all' leaves them out
$namedOnlyParts = @('clean-up', 'release-flow')
$requested = @($Part -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
$unknown = @($requested | Where-Object { $_ -notin $allParts -and $_ -ne 'all' })
if ($unknown) {
    Write-Host "Unknown part '$($unknown -join "', '")'. Choose from: $($allParts -join ', '), all."
    exit 2
}
$selected = @($allParts | Where-Object { $requested -contains $_ -or ($requested -contains 'all' -and $_ -notin $namedOnlyParts) })

$repositoryRoot = (Resolve-Path "$PSScriptRoot/../../../..").Path
$context = $null
$preflightFailed = $false
$runDryRun = [bool]$DryRun

foreach ($name in $selected) {
    $script:CurrentPart = $name
    Write-Host "=== $name"

    if ($name -eq 'local') {
        Invoke-LocalTest -RepositoryRoot $repositoryRoot
        continue
    }

    # Has its own preflight, since it also runs when the sandbox is only partly there or already gone
    if ($name -eq 'clean-up') {
        Invoke-CheckGroup -Name $name -Script { Invoke-CleanUpTest -DryRun:$runDryRun }
        $context = $null
        continue
    }

    if (-not $context) {
        try {
            $context = Get-SandboxContext
        } catch {
            Add-Result -Status FAIL -Check 'Sandbox preflight' -Detail $_.Exception.Message
            Write-Host 'The sandbox parts did not run.'
            $preflightFailed = $true
            break
        }
    }

    Invoke-CheckGroup -Name $name -Script {
        switch ($name) {
            'verify' { Invoke-VerifyTest -Context $context }
            'status-labels' { Invoke-StatusLabelTest -Context $context -RepositoryRoot $repositoryRoot -DryRun:$runDryRun }
            'release-flow' { Invoke-ReleaseFlowTest -Context $context -DryRun:$runDryRun }
            'prd-lock' { Invoke-PrdLockTest -Context $context -DryRun:$runDryRun }
        }
    }
}

Write-Host '=== summary'
foreach ($group in $script:Results | Group-Object Part) {
    $counts = foreach ($status in 'PASS', 'FAIL', 'WARN', 'SKIP') {
        "$(@($group.Group | Where-Object Status -EQ $status).Count) $($status.ToLowerInvariant())"
    }
    Write-Host "$($group.Name): $($counts -join ', ')"
}

$failed = @($script:Results | Where-Object Status -EQ 'FAIL')
foreach ($result in $failed) { Write-Host "FAIL  [$($result.Part)] $($result.Check)" }

if ($preflightFailed) { exit 2 }
if ($failed) { exit 1 }
exit 0
