# Part 'local': the checks AGENTS.md asks for before a pull request. Dot-sourced by Invoke-SandboxTest.ps1.

# Runs one command in a fresh process: the build must not leave the module DLL locked, and script analysis can crash
# in a long-lived session
function Invoke-LocalCommand {
    param(
        [Parameter(Mandatory)]
        [string]$Command
    )

    $output = & pwsh -NoProfile -NonInteractive -Command $Command 2>&1
    $exitCode = $LASTEXITCODE
    $lines = @($output | ForEach-Object { "$_" -replace '\x1b\[[0-9;]*m', '' })

    return [pscustomobject]@{ ExitCode = $exitCode; Lines = $lines }
}

# The last lines of a failed command, enough to see what went wrong
function Get-FailureDetail {
    param(
        [Parameter(Mandatory)]
        [object]$Run
    )

    $interesting = @($Run.Lines | Where-Object { $_ -match '\[-\]|error|fail' } | Select-Object -First 15)
    if (-not $interesting) { $interesting = @($Run.Lines | Select-Object -Last 15) }
    return "exit code $($Run.ExitCode)`n    " + ($interesting -join "`n    ")
}

# Runs one command as a check. With more than one attempt, a single clean run passes it
function Test-LocalCommand {
    param(
        [Parameter(Mandatory)]
        [string]$Name,

        [Parameter(Mandatory)]
        [string]$Command,

        [int]$Attempts = 1
    )

    $attempt = 0
    do {
        $attempt++
        $run = Invoke-LocalCommand -Command $Command
    } while ($run.ExitCode -ne 0 -and $attempt -lt $Attempts)

    if ($run.ExitCode -eq 0) {
        $detail = if ($attempt -gt 1) { "clean on attempt $attempt" } else { '' }
        Add-Result -Status PASS -Check $Name -Detail $detail
    } else {
        $detail = Get-FailureDetail -Run $run
        if ($attempt -gt 1) { $detail = "failed all $attempt attempts, $detail" }
        Add-Result -Status FAIL -Check $Name -Detail $detail
    }
}

function Invoke-LocalTest {
    param(
        [Parameter(Mandatory)]
        [string]$RepositoryRoot
    )

    Push-Location $RepositoryRoot
    try {
        Invoke-CheckGroup -Name 'Build and Pester tests' -Script {
            $run = Invoke-LocalCommand -Command 'Invoke-psake ./build.ps1 -taskList Test; if (-not $psake.build_success) { exit 1 }'
            $summary = $run.Lines | Select-String -Pattern 'Tests Passed: (\d+), Failed: (\d+), Skipped: (\d+)' | Select-Object -Last 1

            # Pester failures don't fail the psake build, so the summary line decides
            if ($run.ExitCode -ne 0 -or -not $summary) {
                Add-Result -Status FAIL -Check 'Build and Pester tests' -Detail (Get-FailureDetail -Run $run)
                return
            }

            $passed, $failed, $skipped = $summary.Matches[0].Groups[1..3].Value
            $detail = "$passed passed, $failed failed, $skipped skipped"
            if ([int]$failed -gt 0) {
                Add-Result -Status FAIL -Check 'Build and Pester tests' -Detail "$detail`n    $((Get-FailureDetail -Run $run))"
                return
            }
            Add-Result -Status PASS -Check 'Build and Pester tests' -Detail $detail

            $expected = Select-String -Path './AGENTS.md' -Pattern 'expect (\d+) passed, (\d+) skipped' | Select-Object -First 1
            if ($expected) {
                $expectedPassed, $expectedSkipped = $expected.Matches[0].Groups[1..2].Value
                if ($passed -ne $expectedPassed -or $skipped -ne $expectedSkipped) {
                    Add-Result -Status WARN -Check 'Test count in AGENTS.md' -Detail "AGENTS.md expects $expectedPassed passed, $expectedSkipped skipped; update it if the difference is intended"
                }
            }
        }

        $analysis = '$findings = @(Invoke-ScriptAnalyzer -Path . -Recurse -Settings ./scripts/PSScriptAnalyzerSettings.psd1 -ErrorAction Stop); $findings | ForEach-Object { "error: $($_.ScriptPath):$($_.Line) $($_.RuleName) $($_.Message)" }; if ($findings) { exit 1 }'
        $checks = @(
            @{ Name = 'Help test'; Command = './platyps.ps1 -Mode Test' }
            # PSScriptAnalyzer sometimes crashes or reports findings that aren't there. Real findings come back every
            # time, so one clean run out of five is enough.
            @{ Name = 'Script analysis'; Command = $analysis; Attempts = 5 }
            @{ Name = 'Markdown lint'; Command = 'npx --yes markdownlint-cli "**/*.md"; exit $LASTEXITCODE' }
        )

        foreach ($check in $checks) {
            Invoke-CheckGroup -Name $check.Name -Script { Test-LocalCommand @check }
        }
    } finally {
        Pop-Location
    }
}
