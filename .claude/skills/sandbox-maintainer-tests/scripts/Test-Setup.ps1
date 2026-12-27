# Part 'setup': creates the sandbox from nothing. Dot-sourced by Invoke-SandboxTest.ps1.
#
# It creates the repository, pushes a config set with a new uniqueId, sets up the platform with Set-PlatformProject, protects
# main, adds the labels and merges the pipelines through a pull request, then takes that change to prd as the first
# releases. The cmdlets and templates come from this checkout; the pipelines install a released module.
#
# The config set reaches main before anything is created in Azure or Entra, so 'clean-up' can always find what a
# stopped run left behind. Nothing is removed when a run stops.

$script:SandboxDisplayName = 'Kite Sandbox'
$script:SetupBranch = 'setup/pipelines'
$script:SetupTitle = 'feat: Add infrastructure and workload pipelines'

# Runs one step of Invoke-ModuleStep.ps1 in its own process and returns its result
function Invoke-SetupStep {
    param(
        [string]$Step,
        [object]$Session,
        [switch]$Preview
    )

    $resultPath = Join-Path $Session.WorkFolder "result-$([guid]::NewGuid()).json"
    $arguments = @(
        '-NoProfile', '-NonInteractive', '-File', "$PSScriptRoot/Invoke-ModuleStep.ps1", '-Step', $Step,
        '-ModulePath', $Session.ModulePath, '-TemplateFolder', $Session.TemplateFolder,
        '-WorkFolder', $Session.WorkFolder, '-ResultPath', $resultPath, '-Repository', $script:SandboxRepository,
        '-BranchStrategy', $script:SandboxBranchStrategy
    )
    if ($Preview) { $arguments += '-Preview' }

    $output = & pwsh @arguments 2>&1
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -Path $resultPath)) {
        $last = @($output | ForEach-Object { "$_" -replace '\x1b\[[0-9;]*m', '' } | Select-Object -Last 10)
        throw "Step $Step failed with exit code $LASTEXITCODE`: $($last -join ' ')"
    }

    return Get-Content -Path $resultPath -Raw | ConvertFrom-Json
}

# The Azure subscription of the new sandbox and the module version its pipelines install. Throws when either can't be
# established
function Get-SetupTarget {
    param([string]$KiteVersion)

    $null = Invoke-Gh -Arguments @('auth', 'status')

    return [pscustomobject]@{
        TenantId    = Get-SandboxAzureTenant
        KiteVersion = Get-PipelineKiteVersion -KiteVersion $KiteVersion
        Repository  = Get-SandboxRepository
    }
}

