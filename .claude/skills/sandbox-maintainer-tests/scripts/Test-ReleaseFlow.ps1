# Part 'release-flow': takes a change through Release Flow to prd, for infra and workload. Dot-sourced by
# Invoke-SandboxTest.ps1.
#
# It merges a test pull request that changes one marker file in each deliverable folder and waits for stg. It then
# merges the release pull requests that release-please opens for that change, infra first, and waits for prd. Each run
# leaves real releases and deployments in the sandbox.
#
# A release pull request is only merged when GitHub Actions opened it during this run, it lists the test change and it
# changes nothing but release bookkeeping files. The run stops at the first stage that fails. It never cancels a
# deployment, and leaves an unmerged release pull request open.

$script:ReleaseDeliverables = @(
    [pscustomobject]@{ Component = 'infra'; Folder = 'iac'; Marker = 'iac/sandbox-test/release-flow.txt' }
    [pscustomobject]@{ Component = 'workload'; Folder = 'src'; Marker = 'src/sandbox-test/release-flow.txt' }
)
$script:ReleasePleaseWorkflow = 'release-please.yml'
$script:ReleaseManifestPath = '.github/release-please/manifest.json'
$script:DeploymentTimeoutSeconds = 900

# What stands in the way of a run; empty when the sandbox is ready
function Get-ReleaseFlowProblem {
    param([object]$Context)

    $strategy = $Context.Global.sourceControl.branchStrategy
    $isReleaseFlow = $strategy -eq 'release'
    if (-not $isReleaseFlow -and $strategy -ne 'github') { "the branch strategy is '$strategy', not 'release' or 'github'" }
    if (-not $Context.Repository.allow_squash_merge) { 'squash merging is not allowed' }
    if ($isReleaseFlow -and -not (Invoke-SandboxApi -Path 'actions/permissions/workflow').can_approve_pull_request_reviews) {
        'GitHub Actions may not create pull requests'
    }

    $deploying = @(
        if ($isReleaseFlow) { ".github/workflows/$script:ReleasePleaseWorkflow" }
        foreach ($item in $script:ReleaseDeliverables) {
            ".github/workflows/$($item.Component)-cd.yml"
            if ($isReleaseFlow) { ".github/workflows/$($item.Component)-release.yml" }
        }
    )
    $required = $deploying + @($script:ReleaseDeliverables | ForEach-Object { ".github/workflows/$($_.Component)-ci.yml" })
    $active = @((Invoke-SandboxApi -Path 'actions/workflows?per_page=100').workflows |
            Where-Object { $_.state -eq 'active' } | ForEach-Object { $_.path })
    $missing = @($required | Where-Object { $_ -notin $active })
    if ($missing) { "no active workflow on main: $($missing -join ', ')" }

    if ($isReleaseFlow) {
        # Without it, merging the infra release leaves the workload release pull request in conflict
        $configPath = '.github/release-please/config.json'
        if ((Get-SandboxFile -Path $configPath).'always-update' -ne $true) { "$configPath on main doesn't set 'always-update'" }

        # Merging a release that was already waiting would take someone else's changes to prd
        foreach ($pull in Get-ReleasePullRequest) { "release pull request #$($pull.number) is open" }
        $label = [uri]::EscapeDataString('autorelease: pending')
        $pending = @(Invoke-SandboxApi -Path "issues?state=all&labels=$label&per_page=100" | Where-Object { $_.number })
        foreach ($item in $pending) { "#$($item.number) is labelled 'autorelease: pending'" }
    }

    $runs = @((Invoke-SandboxApi -Path 'actions/runs?per_page=100').workflow_runs)
    foreach ($run in $runs | Where-Object { $_.status -ne 'completed' -and $_.path -in $deploying }) {
        "a run is still active: $($run.html_url)"
    }
}

