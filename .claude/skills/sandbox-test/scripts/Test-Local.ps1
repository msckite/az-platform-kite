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

        $commands = [ordered]@{
            'Help test'       = './platyps.ps1 -Mode Test'
            'Script analysis' = '$findings = @(Invoke-ScriptAnalyzer -Path . -Recurse -Settings ./scripts/PSScriptAnalyzerSettings.psd1 -ErrorAction Stop); $findings | ForEach-Object { "error: $($_.ScriptPath):$($_.Line) $($_.RuleName) $($_.Message)" }; if ($findings) { exit 1 }'
            'Markdown lint'   = 'npx --yes markdownlint-cli "**/*.md"; exit $LASTEXITCODE'
        }

        foreach ($name in $commands.Keys) {
            Invoke-CheckGroup -Name $name -Script {
                $run = Invoke-LocalCommand -Command $commands[$name]
                if ($run.ExitCode -eq 0) {
                    Add-Result -Status PASS -Check $name
                } else {
                    Add-Result -Status FAIL -Check $name -Detail (Get-FailureDetail -Run $run)
                }
            }
        }
    } finally {
        Pop-Location
    }
}
