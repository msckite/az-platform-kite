# Part 'update': applies this checkout to the existing sandbox. Dot-sourced by Invoke-SandboxTest.ps1.
#
# It runs Set-PlatformProject from a local build against the configuration on the sandbox's main and adds the labels. The
# pipeline files that differ from what New-PlatformWorkflow copies, and the pinned module version, reach main through a
# pull request. The release-please manifest holds the released versions and is never replaced, no file is removed, and
# the platform configuration is only compared.
#
# The pull request is a 'chore', so release-please releases nothing for it. A run that stops leaves it open.

$script:UpdateBranchPrefix = 'update/'
$script:UpdateTitle = 'chore: Update the sandbox from the Kite checkout'
# The pipelines install the module version this file pins
$script:GlobalConfigFile = 'config/global-config.jsonc'

# What stands in the way of an update; empty when the sandbox is ready
function Get-UpdateProblem {
    param([object]$Context)

    $global = $Context.Global
    # GitHub answers for a renamed repository under its old name too
    if ($Context.Repository.full_name -cne $script:SandboxRepository) {
        "'$script:SandboxRepository' leads to repository '$($Context.Repository.full_name)'"
    }
    # clean-up only finds what carries these
    if ($global.serviceShort -cne $script:SandboxServiceShort) {
        "the configuration has serviceShort '$($global.serviceShort)' instead of '$script:SandboxServiceShort'"
    }
    if ($global.uniqueId -cnotmatch '^[A-Za-z0-9]{4,12}$') { "the configuration has uniqueId '$($global.uniqueId)'" }
    if ($global.sourceControl.branchStrategy -ne 'release') { "the branch strategy is not 'release'" }
    if (-not $Context.Repository.allow_squash_merge) { 'squash merging is not allowed' }

    foreach ($ref in Invoke-SandboxApi -Path "git/matching-refs/heads/$script:UpdateBranchPrefix" | Where-Object { $_.ref }) {
        "branch $($ref.ref -replace '^refs/heads/') of an earlier update exists"
    }
    # A pending release would deploy prd when the update reaches main, and release-flow can't start while one is open
    foreach ($pull in Get-ReleasePullRequest) { "release pull request #$($pull.number) is open" }
    $label = [uri]::EscapeDataString('autorelease: pending')
    $pending = @(Invoke-SandboxApi -Path "issues?state=all&labels=$label&per_page=100" | Where-Object { $_.number })
    foreach ($item in $pending) { "#$($item.number) is labelled 'autorelease: pending'" }

    $runs = @((Invoke-SandboxApi -Path 'actions/runs?per_page=100').workflow_runs)
    foreach ($run in $runs | Where-Object { $_.status -ne 'completed' }) { "a run is still active: $($run.html_url)" }
}

