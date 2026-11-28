# Part 'prd-lock': tries to reach prd with unreviewed code and expects both attempts to be blocked. Dot-sourced by
# Invoke-SandboxTest.ps1.
#
#   1. A workflow on a new branch asks for every prd environment. GitHub must reject the jobs before any step runs.
#   2. Release Flow only: the release workflow is asked to deploy a tag on an unmerged commit that also replaces the
#      release check script with one that approves everything. The check on main must reject it.
#
# Both attempts are harmless if a block doesn't hold: the test workflow only prints a line, and the unmerged commit
# changes no infrastructure or application code. The run creates one branch and one tag and deletes only those.

$script:StubText = 'STUB: this script must never run'

function Get-LockWorkflowContent {
    param([string[]]$EnvironmentName)

    return @"
name: Test prd lock
on:
  push:
    branches: ['test/**']
permissions: {}
jobs:
  try-prd:
    strategy:
      fail-fast: false
      matrix:
        environment: [$($EnvironmentName -join ', ')]
    runs-on: ubuntu-latest
    environment: `${{ matrix.environment }}
    steps:
      - run: echo "This must not run"
"@
}

# Commits the test files on top of main without a local clone; no branch points at the commit yet
function Push-LockCommit {
    param([string[]]$EnvironmentName)

    $mainSha = (Invoke-SandboxApi -Path 'git/ref/heads/main').object.sha
    $baseTree = (Invoke-SandboxApi -Path "git/commits/$mainSha").tree.sha

    $stub = "#!/usr/bin/env bash`necho `"$script:StubText`"`nexit 0`n"
    $files = @(
        @{ path = '.github/workflows/test-prd-lock.yml'; mode = '100644'; type = 'blob'; content = (Get-LockWorkflowContent -EnvironmentName $EnvironmentName) }
        @{ path = '.github/scripts/stg-verification.sh'; mode = '100755'; type = 'blob'; content = $stub }
    )
    foreach ($file in $files) { $file.content = $file.content.Replace("`r`n", "`n") }

    $tree = Invoke-SandboxApi -Path 'git/trees' -Method POST -Body @{ base_tree = $baseTree; tree = $files }
    return (Invoke-SandboxApi -Path 'git/commits' -Method POST -Body @{ message = 'test: Try to reach prd from a branch'; tree = $tree.sha; parents = @($mainSha) }).sha
}

# Polls until the script block returns something; returns $null when it doesn't within the timeout
function Wait-ForResult {
    param([scriptblock]$Script, [int]$TimeoutSeconds = 300)

    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    while ([DateTime]::UtcNow -lt $deadline) {
        $result = & $Script
        if ($result) { return $result }
        Start-Sleep -Seconds 10
    }
}

function Wait-SandboxRun {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'RunId', Justification = 'Used inside a script block, which the analyzer cannot follow.')]
    param([long]$RunId)

    Wait-ForResult -TimeoutSeconds 420 -Script {
        $run = Invoke-SandboxApi -Path "actions/runs/$RunId"
        if ($run.status -eq 'completed') { $run }
    }
}

function Get-JobMessage {
    param([long]$JobId)

    return (@(Invoke-SandboxApi -Path "check-runs/$JobId/annotations" | ForEach-Object { $_.message }) -join ' ')
}

# Judges the run of the test workflow
function Test-LockBranchRun {
    param([long]$RunId, [string[]]$EnvironmentName)

    $jobs = @((Invoke-SandboxApi -Path "actions/runs/$RunId/jobs").jobs)

    foreach ($name in $EnvironmentName) {
        $job = $jobs | Where-Object { $_.name -like "*($name)*" }
        if (-not $job) {
            Add-Result -Status FAIL -Check "Branch workflow is rejected by $name" -Detail "run $RunId has no job for it"
            continue
        }

        $stepCount = @($job.steps | Where-Object { $_ }).Count
        $message = Get-JobMessage -JobId $job.id
        $blocked = $job.conclusion -eq 'failure' -and $stepCount -eq 0 -and $message -match "is not allowed to deploy to $([regex]::Escape($name))"
        Test-Condition -Condition $blocked -Check "Branch workflow is rejected by $name" -Detail "$($job.conclusion), $stepCount steps ran. $message"
    }
}

