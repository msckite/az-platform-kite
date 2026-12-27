#Requires -Version 7.0
<#
.SYNOPSIS
    Runs the maintainer tests of Azure Platform Kite unattended.

.DESCRIPTION
    Parts:

    - local     Build, Pester tests, help test, script analysis and Markdown lint of this repository.
    - clean-up  Removes the sandbox from Azure and Entra: its resource groups, Entra groups and subscription roles.
                Deleting the repository stays a manual step. Not part of all.
    - setup     Creates the sandbox from nothing: repository, configuration, platform, labels and pipelines from this
                checkout, and releases them to prd. Not part of all.
    - update    Applies this checkout to the existing sandbox: Set-PlatformProject, labels, and the changed pipeline files
                and module version through a pull request. Not part of all.
    - verify    Read-only comparison of the sandbox repository, Azure and Entra with the sandbox configuration.
    - status-labels
                Takes a test issue in the sandbox through its statuses, expects the status label to follow, merges the
                test pull request it created for that and deletes the test branch. Optional: needs the label workflow and
                the status labels in the sandbox. Not part of all or e2e.
    - release-flow
                Takes a test change in the sandbox through CI, stg, the infra and workload release pull requests and
                prd, merging the pull requests on the way. Leaves new releases and deployments behind. Not part of all.
    - prd-lock  Tries to reach prd from a branch and from an unmerged tag in the sandbox, expects both to be blocked,
                and deletes the test branch and tag.
    - clone     Clones the sandbox into the folder next to this repository, or brings a clone of it up to date, and
                checks that it is at the sandbox's main. Not part of all.

    e2e is the end-to-end test in two runs, since deleting the repository is a manual step. While the repository
    exists it runs clean-up. Without one it runs setup, verify, release-flow, prd-lock and clone, and stops
    after the first part that fails.

    Exit code 0 means no check failed, 1 means at least one failed, 2 means the run could not start.

.PARAMETER Part
    One or more of local, clean-up, setup, update, verify, status-labels, release-flow, prd-lock, clone, or all (the
    default). Separate several with commas. 'all' is every part except clean-up, setup, update, status-labels,
    release-flow and clone, which only run when named. e2e chooses its own parts and is named alone.

.PARAMETER DryRun
    For clean-up, setup, update, status-labels, release-flow, prd-lock and clone: check the preconditions and report what would
    be created, changed or deleted, without changing anything in GitHub, Azure or Entra. setup also builds the module,
    creates the config set locally, previews Set-PlatformProject while a repository exists and copies the pipelines to a
    temporary folder. update also builds the module, previews Set-PlatformProject and lists the files it would merge. e2e does
    the dry run of clean-up while the repository exists, and of setup without one.

.PARAMETER BranchStrategy
    For setup, also within e2e: the branch strategy of the new sandbox, github (default) or release. The other parts
    follow the configuration of the sandbox.

.PARAMETER Subscriptions
    For setup, also within e2e: single (default) puts all resource groups in the prd subscription; multiple puts the
    platform, dev and prd resource groups in a subscription each, and with release stg in the dev one.

.PARAMETER KiteVersion
    For setup, also within e2e, and update: the released module version the sandbox's pipelines install, e.g. 4.0.0 or
    4.0.1-prev1. Defaults to the latest Kite release.

.EXAMPLE
    pwsh -NoProfile -File .claude/skills/sandbox-maintainer-tests/scripts/Invoke-SandboxTest.ps1 -Part local,verify
#>
[CmdletBinding()]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification = 'Progress and results are console output.')]
param(
    [string[]]$Part = 'all',

    [switch]$DryRun,

    [string]$KiteVersion,

    [ValidateSet('github', 'release')]
    [string]$BranchStrategy = 'github',

    [ValidateSet('multiple', 'single')]
    [string]$Subscriptions = 'single'
)

$ErrorActionPreference = 'Stop'
$WarningPreference = 'SilentlyContinue'
$PSNativeCommandUseErrorActionPreference = $false
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)

. "$PSScriptRoot/Common.ps1"
$script:SandboxBranchStrategy = $BranchStrategy
$script:SandboxSubscriptionLayout = $Subscriptions
. "$PSScriptRoot/Test-Local.ps1"
. "$PSScriptRoot/Test-CleanUp.ps1"
. "$PSScriptRoot/Test-Setup.ps1"
. "$PSScriptRoot/Test-Update.ps1"
. "$PSScriptRoot/Test-Verify.ps1"
. "$PSScriptRoot/Test-StatusLabels.ps1"
. "$PSScriptRoot/Test-ReleaseFlow.ps1"
. "$PSScriptRoot/Test-PrdLock.ps1"
. "$PSScriptRoot/Test-Clone.ps1"
. "$PSScriptRoot/Test-EndToEnd.ps1"

