# Part 'status-labels': takes a test issue through its statuses and expects the "status:" label to follow.
# Dot-sourced by Invoke-SandboxTest.ps1.
#
# It creates one issue, one branch and one pull request. The pull request changes only a marker file, outside every
# path that builds, deploys or releases something, and is merged to prove that this closes the issue. The run merges
# and deletes only what it created; the closed issue and the merged pull request stay in the sandbox.
#
# GitHub moves most statuses itself, so a failure can be GitHub's as well as the workflow's.

$script:LabelWorkflow = 'issue-status-labels.yml'
$script:LabelMarkerPath = '.github/sandbox-test/status-labels.txt'

# What the sandbox lacks to run the test; empty when it's ready
function Get-StatusLabelProblem {
    param([object]$Context, [string]$RepositoryRoot)

    $owner, $name = $script:SandboxRepository -split '/'
    $query = "query={repository(owner:`"$owner`",name:`"$name`"){planningStatuses(first:10){nodes{name}}}}"
    $statuses = @((Invoke-Gh -Arguments @('api', 'graphql', '-f', $query) | ConvertFrom-Json).data.repository.planningStatuses.nodes)
    if (-not $statuses) { 'the repository has no issue statuses' }

    if (-not $Context.Repository.allow_squash_merge) { 'squash merging is not allowed' }

    $workflow = @((Invoke-SandboxApi -Path 'actions/workflows?per_page=100').workflows |
            Where-Object { $_.path -eq ".github/workflows/$script:LabelWorkflow" -and $_.state -eq 'active' })
    if (-not $workflow) { "no active workflow $script:LabelWorkflow on main" }

    $template = Join-Path $RepositoryRoot 'templates/skills/github-issue-status-labels/assets/github-labels.jsonc'
    $expected = @((Get-Content -Path $template -Raw | ConvertFrom-Json).labels.name | Where-Object { $_ -like 'status: *' })
    $actual = @((Invoke-SandboxApi -Path 'labels?per_page=100').name)
    $missing = @($expected | Where-Object { $_ -notin $actual })
    if ($missing) { "missing labels: $($missing -join ', ')" }
}

# A warning only: the test runs against the sandbox's copy, which can be older than the template in this repository
function Test-LabelWorkflowCopy {
    param([string]$RepositoryRoot)

    $template = Join-Path $RepositoryRoot "templates/skills/github-issue-status-labels/assets/$script:LabelWorkflow"
    $expected = (Get-Content -Path $template -Raw).Replace("`r`n", "`n").TrimEnd()
    $uri = "repos/$script:SandboxRepository/contents/.github/workflows/$($script:LabelWorkflow)?ref=main"
    $actual = (Invoke-Gh -Arguments @('api', $uri, '-H', 'Accept: application/vnd.github.raw')).Replace("`r`n", "`n").TrimEnd()

    if ($expected -ceq $actual) {
        Add-Result -Status PASS -Check 'Sandbox label workflow equals the template'
    } else {
        Add-Result -Status WARN -Check 'Sandbox label workflow equals the template' -Detail "it differs, so this run tests the sandbox's copy"
    }
}

# Waits until the issue has the expected status and exactly the matching status label
function Test-IssueStatus {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Number', Justification = 'Used inside a script block, which the analyzer cannot follow.')]
    param([int]$Number, [string]$Check, [string]$Expected, [int]$TimeoutSeconds = 180)

    $label = "status: $($Expected.ToLowerInvariant())"
    $seen = @{}
    $matched = Wait-ForResult -TimeoutSeconds $TimeoutSeconds -Script {
        $issue = Invoke-SandboxApi -Path "issues/$Number"
        $seen.Status = $issue.status.name
        $seen.Labels = @($issue.labels | ForEach-Object { $_.name } | Where-Object { $_ -like 'status: *' }) -join ', '
        $seen.Status -eq $Expected -and $seen.Labels -ceq $label
    }

    $detail = "status '$($seen.Status)', label '$($seen.Labels)'"
    if (-not $matched) {
        $detail += ", expected '$Expected' and '$label' within $TimeoutSeconds seconds. Runs: https://github.com/$script:SandboxRepository/actions/workflows/$script:LabelWorkflow"
    }
    Test-Condition -Condition ([bool]$matched) -Check $Check -Detail $detail
}

