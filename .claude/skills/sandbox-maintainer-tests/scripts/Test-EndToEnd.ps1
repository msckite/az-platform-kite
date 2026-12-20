# Selector 'e2e': the end-to-end test, from removing the sandbox to testing a new one. Dot-sourced by
# Invoke-SandboxTest.ps1.
#
# Deleting the repository is the maintainer's step, so the test takes two runs of the same command, and what exists
# decides which: with a repository it removes the sandbox, without one it creates and tests a new one. A part only
# starts while the parts before it passed.

# The parts this run of the end-to-end test consists of, and what it leaves out
function Get-EndToEndPlan {
    param([bool]$RepositoryExists, [switch]$DryRun)

    $tests = 'verify', 'status-labels', 'release-flow', 'prd-lock', 'clone'

    if ($RepositoryExists) {
        return [pscustomobject]@{
            Part      = @('clean-up')
            Remaining = "setup, $($tests -join ', ') run when e2e is run again, once clean-up passed and the repository is deleted"
        }
    }
    if ($DryRun) {
        return [pscustomobject]@{
            Part      = @('setup')
            Remaining = "$($tests -join ', ') need a sandbox for their dry runs"
        }
    }
    return [pscustomobject]@{
        Part      = @('setup') + $tests
        Remaining = ''
    }
}

# Waits until no workflow run is active in the sandbox. A part doesn't wait for every run it starts, such as the
# Release Please run of a merged pull request, and release-flow refuses to start during one
function Wait-SandboxIdle {
    param([int]$TimeoutSeconds = 600)

    $idle = Wait-ForResult -TimeoutSeconds $TimeoutSeconds -Script {
        $runs = @((Invoke-SandboxApi -Path 'actions/runs?per_page=100').workflow_runs)
        -not @($runs | Where-Object { $_.status -ne 'completed' })
    }
    if (-not $idle) {
        Add-Result -Status INFO -Check 'Sandbox is still busy' -Detail "a workflow run is active after $TimeoutSeconds seconds"
    }
}
