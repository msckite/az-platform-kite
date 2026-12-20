# Part 'clone': puts the sandbox on this machine, in the folder next to this repository that clean-up empties, and
# checks that it is the sandbox's main. Dot-sourced by Invoke-SandboxTest.ps1.
#
# The folder is cloned into when it doesn't exist or is empty. A clone of the sandbox is brought up to date instead,
# but only when it has no changes of its own. Any other content is left alone.

function Invoke-CloneTest {
    param([string]$RepositoryRoot, [switch]$DryRun)

    $path = Get-LocalSandboxClone -RepositoryRoot $RepositoryRoot
    $url = "https://github.com/$script:SandboxRepository.git"
    $mainSha = (Invoke-SandboxApi -Path 'git/ref/heads/main').object.sha
    $content = @(if (Test-Path -LiteralPath $path -PathType Container) { Get-ChildItem -LiteralPath $path -Force })

    $isClone = $false
    if ($content) {
        $origin = (& git -C $path remote get-url origin 2>$null) -join ''
        $repository = ($script:SandboxRepository -replace '[.]', '[.]')
        $isClone = $LASTEXITCODE -eq 0 -and $origin -imatch "github[.]com[:/]$repository(?:[.]git)?/?$"
        if (-not $isClone) {
            Add-Result -Status FAIL -Check 'Local folder is free for the clone' -Detail "it holds something other than a clone of the sandbox: $path"
            return
        }
        if (& git -C $path status --porcelain) {
            Add-Result -Status FAIL -Check 'Local clone has no changes of its own' -Detail "commit, stash or discard them first: $path"
            return
        }
    }

    if ($DryRun) {
        $action = if ($isClone) { "update the clone of main at $mainSha" } else { "clone $url" }
        Add-Result -Status SKIP -Check 'clone (dry run)' -Detail "would $action in $path"
        return
    }

    if ($isClone) {
        $null = & git -C $path fetch --quiet origin main 2>&1
        $null = & git -C $path checkout --quiet main 2>&1
        $null = & git -C $path merge --quiet --ff-only origin/main 2>&1
        $step = 'Updated the local clone of the sandbox'
    } else {
        $null = & git clone --quiet $url $path 2>&1
        $step = 'Cloned the sandbox'
    }
    if ($LASTEXITCODE -ne 0) {
        Add-Result -Status FAIL -Check $step -Detail $path
        return
    }
    Add-Result -Status PASS -Check $step -Detail $path

    $head = (& git -C $path rev-parse HEAD) -join ''
    $branch = (& git -C $path branch --show-current) -join ''
    if ($head -eq $mainSha -and $branch -eq 'main') {
        Add-Result -Status PASS -Check 'Local clone is at the main of the sandbox' -Detail $head
    } else {
        Add-Result -Status FAIL -Check 'Local clone is at the main of the sandbox' -Detail "branch '$branch' at $head, main is at $mainSha"
    }

    $local = Get-Content -LiteralPath (Join-Path $path 'config/global-config.jsonc') -Raw -ErrorAction SilentlyContinue | ConvertFrom-Json
    $remote = Get-SandboxFile -Path 'config/global-config.jsonc'
    if ($local -and $local.uniqueId -ceq $remote.uniqueId) {
        Add-Result -Status PASS -Check 'Local configuration has the uniqueId of the sandbox' -Detail $remote.uniqueId
    } else {
        Add-Result -Status FAIL -Check 'Local configuration has the uniqueId of the sandbox' -Detail "local '$($local.uniqueId)', sandbox '$($remote.uniqueId)'"
    }
}