# Waits for the run a push or pull request started on a commit and expects it to succeed; returns that run
function Test-CommitRun {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Sha', Justification = 'Used inside a script block, which the analyzer cannot follow.')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Trigger', Justification = 'Used inside a script block, which the analyzer cannot follow.')]
    param([string]$Workflow, [string]$Sha, [string]$Trigger, [string]$Check)

    $seen = @{}
    $run = Wait-ForResult -TimeoutSeconds $script:DeploymentTimeoutSeconds -Script {
        $path = "actions/workflows/$Workflow/runs?head_sha=$Sha&event=$Trigger"
        try {
            $seen.Run = (Invoke-SandboxApi -Path $path).workflow_runs | Select-Object -First 1
        } catch {
            # GitHub answers 404 for a new workflow until it has registered it, which can take until its first run
            if ($_.Exception.Message -notmatch 'HTTP 404') { throw }
        }
        if ($seen.Run.status -eq 'completed') { $seen.Run }
    }

    if (-not $run) {
        $detail = if ($seen.Run) { "not finished in time: $($seen.Run.html_url)" } else { "$Workflow did not start" }
        Add-Result -Status FAIL -Check $Check -Detail $detail
        return
    }
    Test-Condition -Condition ($run.conclusion -eq 'success') -Check $Check -Detail "$($run.conclusion), $($run.html_url)"
    if ($run.conclusion -eq 'success') { return $run }
}

# True when the staging deployment of the CD run is recorded on the commit
function Test-StagingStatus {
    param([string]$Component, [string]$Sha, [long]$RunId)

    $context = "kite/stg-$Component"
    $status = @(Invoke-SandboxApi -Path "commits/$Sha/statuses?per_page=100") |
        Where-Object { $_.context -ceq $context } | Select-Object -First 1
    $recorded = $status.state -eq 'success' -and "$($status.target_url)".EndsWith("/actions/runs/$RunId")
    Test-Condition -Condition $recorded -Check "$context is recorded on the merge commit" -Detail "state '$($status.state)', $($status.target_url)"
    return $recorded
}

# Merges the release pull request of a deliverable when it passes the safety checks. Returns the merge commit and the
# tag it releases, or nothing when it didn't merge
function Merge-ReleasePullRequest {
    param([object]$Deliverable, [datetime]$Since, [string]$ChangeSha)

    $component = $Deliverable.Component
    $check = "$component release pull request is merged"
    $branch = "release-please--branches--main--components--$component"
    $owner = ($script:SandboxRepository -split '/')[0]

    $pull = Wait-ForResult -TimeoutSeconds 120 -Script {
        @(Invoke-SandboxApi -Path "pulls?state=open&base=main&head=$($owner):$branch") |
            Where-Object { $_.number } | Select-Object -First 1
    }
    if (-not $pull) {
        Add-Result -Status FAIL -Check $check -Detail "no open pull request from $branch"
        return
    }

    $titlePattern = "^chore\(main\): release $component (\d+\.\d+\.\d+)$"
    $problems = @(
        if ($pull.user.login -cne 'github-actions[bot]') { "opened by $($pull.user.login)" }
        if ($pull.head.repo.full_name -cne $script:SandboxRepository) { "its branch is in $($pull.head.repo.full_name)" }
        if ($pull.created_at -lt $Since) { 'opened before this run' }
        if (-not "$($pull.body)".Contains($ChangeSha)) { "it doesn't list the test change" }
        if ($pull.title -cnotmatch $titlePattern) { "unexpected title '$($pull.title)'" }
    )
    if ($problems) {
        Add-Result -Status FAIL -Check $check -Detail "not merged: $($problems -join '; '), $($pull.html_url)"
        return
    }
    $tag = "$component/v$([regex]::Match($pull.title, $titlePattern).Groups[1].Value)"

    $allowed = $script:ReleaseManifestPath, "$($Deliverable.Folder)/CHANGELOG.md", "$($Deliverable.Folder)/version.txt"
    $sha = Merge-SandboxPullRequest -Number $pull.number -HeadSha $pull.head.sha -Title $pull.title -AllowedPath $allowed -Check $check
    if ($sha) { return [pscustomobject]@{ Sha = $sha; Tag = $tag } }
}