# 'pwsh -File' passes 'local,verify' as one string. The order here is the run order: prd-lock leaves a failed
# release run behind, so it comes after verify and release-flow.
$allParts = 'local', 'clean-up', 'setup', 'update', 'verify', 'status-labels', 'release-flow', 'prd-lock', 'clone'
# These delete, create or change the sandbox, or release and deploy for real, or write the local clone, so 'all' leaves
# them out. status-labels is optional: the label workflow comes from the kite-workflow plugin
$namedOnlyParts = @('clean-up', 'setup', 'update', 'status-labels', 'release-flow', 'clone')
$requested = @($Part -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
$unknown = @($requested | Where-Object { $_ -notin $allParts -and $_ -notin 'all', 'e2e' })
if ($unknown) {
    Write-Host "Unknown part '$($unknown -join "', '")'. Choose from: $($allParts -join ', '), all, e2e."
    exit 2
}
$isEndToEnd = $requested -contains 'e2e'
if ($isEndToEnd -and $requested.Count -gt 1) {
    Write-Host "Name 'e2e' alone: it chooses its own parts."
    exit 2
}
$selected = @($allParts | Where-Object { $requested -contains $_ -or ($requested -contains 'all' -and $_ -notin $namedOnlyParts) })

$repositoryRoot = (Resolve-Path "$PSScriptRoot/../../../..").Path
$context = $null
$preflightFailed = $false
$runDryRun = [bool]$DryRun
$runKiteVersion = $KiteVersion

if ($isEndToEnd) {
    $script:CurrentPart = 'e2e'
    Write-Host '=== e2e'
    try {
        $null = Invoke-Gh -Arguments @('auth', 'status')
        $plan = Get-EndToEndPlan -RepositoryExists ([bool](Get-SandboxRepository)) -DryRun:$runDryRun
    } catch {
        Add-Result -Status FAIL -Check 'Sandbox preflight' -Detail $_.Exception.Message
        Write-Host 'No part ran.'
        exit 2
    }
    $selected = @($allParts | Where-Object { $_ -in $plan.Part })
    Write-Host "Parts of this run: $($selected -join ', ')"
}

try {
    foreach ($name in $selected) {
        $script:CurrentPart = $name
        Write-Host "=== $name"

        # A later part of the end-to-end test would act on a sandbox that isn't what it expects
        if ($isEndToEnd -and ($script:Results | Where-Object Status -EQ 'FAIL')) {
            Add-Result -Status SKIP -Check $name -Detail 'not run, since an earlier part failed'
            continue
        }

        if ($name -eq 'local') {
            Invoke-LocalTest -RepositoryRoot $repositoryRoot
            continue
        }

        # These have their own preflight, since they also run when the sandbox is only partly there or gone
        if ($name -in 'clean-up', 'setup') {
            Invoke-CheckGroup -Name $name -Script {
                if ($name -eq 'clean-up') {
                    Invoke-CleanUpTest -RepositoryRoot $repositoryRoot -DryRun:$runDryRun
                } else {
                    Invoke-SetupTest -RepositoryRoot $repositoryRoot -KiteVersion $runKiteVersion -DryRun:$runDryRun
                }
            }
            $context = $null
            continue
        }

        if (-not $context) {
            try {
                $context = Get-SandboxContext
            } catch {
                Add-Result -Status FAIL -Check 'Sandbox preflight' -Detail $_.Exception.Message
                # In the end-to-end test setup has run by now, and the loop records the remaining parts
                if ($isEndToEnd) { continue }
                Write-Host 'The sandbox parts did not run.'
                $preflightFailed = $true
                break
            }
        }

        Invoke-CheckGroup -Name $name -Script {
            if ($isEndToEnd) { Wait-SandboxIdle }
            switch ($name) {
                'update' { Invoke-UpdateTest -Context $context -RepositoryRoot $repositoryRoot -KiteVersion $runKiteVersion -DryRun:$runDryRun }
                'verify' { Invoke-VerifyTest -Context $context }
                'status-labels' { Invoke-StatusLabelTest -Context $context -RepositoryRoot $repositoryRoot -DryRun:$runDryRun }
                'release-flow' { Invoke-ReleaseFlowTest -Context $context -DryRun:$runDryRun }
                'prd-lock' { Invoke-PrdLockTest -Context $context -DryRun:$runDryRun }
                'clone' { Invoke-CloneTest -RepositoryRoot $repositoryRoot -DryRun:$runDryRun }
            }
        }
        # Later parts read the configuration the update left on main
        if ($name -eq 'update') { $context = $null }
    }
} finally {
    Restore-AzureContext
}

if ($isEndToEnd -and $plan.Remaining) {
    $script:CurrentPart = 'e2e'
    Add-Result -Status SKIP -Check 'The end-to-end test is not complete' -Detail $plan.Remaining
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