# The files of a commit of the sandbox, by path, each with its mode and blob SHA
function Get-SandboxTree {
    param([string]$Sha)

    $tree = Invoke-SandboxApi -Path "git/trees/$($Sha)?recursive=1"
    if ($tree.truncated) { throw 'GitHub returned only part of the files of the sandbox.' }

    $files = [System.Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
    foreach ($item in $tree.tree | Where-Object { $_.type -eq 'blob' }) { $files[$item.path] = $item }
    return $files
}

function Get-SandboxBlob {
    param([string]$Sha)

    $blob = Invoke-SandboxApi -Path "git/blobs/$Sha"
    return [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String(($blob.content -replace '\s')))
}

# The SHA git gives a file with this content, with the line endings Push-SandboxCommit writes
function Get-BlobSha {
    param([string]$Content)

    $bytes = [Text.UTF8Encoding]::new($false).GetBytes($Content.Replace("`r`n", "`n"))
    $header = [Text.Encoding]::ASCII.GetBytes("blob $($bytes.Length)`0")
    return [Convert]::ToHexString([Security.Cryptography.SHA1]::HashData([byte[]]($header + $bytes))).ToLowerInvariant()
}

# The global configuration with the module version and the schema of that release; nothing else changes
function Edit-KiteVersion {
    param([string]$Content, [string]$KiteVersion)

    $edited = $Content -replace '("kiteVersion"\s*:\s*)"[^"]*"', "`${1}`"$KiteVersion`""
    $edited = $edited -replace '("\$schema"\s*:\s*"[^"]*?)refs/(?:tags/[^/"]+|heads/main)/', "`${1}refs/tags/v$KiteVersion/"
    if (($edited | ConvertFrom-Json).kiteVersion -cne $KiteVersion) {
        throw "$script:GlobalConfigFile has no kiteVersion to set."
    }
    return $edited
}

# The files to commit: those of the pipelines that are missing or differ on main
function Get-UpdateChange {
    param([object]$Tree, [hashtable[]]$File)

    foreach ($item in $File) {
        if ($item.path -ceq $script:ReleaseManifestPath -and $Tree.ContainsKey($item.path)) { continue }

        $current = if ($Tree.ContainsKey($item.path)) { $Tree[$item.path] }
        if ($current -and $current.sha -eq (Get-BlobSha -Content $item.content) -and $current.mode -eq $item.mode) { continue }

        $item.status = if ($current) { 'modified' } else { 'added' }
        $item
    }
}

# Reports what an update leaves alone although it differs from this checkout
function Test-UpdateLeftAlone {
    param([object]$Tree, [hashtable[]]$File, [object]$Global, [string]$TemplateFolder)

    # .github/sandbox-test holds what the other parts commit
    $orphans = @($Tree.Keys | Where-Object {
            ($_ -like '.github/*' -or $_ -like 'iac/res/sample/*') -and $_ -notlike '.github/sandbox-test/*' -and $_ -cnotin $File.path
        })
    if ($orphans) {
        Add-Result -Status WARN -Check "Files on main that this checkout doesn't produce are kept" -Detail (($orphans | Sort-Object) -join ', ')
    }

    $differences = @(
        foreach ($template in Get-ChildItem -Path (Join-Path $TemplateFolder 'config/platform') -Filter '*.jsonc' -File) {
            $path = "config/platform/$($template.Name)"
            if (-not $Tree.ContainsKey($path) -or $Tree[$path].sha -ne (Get-BlobSha -Content ([IO.File]::ReadAllText($template.FullName)))) { $path }
        }
        $latest = (Get-Content -Path (Join-Path $TemplateFolder $script:GlobalConfigFile) -Raw | ConvertFrom-Json).templateVersion
        if ($Global.templateVersion -ne $latest) { "$script:GlobalConfigFile (templateVersion $($Global.templateVersion), template $latest)" }
    )
    if ($differences) {
        Add-Result -Status WARN -Check 'Configuration differs from the templates and is not changed' -Detail ($differences -join ', ')
    }
}

# Whether a changed file starts the CI and CD workflows of a deliverable, as their path filters say
function Test-PipelinePath {
    param([object]$Deliverable, [string]$Path)

    $folder = $Deliverable.Folder
    if ($Path -cmatch "^\.github/workflows/$($Deliverable.Component)-[^/]*\.yml$") { return $true }
    return $Path.StartsWith("$folder/") -and $Path -cnotin "$folder/CHANGELOG.md", "$folder/version.txt"
}

# Merges the changes through a pull request and follows the runs they start
function Test-UpdatePullRequest {
    param([hashtable[]]$File, [string]$MainSha)

    $branch = "$script:UpdateBranchPrefix$([DateTime]::UtcNow.ToString('yyyyMMddHHmmss'))"
    $headSha = Push-SandboxCommit -ParentSha $MainSha -File $File -Message $script:UpdateTitle
    $null = Invoke-SandboxApi -Path 'git/refs' -Method POST -Body @{ ref = "refs/heads/$branch"; sha = $headSha }
    $pull = Invoke-SandboxApi -Path 'pulls' -Method POST -Body @{
        title = $script:UpdateTitle; head = $branch; base = 'main'
        body  = 'Changes of a Kite checkout, applied by the sandbox-maintainer-tests skill.'
    }
    Add-Result -Status INFO -Check 'Update pull request' -Detail $pull.html_url

    $affected = @($script:ReleaseDeliverables | Where-Object {
            $deliverable = $_
            @($File.path | Where-Object { Test-PipelinePath -Deliverable $deliverable -Path $_ }).Count -gt 0
        })
    foreach ($item in $script:ReleaseDeliverables | Where-Object { $_ -notin $affected }) {
        Add-Result -Status INFO -Check "No CI or CD run for $($item.Component)" -Detail 'the change starts none; release-flow tests it'
    }

    $passed = $true
    foreach ($item in $affected) {
        $run = Test-CommitRun -Workflow "$($item.Component)-ci.yml" -Sha $headSha -Trigger 'pull_request' -Check "CI of $($item.Component) succeeds"
        if (-not $run) { $passed = $false }
    }
    if (-not $passed) { return }

    $changeSha = Merge-SandboxPullRequest -Number $pull.number -HeadSha $headSha -Title $script:UpdateTitle `
        -AllowedPath $File.path -Check 'Update pull request is merged'
    if (-not $changeSha) { return }
    $null = Clear-SandboxRef -Ref "heads/$branch"

    # Waiting for these leaves the sandbox idle, so release-flow can start
    foreach ($item in $affected) {
        $component = $item.Component
        $run = Test-CommitRun -Workflow "$component-cd.yml" -Sha $changeSha -Trigger 'push' -Check "CD of $component deploys stg"
        if ($run) { $null = Test-StagingStatus -Component $component -Sha $changeSha -RunId $run.id }
    }
    if (Test-CommitRun -Workflow $script:ReleasePleaseWorkflow -Sha $changeSha -Trigger 'push' -Check 'Release Please handles the change') {
        $open = @(Get-ReleasePullRequest | ForEach-Object { $_.html_url })
        Test-Condition -Condition (-not $open) -Check 'No release pull request was opened' -Detail ($open -join ', ')
    }
}

function Invoke-UpdateTest {
    param([object]$Context, [string]$RepositoryRoot, [string]$KiteVersion, [switch]$DryRun)

    $version = Get-PipelineKiteVersion -KiteVersion $KiteVersion
    $problems = @(Get-UpdateProblem -Context $Context)
    if ($problems -and -not $DryRun) {
        Add-Result -Status FAIL -Check 'Sandbox is ready for an update' -Detail "$($problems -join '; '); nothing was changed"
        return
    }
    foreach ($problem in $problems) { Add-Result -Status WARN -Check 'A real run would not start' -Detail $problem }
    # The pipelines are copied for the sandbox's own branch strategy, not for the -BranchStrategy of setup
    $script:SandboxBranchStrategy = $Context.Global.sourceControl.branchStrategy
    $pinned = $Context.Global.kiteVersion
    $change = if ($pinned -ceq $version) { "$version, unchanged" } else { "$pinned becomes $version" }
    Add-Result -Status INFO -Check 'Module version of the pipelines' -Detail $change

    $workFolder = (New-Item -ItemType Directory -Path (Join-Path ([IO.Path]::GetTempPath()) "kite-update-$([guid]::NewGuid())")).FullName
    try {
        $session = Invoke-SetupBuild -RepositoryRoot $RepositoryRoot -WorkFolder $workFolder
        if (-not $session) { return }

        # One commit of main for the configuration, the comparison and the pull request
        $mainSha = (Invoke-SandboxApi -Path 'git/ref/heads/main').object.sha
        $tree = Get-SandboxTree -Sha $mainSha
        # Set-PlatformProject runs against what main says
        foreach ($path in $tree.Keys | Where-Object { $_.StartsWith('config/') }) {
            $local = Join-Path $workFolder $path
            $null = New-Item -ItemType Directory -Path (Split-Path $local) -Force
            [IO.File]::WriteAllText($local, (Get-SandboxBlob -Sha $tree[$path].sha))
        }

        if ($DryRun) {
            if (-not (Test-SetPlatformRun -Session $session -Context $Context -Mode PreviewUpdate -Check 'Set-PlatformProject -WhatIf previews the update')) { return }
        } else {
            if (-not (Test-SetPlatformRun -Session $session -Context $Context -Mode Update -Check 'Set-PlatformProject updates the platform')) { return }
            $null = Test-SetPlatformRun -Session $session -Context $Context -Mode Repeat -Check 'Set-PlatformProject run again changes nothing'
            Test-SetupLabel -Session $session
        }

        $pipelines = @(Get-SetupPipeline -Session $session)
        if (-not $pipelines) { return }
        Test-UpdateLeftAlone -Tree $tree -File $pipelines -Global $Context.Global -TemplateFolder $session.TemplateFolder

        $global = Get-SandboxBlob -Sha $tree[$script:GlobalConfigFile].sha
        $pin = @{ path = $script:GlobalConfigFile; mode = $tree[$script:GlobalConfigFile].mode; content = (Edit-KiteVersion -Content $global -KiteVersion $version) }
        $files = @(Get-UpdateChange -Tree $tree -File (@($pipelines) + $pin))

        if (-not $files) {
            Add-Result -Status PASS -Check 'Pipelines on main match this checkout' -Detail 'nothing to merge'
        } else {
            $list = ($files | Sort-Object { $_.path } | ForEach-Object { "$($_.status) $($_.path)" }) -join ', '
            Add-Result -Status INFO -Check "Changes to merge: $($files.Count) files" -Detail $list
        }

        if ($DryRun) {
            Add-Result -Status SKIP -Check 'update (dry run)' -Detail 'would apply the platform, add the labels and merge these changes through a pull request'
        } elseif ($files) {
            Test-UpdatePullRequest -File $files -MainSha $mainSha
        }
    } finally {
        Remove-Item -Path $workFolder -Recurse -Force -ErrorAction SilentlyContinue
    }
}