# True when the jobs of a release run checked the right staging run and deployed what that run built
function Test-ReleaseJob {
    param([string]$Component, [long]$RunId, [string]$Tag, [string]$ChangeSha, [long]$StagingRunId)

    $jobs = @(Get-SandboxRunJob -RunId $RunId)
    $verify = $jobs | Where-Object { $_.name -like 'Verify *' } | Select-Object -First 1
    $deploy = @($jobs | Where-Object { $_.name -like 'Deploy*' })

    $log = if ($verify) { Invoke-Gh -Arguments @('api', "repos/$script:SandboxRepository/actions/jobs/$($verify.id)/logs") }
    $pattern = "Release 'refs/tags/$([regex]::Escape($Tag))' \([0-9a-f]+\) matches content deployed to staging by $ChangeSha in run $StagingRunId "
    $matched = "$log" -match $pattern
    Test-Condition -Condition $matched -Check "$Tag is checked against its staging deployment" -Detail "expected commit $ChangeSha, run $StagingRunId"

    $deployed = $deploy.Count -gt 0 -and @($deploy | Where-Object { $_.conclusion -ne 'success' }).Count -eq 0
    Test-Condition -Condition $deployed -Check "Deploy (prd) of $Tag succeeds" `
        -Detail (($deploy | ForEach-Object { "$($_.name): $($_.conclusion)" }) -join '; ')

    if (-not ($matched -and $deployed)) { return $false }
    if ($Component -ne 'workload') { return $true }

    # The sample build writes the commit and run that produced the package, and the deployment prints them
    $log = Invoke-Gh -Arguments @('api', "repos/$script:SandboxRepository/actions/jobs/$($deploy[0].id)/logs")
    $package = "Workload package built by: \{[^\r\n]*`"commit`":`"$ChangeSha`"[^\r\n]*`"runId`":`"$StagingRunId`""
    $same = $log -match $package
    Test-Condition -Condition $same -Check 'prd deploys the package built for stg' -Detail "expected commit $ChangeSha, run $StagingRunId"
    return $same
}

# Merges the release pull request of a deliverable and follows it to prd. Returns the merge commit when all of it passed
function Test-Release {
    param([object]$Deliverable, [datetime]$Since, [string]$ChangeSha, [long]$StagingRunId, [object[]]$PrdPipeline)

    $component = $Deliverable.Component
    $workflow = "$component-release.yml"
    $runsPath = "actions/workflows/$workflow/runs?event=workflow_dispatch&per_page=20"
    $knownRunIds = @((Invoke-SandboxApi -Path $runsPath).workflow_runs | ForEach-Object { $_.id })
    $stacksBefore = @(if ($component -eq 'infra') { Get-PrdStackState -Pipeline $PrdPipeline })

    $release = Merge-ReleasePullRequest -Deliverable $Deliverable -Since $Since -ChangeSha $ChangeSha
    if (-not $release) { return }
    $tag = $release.Tag

    if (-not (Test-CommitRun -Workflow $script:ReleasePleaseWorkflow -Sha $release.Sha -Trigger 'push' -Check "Release Please releases $tag")) { return }

    $ref = @(Invoke-SandboxApi -Path "git/matching-refs/tags/$tag") | Where-Object { $_.ref -ceq "refs/tags/$tag" }
    $published = @(Invoke-SandboxApi -Path 'releases?per_page=30') | Where-Object { $_.tag_name -ceq $tag -and -not $_.draft }
    $released = $ref.object.sha -eq $release.Sha -and [bool]$published
    Test-Condition -Condition $released -Check "$tag has a tag on the release commit and a GitHub release" -Detail "tag on '$($ref.object.sha)', expected $($release.Sha)"
    if (-not $released) { return }

    $started = Wait-ForResult -Script {
        (Invoke-SandboxApi -Path $runsPath).workflow_runs | Where-Object { $_.id -notin $knownRunIds } | Select-Object -Last 1
    }
    $check = "Release workflow of $tag succeeds"
    if (-not $started) {
        Add-Result -Status FAIL -Check $check -Detail "$workflow did not start"
        return
    }
    $run = Wait-SandboxRun -RunId $started.id -TimeoutSeconds $script:DeploymentTimeoutSeconds
    if (-not $run) {
        Add-Result -Status FAIL -Check $check -Detail "not finished in time: $($started.html_url)"
        return
    }
    Test-Condition -Condition ($run.conclusion -eq 'success') -Check $check -Detail "$($run.conclusion), $($run.html_url)"

    # The jobs are judged also when the run failed, to show where it failed
    $jobsPassed = Test-ReleaseJob -Component $component -RunId $run.id -Tag $tag -ChangeSha $ChangeSha -StagingRunId $StagingRunId
    if ($run.conclusion -ne 'success' -or -not $jobsPassed) { return }

    if ($component -eq 'infra') {
        $stacksAfter = @(Get-PrdStackState -Pipeline $PrdPipeline)
        $unchanged = @($stacksAfter | Where-Object { $_ -in $stacksBefore -or $_ -like '*=not deployed' })
        $updated = $stacksAfter.Count -gt 0 -and $unchanged.Count -eq 0
        Test-Condition -Condition $updated -Check 'prd deployment stacks are updated' -Detail ($stacksAfter -join '; ')
        if (-not $updated) { return }
    }

    return $release.Sha
}