# The module version pipelines are to install: the named one, or else the latest release. Throws when it can't be
# installed
function Get-PipelineKiteVersion {
    param([string]$KiteVersion)

    if (-not $KiteVersion) {
        $KiteVersion = (Invoke-Gh -Arguments @('api', 'repos/msckite/az-platform-kite/releases/latest') | ConvertFrom-Json).tag_name
    }
    $KiteVersion = $KiteVersion.TrimStart('v')
    $published = Find-Module -Name 'MSCKite.Azure.Platform' -Repository PSGallery -RequiredVersion $KiteVersion `
        -AllowPrerelease -ErrorAction SilentlyContinue
    if (-not $published) {
        throw "Version '$KiteVersion' of MSCKite.Azure.Platform isn't on the PowerShell Gallery, so pipelines can't install it."
    }
    return $KiteVersion
}

# Builds the module of this checkout and returns what the steps of Invoke-ModuleStep.ps1 need; nothing when the build
# fails
function Invoke-SetupBuild {
    param([string]$RepositoryRoot, [string]$WorkFolder)

    Push-Location $RepositoryRoot
    try {
        $build = Invoke-LocalCommand -Command 'Invoke-psake ./build.ps1 -taskList Build; if (-not $psake.build_success) { exit 1 }'
    } finally {
        Pop-Location
    }
    if ($build.ExitCode -ne 0) {
        Add-Result -Status FAIL -Check 'Module builds' -Detail (Get-FailureDetail -Run $build)
        return
    }
    Add-Result -Status PASS -Check 'Module builds'

    return [pscustomobject]@{
        # The manifest, not the DLL: only then does the module report a version, as it does when installed
        ModulePath     = Join-Path $RepositoryRoot 'src/bin/Debug/netstandard2.0/MSCKite.Azure.Platform.psd1'
        TemplateFolder = Join-Path $RepositoryRoot 'templates'
        WorkFolder     = $WorkFolder
    }
}

# What stands in the way of a fresh start
function Get-SetupProblem {
    param([object]$Target)

    if ($Target.Repository) {
        "repository $script:SandboxRepository exists; run clean-up, then delete it: https://github.com/$script:SandboxRepository/settings"
    }
    # Without a uniqueId, everything of the sandbox's serviceShort counts as left over
    $left = (Get-SandboxResource -Target ([pscustomobject]@{ Own = ''; ConfiguredGroups = @() })).Others
    if ($left) { "left of an earlier sandbox: $($left -join ', ')" }
}

# Fills in the new config set
function Edit-SetupConfig {
    param([object]$Target, [string]$ConfigFolder, [string]$UniqueId)

    $path = Join-Path $ConfigFolder 'global-config.jsonc'
    $global = Get-Content -Path $path -Raw | ConvertFrom-Json
    $owner, $name = $script:SandboxRepository -split '/'

    # The schema of the release the pipelines install, not of the local build
    $global.'$schema' = $global.'$schema' -replace 'refs/(tags/[^/]+|heads/main)/', "refs/tags/v$($Target.KiteVersion)/"
    $global.kiteVersion = $Target.KiteVersion
    $global.tenantId = $Target.TenantId
    $global.uniqueId = $UniqueId
    $global.serviceShort = $script:SandboxServiceShort
    $global.displayName = $script:SandboxDisplayName
    $global.sourceControl.owner = $owner
    $global.sourceControl.repository = $name
    $global.sourceControl.branchStrategy = $script:SandboxBranchStrategy
    $global | ConvertTo-Json -Depth 5 | Set-Content -Path $path -Encoding utf8NoBOM

    # Each resource group is in the subscription of its own
    $resourceGroupsPath = Join-Path $ConfigFolder 'platform/resource-groups.jsonc'
    $resourceGroups = Get-Content -Path $resourceGroupsPath -Raw | ConvertFrom-Json
    foreach ($group in $resourceGroups.resourceGroups) {
        $group.subscriptionId = Get-SandboxSubscriptionId -EnvironmentCode $group.environmentCode
    }
    $resourceGroups | ConvertTo-Json -Depth 10 | Set-Content -Path $resourceGroupsPath -Encoding utf8NoBOM

    # The platform identities manage every subscription, so each gets the roles it has on the platform subscription on
    # the other subscriptions too: one environment code per other subscription, none with a single subscription
    $platformSubscription = Get-SandboxSubscriptionId -EnvironmentCode 'platform'
    $otherCodes = @($resourceGroups.resourceGroups | Where-Object { $_.subscriptionId -ne $platformSubscription } |
            Group-Object -Property subscriptionId | ForEach-Object { $_.Group[0].environmentCode })
    $environmentsPath = Join-Path $ConfigFolder 'platform/environments.jsonc'
    $environments = Get-Content -Path $environmentsPath -Raw | ConvertFrom-Json
    foreach ($environment in $environments.environments | Where-Object { $_.environmentCode -eq 'platform' }) {
        foreach ($identity in $environment.pipelines.userAssignedIdentity) {
            $onOthers = foreach ($otherCode in $otherCodes) {
                $identity.roleAssignments | Where-Object { $_.scope -eq 'subscription' } |
                    ForEach-Object { [pscustomobject]@{ role = $_.role; environmentCode = $otherCode; scope = 'subscription' } }
            }
            $identity.roleAssignments = @($identity.roleAssignments) + @($onOthers)
        }
    }
    $environments | ConvertTo-Json -Depth 12 | Set-Content -Path $environmentsPath -Encoding utf8NoBOM

    return $global
}

# The files below a folder, as entries of a commit
function Get-CommitFile {
    param([string]$Folder)

    $root = (Get-Item -Path $Folder).FullName
    foreach ($file in Get-ChildItem -Path $root -Recurse -File -Force) {
        $path = [IO.Path]::GetRelativePath($root, $file.FullName).Replace('\', '/')
        $mode = if ($path.EndsWith('.sh')) { '100755' } else { '100644' }
        @{ path = $path; mode = $mode; content = [IO.File]::ReadAllText($file.FullName) }
    }
}

# One entry per thing Set-PlatformProject reports an action for
function Get-SetupAction {
    param([object]$Result)

    $entry = { param($Kind, $Item, $Action) [pscustomobject]@{ Kind = $Kind; Item = $Item; Action = "$Action" } }

    foreach ($group in $Result.ResourceGroups) { & $entry 'ResourceGroup' $group.Name $group.Action }
    foreach ($group in $Result.SecurityGroups) {
        & $entry 'SecurityGroup' $group.MailNickname $group.Action
        foreach ($role in $group.RoleAssignments) { & $entry 'RoleAssignment' "$($group.MailNickname) $($role.Role)" $role.Action }
    }
    foreach ($identity in $Result.EnvironmentIdentities) {
        & $entry 'Identity' $identity.IdentityName $identity.Action
        & $entry 'FederatedCredential' $identity.IdentityName $identity.FederatedCredentialAction
        foreach ($role in $identity.RoleAssignments) { & $entry 'RoleAssignment' "$($identity.IdentityName) $($role.Role)" $role.Action }
    }
    foreach ($environment in $Result.GitHubEnvironments) {
        & $entry 'GitHubEnvironment' $environment.Name $environment.Action
        foreach ($item in $environment.DeploymentBranchPolicies) { & $entry 'DeploymentPolicy' "$($environment.Name) $($item.Name)" $item.Action }
        foreach ($item in $environment.Secrets) { & $entry 'Secret' "$($environment.Name) $($item.Name)" $item.Action }
        foreach ($item in $environment.Variables) { & $entry 'Variable' "$($environment.Name) $($item.Name)" $item.Action }
    }
}

# Runs Set-PlatformProject and judges its result. Mode says which actions are expected: 'Preview' only intended ones, 'Create'
# only new ones, 'Repeat' no changes. On an existing platform, 'Update' accepts any change and 'PreviewUpdate' any
# intended one; both list the changes. Returns true when it passed
function Test-SetPlatformRun {
    param(
        [object]$Session,
        [object]$Context,

        [ValidateSet('Preview', 'Create', 'Repeat', 'PreviewUpdate', 'Update')]
        [string]$Mode,

        [string]$Check
    )

    $run = Invoke-SetupStep -Step 'Platform' -Session $Session -Preview:($Mode -like 'Preview*')
    $result = $run.Result
    if ($run.Warnings) {
        Add-Result -Status INFO -Check "$Check warnings" -Detail "$(@($run.Warnings).Count), first: $("$(@($run.Warnings)[0])".Trim())"
    }

    $actions = @(Get-SetupAction -Result $result)
    $unexpected = @(foreach ($item in $actions) {
            $expected = switch ($Mode) {
                # A repository that already has environments can hold the same policies and variable values
                'Preview' { $item.Action -like 'Would*' -or ($item.Kind -in 'DeploymentPolicy', 'Variable' -and $item.Action -eq 'Unchanged') }
                'Create' { $item.Action -in 'Created', 'Added' }
                # GitHub environments are always written again, and secrets can't be compared
                'Repeat' { $item.Action -eq 'Unchanged' -or ($item.Kind -in 'GitHubEnvironment', 'Secret' -and $item.Action -eq 'Updated') }
                'PreviewUpdate' { $item.Action -like 'Would*' -or $item.Action -eq 'Unchanged' }
                'Update' { $item.Action -notlike 'Would*' }
            }
            if (-not $expected) { $item }
        })

    $pipelineCount = @(Get-SandboxPipeline -Context $Context).Count
    $counts = @(
        @{ Name = 'resource groups'; Found = @($result.ResourceGroups).Count; Expected = $Context.ResourceGroups.Count }
        @{ Name = 'security groups'; Found = @($result.SecurityGroups).Count; Expected = $Context.SecurityGroups.Count }
        @{ Name = 'identities'; Found = @($result.EnvironmentIdentities).Count; Expected = $pipelineCount }
        @{ Name = 'GitHub environments'; Found = @($result.GitHubEnvironments).Count; Expected = $pipelineCount }
    )

    $problems = @(
        if (-not $result) { 'no result' }
        if ($result.PhasesWithErrors) { "errors in $($result.PhasesWithErrors -join ', '): $($run.Errors -join ' ')" }
        foreach ($count in $counts) {
            if ($count.Found -ne $count.Expected) { "$($count.Found) $($count.Name), expected $($count.Expected)" }
        }
        if ($unexpected) {
            'unexpected: ' + (($unexpected | Select-Object -First 10 | ForEach-Object { "$($_.Kind) '$($_.Item)' is '$($_.Action)'" }) -join '; ')
        }
    )

    $summary = ($actions | Group-Object Action | Sort-Object Name | ForEach-Object { "$($_.Count) $($_.Name)" }) -join ', '
    $detail = if ($problems) { $problems -join '; ' } else { $summary }
    Test-Condition -Condition (-not $problems) -Check $Check -Detail $detail

    if ($Mode -like '*Update') {
        # GitHub environments and secrets are written on every run, so they aren't news
        $changes = @($actions | Where-Object {
                $_.Action -ne 'Unchanged' -and -not ($_.Kind -in 'GitHubEnvironment', 'Secret' -and $_.Action -in 'Updated', 'WouldUpdate')
            } | ForEach-Object { "$($_.Kind) '$($_.Item)' is '$($_.Action)'" })
        $listed = if ($changes) { $changes -join '; ' } else { 'none besides the GitHub environments and secrets' }
        Add-Result -Status INFO -Check "Platform changes: $($changes.Count)" -Detail $listed
    }
    return -not $problems
}

# The shape the checks of other parts expect, read from the config set of this run
function Get-SetupContext {
    param([object]$Global, [string]$ConfigFolder)

    $platform = Join-Path $ConfigFolder 'platform'
    $read = { param($File) Get-Content -Path (Join-Path $platform $File) -Raw | ConvertFrom-Json }

    return [pscustomobject]@{
        Global         = $Global
        Environments   = & $read 'environments.jsonc'
        ResourceGroups = @((& $read 'resource-groups.jsonc').resourceGroups)
        SecurityGroups = @((& $read 'security-groups.jsonc').securityGroups)
    }
}

# Creates the repository with the settings a sandbox needs. main stays open until its first commit is pushed
function Initialize-SandboxRepository {
    $owner, $name = $script:SandboxRepository -split '/'
    $body = @{
        name = $name; description = 'Disposable sandbox of Azure Platform Kite'; visibility = 'public'; auto_init = $true
        delete_branch_on_merge = $true
    }
    $null = Invoke-Gh -Arguments @('api', '--method', 'POST', "orgs/$owner/repos") -InputText ($body | ConvertTo-Json)

    # A new repository isn't readable at once
    $ready = Wait-ForResult -TimeoutSeconds 120 -Script {
        try { Invoke-SandboxApi -Path 'git/ref/heads/main' } catch { $null = $_ }
    }
    if (-not $ready) { throw "Repository $script:SandboxRepository has no main branch." }

    # release-please opens pull requests with the workflow token
    $null = Invoke-SandboxApi -Path 'actions/permissions/workflow' -Method PUT -Body @{
        default_workflow_permissions = 'read'; can_approve_pull_request_reviews = $true
    }
}

# Changes to main need a pull request from here on
function Protect-SandboxBranch {
    $null = Invoke-SandboxApi -Path 'rulesets' -Method POST -Body @{
        name        = 'main'
        target      = 'branch'
        enforcement = 'active'
        conditions  = @{ ref_name = @{ include = @('~DEFAULT_BRANCH'); exclude = @() } }
        rules       = @(
            @{ type = 'deletion' }
            @{ type = 'non_fast_forward' }
            @{
                type       = 'pull_request'
                parameters = @{
                    required_approving_review_count   = 0
                    dismiss_stale_reviews_on_push     = $false
                    require_code_owner_review         = $false
                    require_last_push_approval        = $false
                    required_review_thread_resolution = $false
                }
            }
        )
    }
}

# Adds the labels with Set-GitHubLabels and expects every status label to exist
function Test-SetupLabel {
    param([object]$Session)

    $run = Invoke-SetupStep -Step 'Labels' -Session $Session
    $template = Join-Path $Session.TemplateFolder 'skills/github-issue-status-labels/assets/github-labels.jsonc'
    $expected = @((Get-Content -Path $template -Raw | ConvertFrom-Json).labels.name)
    $actual = @((Invoke-SandboxApi -Path 'labels?per_page=100').name)
    $missing = @($expected | Where-Object { $_ -notin $actual })

    $detail = if ($missing -or $run.Errors) { "missing: $($missing -join ', ') $($run.Errors -join ' ')" } else { "$($expected.Count) labels" }
    Test-Condition -Condition (-not $missing -and -not $run.Errors) -Check 'Set-GitHubLabels adds the labels' -Detail $detail
}

# The workflows and sample code of this checkout, as New-PlatformWorkflow copies them, plus the label workflow. Returns
# nothing when the cmdlet fails
function Get-SetupPipeline {
    param([object]$Session)

    $run = Invoke-SetupStep -Step 'Workflow' -Session $Session
    $folder = Join-Path $Session.WorkFolder 'pipelines'
    if (-not $run.Result.Success) {
        Add-Result -Status FAIL -Check 'New-PlatformWorkflow copies the pipelines' -Detail ($run.Errors -join ' ')
        return
    }

    $assets = Join-Path $Session.TemplateFolder 'skills/github-issue-status-labels/assets'
    Copy-Item -Path (Join-Path $assets 'issue-status-labels.yml') -Destination (Join-Path $folder '.github/workflows')
    Copy-Item -Path (Join-Path $assets 'github-labels.jsonc') -Destination (Join-Path $folder '.github')

    $files = @(Get-CommitFile -Folder $folder)
    Add-Result -Status PASS -Check 'New-PlatformWorkflow copies the pipelines' -Detail "$($files.Count) files, with the label workflow"
    return $files
}

# Merges the pipelines through a pull request, which CI checks, and takes that change to prd
function Test-SetupRelease {
    param([hashtable[]]$File, [object[]]$PrdPipeline)

    $mainSha = (Invoke-SandboxApi -Path 'git/ref/heads/main').object.sha
    $headSha = Push-SandboxCommit -ParentSha $mainSha -File $File -Message $script:SetupTitle
    $null = Invoke-SandboxApi -Path 'git/refs' -Method POST -Body @{ ref = "refs/heads/$script:SetupBranch"; sha = $headSha }
    $pull = Invoke-SandboxApi -Path 'pulls' -Method POST -Body @{
        title = $script:SetupTitle; head = $script:SetupBranch; base = 'main'
        body  = 'First pipelines of the sandbox, added by the sandbox-maintainer-tests skill.'
    }
    Add-Result -Status INFO -Check 'Pipeline pull request' -Detail $pull.html_url

    $passed = $true
    foreach ($item in $script:ReleaseDeliverables) {
        $run = Test-CommitRun -Workflow "$($item.Component)-ci.yml" -Sha $headSha -Trigger 'pull_request' -Check "CI of $($item.Component) succeeds"
        if (-not $run) { $passed = $false }
    }
    if (-not $passed) { return }

    $stacksBefore = @(Get-PrdStackState -Pipeline $PrdPipeline)
    $changeSha = Merge-SandboxPullRequest -Number $pull.number -HeadSha $headSha -Title $script:SetupTitle `
        -AllowedPath $File.path -Check 'Pipeline pull request is merged'
    if (-not $changeSha) { return }
    $null = Clear-SandboxRef -Ref "heads/$script:SetupBranch"

    if ($script:SandboxBranchStrategy -eq 'release') {
        Test-ChangeToProduction -ChangeSha $changeSha -Since $pull.created_at -PrdPipeline $PrdPipeline
    } else {
        Test-ChangeDeployed -ChangeSha $changeSha -StacksBefore $stacksBefore -PrdPipeline $PrdPipeline
    }
}