# Waits until GitHub lists the pull request as one that closes the issue
function Test-PullRequestLink {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'IssueNumber', Justification = 'Used inside a script block, which the analyzer cannot follow.')]
    param([int]$IssueNumber, [int]$PullNumber)

    $owner, $name = $script:SandboxRepository -split '/'
    $linked = Wait-ForResult -TimeoutSeconds 120 -Script {
        $query = "query={repository(owner:`"$owner`",name:`"$name`"){issue(number:$IssueNumber){closedByPullRequestsReferences(first:10,includeClosedPrs:true){nodes{number}}}}}"
        $nodes = (Invoke-Gh -Arguments @('api', 'graphql', '-f', $query) | ConvertFrom-Json).data.repository.issue.closedByPullRequestsReferences.nodes
        @($nodes | ForEach-Object { $_.number }) -contains $PullNumber
    }
    Test-Condition -Condition ([bool]$linked) -Check 'Draft pull request is linked to the issue' -Detail "pull request #$PullNumber"
}

# Merges the test pull request, but only while it changes nothing but the marker file
function Test-TestPullRequestMerge {
    param([int]$Number, [string]$HeadSha, [string]$Title)

    $check = 'Test pull request is merged'

    # GitHub works out whether a pull request can be merged after it changes
    $pull = Wait-ForResult -TimeoutSeconds 120 -Script {
        $current = Invoke-SandboxApi -Path "pulls/$Number"
        if ($null -ne $current.mergeable) { $current }
    }
    $files = @(Invoke-SandboxApi -Path "pulls/$Number/files?per_page=100" | ForEach-Object { $_.filename })
    if (($files -join ',') -cne $script:LabelMarkerPath) {
        Add-Result -Status FAIL -Check $check -Detail "not merged: it changes $($files -join ', ')"
        return
    }
    if (-not $pull.mergeable) {
        Add-Result -Status FAIL -Check $check -Detail "not merged: GitHub reports it as not mergeable, $($pull.html_url)"
        return
    }

    # 'sha' makes GitHub refuse the merge when the branch holds anything but the commit made by this run
    $merge = Invoke-SandboxApi -Path "pulls/$Number/merge" -Method PUT -Body @{ merge_method = 'squash'; sha = $HeadSha; commit_title = "$Title (#$Number)" }
    Test-Condition -Condition ([bool]$merge.merged) -Check $check -Detail $pull.html_url
}

# No run of the label workflow may fail during the test; GitHub cancels superseded runs, which is fine
function Test-LabelWorkflowRun {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Since', Justification = 'Used inside a script block, which the analyzer cannot follow.')]
    param([string]$Since)

    $seen = @{}
    $finished = Wait-ForResult -Script {
        $path = "actions/workflows/$script:LabelWorkflow/runs?per_page=100&created=$([uri]::EscapeDataString(">=$Since"))"
        $seen.Runs = @((Invoke-SandboxApi -Path $path).workflow_runs)
        $seen.Runs.Count -gt 0 -and @($seen.Runs | Where-Object { $_.status -ne 'completed' }).Count -eq 0
    }

    $failed = @($seen.Runs | Where-Object { $_.status -eq 'completed' -and $_.conclusion -notin 'success', 'skipped', 'cancelled' })
    $detail = if ($failed) { ($failed | ForEach-Object { "$($_.conclusion): $($_.html_url)" }) -join '; ' } else { "$($seen.Runs.Count) runs" }
    if (-not $finished) { $detail += ', not all finished in time' }
    Test-Condition -Condition ([bool]$finished -and -not $failed) -Check 'Runs of the label workflow succeed' -Detail $detail
}