# Release commits change only bookkeeping files, so they may not deploy to stg again
function Test-ReleaseCommitFilter {
    param([string[]]$Sha)

    $started = @(
        foreach ($commit in $Sha) {
            foreach ($item in $script:ReleaseDeliverables) {
                (Invoke-SandboxApi -Path "actions/workflows/$($item.Component)-cd.yml/runs?head_sha=$commit&event=push").workflow_runs |
                    ForEach-Object { $_.html_url }
            }
        }
    )
    Test-Condition -Condition (-not $started) -Check 'Release commits start no CD run' -Detail ($started -join ', ')
}

# Follows a change merged to main in GitHub Flow to prd: the CD run of every deliverable deploys it. The stacks are
# those of prd before the merge
function Test-ChangeDeployed {
    param([string]$ChangeSha, [string[]]$StacksBefore, [object[]]$PrdPipeline)

    foreach ($item in $script:ReleaseDeliverables) {
        $component = $item.Component
        if (-not (Test-CommitRun -Workflow "$component-cd.yml" -Sha $ChangeSha -Trigger 'push' -Check "CD of $component deploys prd")) { return }
    }

    $after = @(Get-PrdStackState -Pipeline $PrdPipeline)
    $unchanged = @($after | Where-Object { $_ -in $StacksBefore -or $_ -like '*=not deployed' })
    $updated = $after.Count -gt 0 -and $unchanged.Count -eq 0
    Test-Condition -Condition $updated -Check 'prd deployment stacks are updated' -Detail ($after -join '; ')
}