function Invoke-SetupTest {
    param([string]$RepositoryRoot, [string]$KiteVersion, [switch]$DryRun)

    $target = Get-SetupTarget -KiteVersion $KiteVersion
    $problems = @(Get-SetupProblem -Target $target)
    if ($problems -and -not $DryRun) {
        Add-Result -Status FAIL -Check 'Ready for a fresh start' -Detail "$($problems -join '; '); nothing was created"
        return
    }
    foreach ($problem in $problems) { Add-Result -Status WARN -Check 'A real run would not start' -Detail $problem }
    Add-Result -Status INFO -Check 'Module version of the pipelines' -Detail $target.KiteVersion

    $workFolder = (New-Item -ItemType Directory -Path (Join-Path ([IO.Path]::GetTempPath()) "kite-setup-$([guid]::NewGuid())")).FullName
    try {
        $session = Invoke-SetupBuild -RepositoryRoot $RepositoryRoot -WorkFolder $workFolder
        if (-not $session) { return }

        $configFolder = Join-Path $workFolder 'config'
        $uniqueId = (Invoke-SetupStep -Step 'Initialize' -Session $session).Result.UniqueId
        if ($uniqueId -cnotmatch '^[A-Za-z0-9]{4,12}$') {
            Add-Result -Status FAIL -Check 'New uniqueId' -Detail "'$uniqueId' can't be used; nothing was created"
            return
        }
        $global = Edit-SetupConfig -Target $target -ConfigFolder $configFolder -UniqueId $uniqueId
        $context = Get-SetupContext -Global $global -ConfigFolder $configFolder
        Add-Result -Status INFO -Check 'uniqueId of the new sandbox' -Detail $uniqueId

        if ($DryRun) {
            # Set-PlatformProject reads the repository it targets, so it can only be previewed while one exists
            if ($target.Repository) {
                $null = Test-SetPlatformRun -Session $session -Context $context -Mode Preview -Check 'Set-PlatformProject -WhatIf previews the setup'
                $own = [pscustomobject]@{ Own = "$script:SandboxServiceShort$uniqueId"; ConfiguredGroups = @() }
                $resource = Get-SandboxResource -Target $own
                $created = @($resource.ResourceGroups) + @($resource.EntraGroups.MailNickname) | Where-Object { $_ }
                Test-Condition -Condition (-not $created) -Check 'Set-PlatformProject -WhatIf creates nothing' -Detail ($created -join ', ')
            } else {
                Add-Result -Status SKIP -Check 'Set-PlatformProject -WhatIf' -Detail 'there is no repository to preview against'
            }
            $null = Get-SetupPipeline -Session $session
            Add-Result -Status SKIP -Check 'setup (dry run)' -Detail "would create $script:SandboxRepository, set up the platform with uniqueId prefix $script:SandboxServiceShort, protect main, add the labels, merge the pipelines and release them to prd"
            return
        }

        Initialize-SandboxRepository
        Add-Result -Status PASS -Check "Created repository $script:SandboxRepository"

        # On main before anything is created in Azure or Entra, so clean-up can find it
        $files = @(
            Get-CommitFile -Folder $workFolder | Where-Object { $_.path.StartsWith('config/') }
            @{ path = '.gitignore'; mode = '100644'; content = ".tmp/`n" }
        )
        $mainSha = (Invoke-SandboxApi -Path 'git/ref/heads/main').object.sha
        $configSha = Push-SandboxCommit -ParentSha $mainSha -File $files -Message 'chore: Add platform configuration'
        $null = Invoke-SandboxApi -Path 'git/refs/heads/main' -Method PATCH -Body @{ sha = $configSha }
        Add-Result -Status PASS -Check 'Config set is on main' -Detail "$($files.Count) files"

        # Reads the pushed config set back and checks that it names this repository and subscription
        $pushed = Get-SandboxContext
        if ($pushed.Global.uniqueId -cne $uniqueId) {
            Add-Result -Status FAIL -Check 'Config set is on main' -Detail "main has uniqueId '$($pushed.Global.uniqueId)'"
            return
        }

        if (-not (Test-SetPlatformRun -Session $session -Context $context -Mode Create -Check 'Set-PlatformProject creates the platform')) { return }
        $null = Test-SetPlatformRun -Session $session -Context $context -Mode Repeat -Check 'Set-PlatformProject run again changes nothing'

        Protect-SandboxBranch
        Add-Result -Status PASS -Check 'main requires pull requests'
        Test-SetupLabel -Session $session

        $pipelineFiles = @(Get-SetupPipeline -Session $session)
        if (-not $pipelineFiles) { return }

        $prdPipelines = @(Get-SandboxPipeline -Context $context |
                Where-Object { $_.EnvironmentCode -eq 'prd' -and $_.Variables['DEPLOYMENT_STACK_NAME'] })
        Test-SetupRelease -File $pipelineFiles -PrdPipeline $prdPipelines
    } finally {
        Remove-Item -Path $workFolder -Recurse -Force -ErrorAction SilentlyContinue
    }
}