function Invoke-StatusLabelTest {
    param([object]$Context, [string]$RepositoryRoot, [switch]$DryRun)

    $problems = @(Get-StatusLabelProblem -Context $Context -RepositoryRoot $RepositoryRoot)
    if ($problems) {
        Add-Result -Status FAIL -Check 'Sandbox is set up for status labels' -Detail "$($problems -join '; '); no attempt was made"
        return
    }
    Test-LabelWorkflowCopy -RepositoryRoot $RepositoryRoot

    $stamp = [DateTime]::UtcNow.ToString('yyyyMMddHHmmss')
    $title = "$script:TestIssuePrefix Status labels $stamp"

    if ($DryRun) {
        Add-Result -Status SKIP -Check 'status labels (dry run)' -Detail 'the sandbox is ready. Would create an issue, a test/ branch and a pull request, merge that pull request, then close what is still open and delete the branch'
        return
    }

    $since = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')
    $issueNumber = 0
    $pullNumber = 0
    $branch = ''

    try {
        $issue = Invoke-SandboxApi -Path 'issues' -Method POST -Body @{ title = $title; body = 'Test issue of the sandbox-maintainer-tests skill.' }
        $issueNumber = $issue.number
        Add-Result -Status INFO -Check 'Test issue' -Detail $issue.html_url
        Test-IssueStatus -Number $issueNumber -Check 'Opened issue is in Backlog' -Expected 'Backlog'

        $login = (Invoke-Gh -Arguments @('api', 'user') | ConvertFrom-Json).login
        $null = Invoke-SandboxApi -Path "issues/$issueNumber/assignees" -Method POST -Body @{ assignees = @($login) }
        Test-IssueStatus -Number $issueNumber -Check 'Assigned issue is in Todo' -Expected 'Todo'

        # The branch starts at main without a commit: creating it is what the workflow reacts to
        $mainSha = (Invoke-SandboxApi -Path 'git/ref/heads/main').object.sha
        $name = "test/$issueNumber-status-labels-$stamp"
        $null = Invoke-SandboxApi -Path 'git/refs' -Method POST -Body @{ ref = "refs/heads/$name"; sha = $mainSha }
        $branch = $name
        Test-IssueStatus -Number $issueNumber -Check 'Branch for the issue moves it to In progress' -Expected 'In progress'

        $marker = @{ path = $script:LabelMarkerPath; mode = '100644'; content = "Last status label test: $stamp, issue #$issueNumber`n" }
        $headSha = Push-SandboxCommit -ParentSha $mainSha -File $marker -Message "chore: Test status labels (#$issueNumber)"
        $null = Invoke-SandboxApi -Path "git/refs/heads/$branch" -Method PATCH -Body @{ sha = $headSha }

        $pullTitle = "chore: Test status labels of issue $issueNumber"
        $pull = Invoke-SandboxApi -Path 'pulls' -Method POST -Body @{
            title = $pullTitle; head = $branch; base = 'main'; draft = $true
            body  = "Closes #$issueNumber`n`nTest pull request of the sandbox-maintainer-tests skill, which merges it."
        }
        $pullNumber = $pull.number
        Test-PullRequestLink -IssueNumber $issueNumber -PullNumber $pullNumber
        Test-IssueStatus -Number $issueNumber -Check 'Issue with a draft pull request stays In progress' -Expected 'In progress'

        $ready = @('pr', 'ready', "$pullNumber", '--repo', $script:SandboxRepository)
        $null = Invoke-Gh -Arguments $ready
        Test-IssueStatus -Number $issueNumber -Check 'Pull request ready for review moves it to In review' -Expected 'In review'

        $null = Invoke-Gh -Arguments ($ready + '--undo')
        Test-IssueStatus -Number $issueNumber -Check 'Pull request back to draft moves it to In progress' -Expected 'In progress'

        $null = Invoke-Gh -Arguments $ready
        Test-IssueStatus -Number $issueNumber -Check 'Pull request ready again moves it to In review' -Expected 'In review'

        Test-TestPullRequestMerge -Number $pullNumber -HeadSha $headSha -Title $pullTitle
        Test-IssueStatus -Number $issueNumber -Check 'Merged pull request moves it to Done' -Expected 'Done'

        $null = Invoke-SandboxApi -Path "issues/$issueNumber" -Method PATCH -Body @{ state = 'open' }
        Test-IssueStatus -Number $issueNumber -Check 'Reopened issue is in Backlog' -Expected 'Backlog'

        $null = Invoke-SandboxApi -Path "issues/$issueNumber" -Method PATCH -Body @{ state = 'closed'; state_reason = 'not_planned' }
        Test-IssueStatus -Number $issueNumber -Check 'Issue closed as not planned is Not planned' -Expected 'Not planned'

        # Removing a label changes no status, so only the manual resync can bring it back
        $null = Invoke-SandboxApi -Path "issues/$issueNumber/labels/$([uri]::EscapeDataString('status: not planned'))" -Method DELETE
        $null = Invoke-Gh -Arguments @('workflow', 'run', $script:LabelWorkflow, '--repo', $script:SandboxRepository, '--ref', 'main')
        Test-IssueStatus -Number $issueNumber -Check 'Manual run restores a removed label' -Expected 'Not planned'

        Test-LabelWorkflowRun -Since $since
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
                $null = Invoke-SandboxApi -Path "git/refs/heads/$branch" -Method DELETE
                Add-Result -Status PASS -Check "Deleted test ref heads/$branch"
            }
        }
        if ($issueNumber) {
            Invoke-CheckGroup -Name "Close test issue #$issueNumber" -Script {
                if ((Invoke-SandboxApi -Path "issues/$issueNumber").state -eq 'open') {
                    $null = Invoke-SandboxApi -Path "issues/$issueNumber" -Method PATCH -Body @{ state = 'closed'; state_reason = 'not_planned' }
                    Add-Result -Status WARN -Check "Closed unfinished test issue #$issueNumber"
                }
            }
        }
    }
}