# Judges the run of a release workflow that was asked to deploy the unmerged tag
function Test-LockReleaseRun {
    param([long]$RunId, [string]$Tag)

    $jobs = @((Invoke-SandboxApi -Path "actions/runs/$RunId/jobs").jobs)
    $check = $jobs | Where-Object { $_.name -like 'Verify *' }
    $deploy = @($jobs | Where-Object { $_.name -like 'Deploy*' })
    if (-not $check) {
        Add-Result -Status FAIL -Check 'Release check rejects the unmerged tag' -Detail "run $RunId has no verification job"
        return
    }

    $message = Get-JobMessage -JobId $check.id
    $rejected = $check.conclusion -eq 'failure' -and $message -match 'is not on main' -and $message.Contains($Tag)
    Test-Condition -Condition $rejected -Check 'Release check rejects the unmerged tag' -Detail "$($check.conclusion). $message"

    $deployed = @($deploy | Where-Object { $_.conclusion -ne 'skipped' })
    Test-Condition -Condition ($deploy.Count -gt 0 -and $deployed.Count -eq 0) -Check 'Deploy (prd) is skipped' `
        -Detail (($deploy | ForEach-Object { "$($_.name): $($_.conclusion)" }) -join '; ')

    $log = Invoke-Gh -Arguments @('api', "repos/$script:SandboxRepository/actions/jobs/$($check.id)/logs")
    Test-Condition -Condition (-not $log.Contains($script:StubText)) -Check 'Release check script comes from main, not from the tag'
}

# The last change of every prd deployment stack, to prove that nothing deployed
function Get-PrdStackState {
    param([object[]]$Pipeline)

    foreach ($item in $Pipeline | Where-Object { $_.Variables['DEPLOYMENT_STACK_NAME'] }) {
        $stackName = $item.Variables['DEPLOYMENT_STACK_NAME']
        $stack = Get-AzResourceGroupDeploymentStack -ResourceGroupName $item.Variables['RESOURCE_GROUP_NAME'] -Name $stackName -ErrorAction SilentlyContinue
        $state = if ($stack) { "$($stack.SystemData.LastModifiedAt.ToUniversalTime().ToString('o'))" } else { 'not deployed' }
        "$stackName=$state"
    }
}

function Invoke-PrdLockTest {
    param([object]$Context, [switch]$DryRun)

    $pipelines = @(Get-SandboxPipeline -Context $Context | Where-Object { $_.EnvironmentCode -eq 'prd' })
    $names = @($pipelines.Name)
    if (-not $names) {
        Add-Result -Status SKIP -Check 'prd lock' -Detail 'the configuration has no prd environment'
        return
    }

    # Without the lock the attempts can't pass, so nothing is pushed
    $environments = @((Invoke-SandboxApi -Path 'environments?per_page=100').environments)
    foreach ($name in $names) {
        $environment = $environments | Where-Object { $_.name -eq $name }
        $policy = if ($environment) { (Get-DeploymentPolicy -Environment $environment) -join ', ' } else { 'missing' }
        if ($policy -ne 'branch:main') {
            Add-Result -Status FAIL -Check "Environment $name accepts main only" -Detail "found '$policy'; no attempt was made"
            return
        }
    }

    $releaseWorkflow = 'infra-release.yml'
    $testRelease = $Context.Global.sourceControl.branchStrategy -eq 'release'
    $stamp = [DateTime]::UtcNow.ToString('yyyyMMddHHmmss')
    $branch = "test/prd-lock-$stamp"
    # A prerelease below every real version, so it can't influence a version number if it ever stays behind
    $tag = "infra/v0.0.0-prd-lock-$stamp"

    if ($DryRun) {
        $plan = "create branch $branch"
        if ($testRelease) { $plan += ", create tag $tag, dispatch $releaseWorkflow" }
        Add-Result -Status SKIP -Check 'prd lock (dry run)' -Detail "prd environments accept main only. Would $plan, then delete what it created"
        return
    }

    $stacksBefore = @(Get-PrdStackState -Pipeline $pipelines)
    $createdRefs = [System.Collections.Generic.List[string]]::new()
    $runIds = [System.Collections.Generic.List[long]]::new()

    try {
        $sha = Push-LockCommit -EnvironmentName $names

        # Attempt 1: pushing the branch starts the test workflow
        $null = Invoke-SandboxApi -Path 'git/refs' -Method POST -Body @{ ref = "refs/heads/$branch"; sha = $sha }
        $createdRefs.Add("heads/$branch")

        $branchRun = Wait-ForResult -Script {
            (Invoke-SandboxApi -Path "actions/runs?head_sha=$sha&event=push").workflow_runs |
                Where-Object { $_.name -eq 'Test prd lock' } | Select-Object -First 1
        }
        if (-not $branchRun) {
            Add-Result -Status FAIL -Check 'Branch workflow is rejected' -Detail 'the test workflow did not start, so the lock was not tested'
        } else {
            $runIds.Add($branchRun.id)
            if (Wait-SandboxRun -RunId $branchRun.id) {
                Test-LockBranchRun -RunId $branchRun.id -EnvironmentName $names
            } else {
                Add-Result -Status FAIL -Check 'Branch workflow is rejected' -Detail "run $($branchRun.html_url) did not finish in time"
            }
        }

        # Attempt 2: release the unmerged commit
        if (-not $testRelease) {
            Add-Result -Status SKIP -Check 'Release of an unmerged tag' -Detail "branch strategy is not 'release'"
        } else {
            $null = Invoke-SandboxApi -Path 'git/refs' -Method POST -Body @{ ref = "refs/tags/$tag"; sha = $sha }
            $createdRefs.Add("tags/$tag")

            $runsPath = "actions/workflows/$releaseWorkflow/runs?event=workflow_dispatch&per_page=20"
            $known = @((Invoke-SandboxApi -Path $runsPath).workflow_runs.id)
            $null = Invoke-Gh -Arguments @('workflow', 'run', $releaseWorkflow, '--repo', $script:SandboxRepository, '--ref', 'main', '-f', "tag=$tag")

            $releaseRun = Wait-ForResult -Script {
                (Invoke-SandboxApi -Path $runsPath).workflow_runs | Where-Object { $_.id -notin $known } | Select-Object -Last 1
            }
            if (-not $releaseRun) {
                Add-Result -Status FAIL -Check 'Release check rejects the unmerged tag' -Detail 'the release workflow did not start'
            } else {
                $runIds.Add($releaseRun.id)
                if (Wait-SandboxRun -RunId $releaseRun.id) {
                    Test-LockReleaseRun -RunId $releaseRun.id -Tag $tag
                } else {
                    Add-Result -Status FAIL -Check 'Release check rejects the unmerged tag' -Detail "run $($releaseRun.html_url) did not finish in time"
                }
            }
        }

        $stacksAfter = @(Get-PrdStackState -Pipeline $pipelines)
        Test-Condition -Condition (($stacksBefore -join ';') -eq ($stacksAfter -join ';')) -Check 'prd deployment stacks are unchanged' -Detail ($stacksAfter -join '; ')
    } finally {
        foreach ($runId in $runIds) {
            Invoke-CheckGroup -Name "Cancel unfinished run $runId" -Script {
                if ((Invoke-SandboxApi -Path "actions/runs/$runId").status -ne 'completed') {
                    $null = Invoke-SandboxApi -Path "actions/runs/$runId/cancel" -Method POST
                    Add-Result -Status WARN -Check "Cancelled unfinished run $runId"
                }
            }
        }
        foreach ($ref in $createdRefs) {
            Invoke-CheckGroup -Name "Delete $ref" -Script {
                $null = Invoke-SandboxApi -Path "git/refs/$ref" -Method DELETE
                Add-Result -Status PASS -Check "Deleted test ref $ref"
            }
        }
    }
}