# Follows a change merged to main from stg to prd: its CD runs, then the release pull request of every deliverable.
# Stops at the first stage that fails. Release pull requests created before 'Since' aren't merged
function Test-ChangeToProduction {
    param([string]$ChangeSha, [datetime]$Since, [object[]]$PrdPipeline)

    $stagingRunIds = @{}
    foreach ($item in $script:ReleaseDeliverables) {
        $component = $item.Component
        $run = Test-CommitRun -Workflow "$component-cd.yml" -Sha $ChangeSha -Trigger 'push' -Check "CD of $component deploys stg"
        if ($run -and (Test-StagingStatus -Component $component -Sha $ChangeSha -RunId $run.id)) {
            $stagingRunIds[$component] = $run.id
        }
    }
    if ($stagingRunIds.Count -ne $script:ReleaseDeliverables.Count) { return }

    if (-not (Test-CommitRun -Workflow $script:ReleasePleaseWorkflow -Sha $ChangeSha -Trigger 'push' -Check 'Release Please handles the change')) { return }

    $releaseShas = @()
    foreach ($item in $script:ReleaseDeliverables) {
        $sha = Test-Release -Deliverable $item -Since $Since -ChangeSha $ChangeSha `
            -StagingRunId $stagingRunIds[$item.Component] -PrdPipeline $PrdPipeline
        if (-not $sha) { return }
        $releaseShas += $sha
    }

    Test-ReleaseCommitFilter -Sha $releaseShas
}

function Invoke-ReleaseFlowTest {
    param([object]$Context, [switch]$DryRun)

    $prdPipelines = @(Get-SandboxPipeline -Context $Context |
            Where-Object { $_.EnvironmentCode -eq 'prd' -and $_.Variables['DEPLOYMENT_STACK_NAME'] })
    $problems = @(
        Get-ReleaseFlowProblem -Context $Context
        if (-not $prdPipelines) { 'the configuration has no prd deployment stack' }
    )
    if ($problems) {
        Add-Result -Status FAIL -Check 'Sandbox is ready for a release' -Detail "$($problems -join '; '); no attempt was made"
        return
    }

    $isReleaseFlow = $Context.Global.sourceControl.branchStrategy -eq 'release'
    $stamp = [DateTime]::UtcNow.ToString('yyyyMMddHHmmss')
    $name = "test/release-flow-$stamp"
    # 'fix' makes release-please release a new patch version
    $title = if ($isReleaseFlow) { "fix: Test the release flow $stamp" } else { "fix: Test the deployment flow $stamp" }

    if ($DryRun) {
        $plan = if ($isReleaseFlow) { 'merge the infra and workload release pull requests, which deploys prd' } else { 'wait for CD to deploy prd' }
        Add-Result -Status SKIP -Check 'release flow (dry run)' -Detail "the sandbox is ready. Would create branch $name and a pull request, merge it, $plan, then delete the branch"
        return
    }

    $branch = ''
    $pullNumber = 0

    try {
        $mainSha = (Invoke-SandboxApi -Path 'git/ref/heads/main').object.sha
        $markers = @($script:ReleaseDeliverables | ForEach-Object {
                @{ path = $_.Marker; mode = '100644'; content = "Last release flow test: $stamp`n" }
            })
        $headSha = Push-SandboxCommit -ParentSha $mainSha -File $markers -Message $title
        $null = Invoke-SandboxApi -Path 'git/refs' -Method POST -Body @{ ref = "refs/heads/$name"; sha = $headSha }
        $branch = $name

        $pull = Invoke-SandboxApi -Path 'pulls' -Method POST -Body @{
            title = $title; head = $branch; base = 'main'
            body  = 'Test pull request of the sandbox-maintainer-tests skill, which merges it and releases the change.'
        }
        $pullNumber = $pull.number
        Add-Result -Status INFO -Check 'Test pull request' -Detail $pull.html_url

        $passed = $true
        foreach ($item in $script:ReleaseDeliverables) {
            $run = Test-CommitRun -Workflow "$($item.Component)-ci.yml" -Sha $headSha -Trigger 'pull_request' -Check "CI of $($item.Component) succeeds"
            if (-not $run) { $passed = $false }
        }
        if (-not $passed) { return }

        $stacksBefore = @(Get-PrdStackState -Pipeline $prdPipelines)
        $changeSha = Merge-SandboxPullRequest -Number $pullNumber -HeadSha $headSha -Title $title `
            -AllowedPath $script:ReleaseDeliverables.Marker -Check 'Test pull request is merged'
        if (-not $changeSha) { return }

        if ($isReleaseFlow) {
            # Release pull requests older than the test pull request aren't from this run
            Test-ChangeToProduction -ChangeSha $changeSha -Since $pull.created_at -PrdPipeline $prdPipelines
        } else {
            Test-ChangeDeployed -ChangeSha $changeSha -StacksBefore $stacksBefore -PrdPipeline $prdPipelines
        }
    } finally {
        if ($pullNumber) {
            Invoke-CheckGroup -Name "Close test pull request #$pullNumber" -Script {
                if ((Invoke-SandboxApi -Path "pulls/$pullNumber").state -eq 'open') {
                    $null = Invoke-SandboxApi -Path "pulls/$pullNumber" -Method PATCH -Body @{ state = 'closed' }
                    Add-Result -Status WARN -Check "Closed unmerged test pull request #$pullNumber"
                }
            }
        }
        if ($branch) {
            Invoke-CheckGroup -Name "Delete heads/$branch" -Script {
                Clear-TestRef -Ref "heads/$branch"
            }
            Invoke-CheckGroup -Name 'Open release pull requests' -Script {
                foreach ($open in Get-ReleasePullRequest | Where-Object { $isReleaseFlow }) {
                    Add-Result -Status WARN -Check "Release pull request #$($open.number) is left open" -Detail $open.html_url
                }
            }
        }
    }
}
