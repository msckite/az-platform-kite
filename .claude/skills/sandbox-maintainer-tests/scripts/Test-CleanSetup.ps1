# Part 'clean-setup': sets up a new platform from this checkout, checks it and removes it again. Dot-sourced by
# Invoke-SandboxTest.ps1.
#
# It builds the module, creates a config set from the shipped templates with a new uniqueId, runs Set-Platform as a
# preview, for real and once more expecting no changes, and compares the result with that config set. It uses the
# sandbox subscription and its own repository, and leaves the sandbox repository and its resources alone. Nothing runs
# or deploys in GitHub Actions.
#
# A run starts only when nothing of an earlier run is left, and removes only what it created: resources named after
# its uniqueId, and the GitHub environments of its repository.

$script:CleanSetupService = 'kiteauto'
$script:CleanSetupDisplayName = 'Kite Autotests'

# Everything a run creates that still exists, of any run
function Get-CleanSetupResource {
    Get-AzResourceGroup -ErrorAction Stop |
        Where-Object { $_.ResourceGroupName -like "rg-$($script:CleanSetupService)*" } |
        ForEach-Object { "resource group $($_.ResourceGroupName)" }
    Get-AzADGroup -Filter "startswith(mailNickname,'sg-$($script:CleanSetupService)')" -ErrorAction Stop |
        ForEach-Object { "Entra group $($_.MailNickname)" }
    @((Invoke-SandboxApi -Path 'environments?per_page=100').environments) |
        Where-Object { $_.name } | ForEach-Object { "GitHub environment $($_.name)" }
}

# Read only, for part 'verify': a run that was killed couldn't remove what it created, which includes roles on the
# subscription
function Test-CleanSetupLeftover {
    $script:ApiRepository = $script:AutotestsRepository
    try {
        $left = @(Get-CleanSetupResource)
    } finally {
        $script:ApiRepository = $script:SandboxRepository
    }
    $status = if ($left) { 'WARN' } else { 'PASS' }
    Add-Result -Status $status -Check 'Nothing is left of a clean-setup run' -Detail ($left -join '; ')
}

# What stands in the way of a run; empty when it can start
function Get-CleanSetupProblem {
    $repository = Invoke-SandboxApi
    if ($repository.visibility -ne 'public') { "repository $script:AutotestsRepository is not public" }
    if (-not $repository.permissions.admin) { "no admin permission on $script:AutotestsRepository" }

    foreach ($item in Get-CleanSetupResource) { "left over from an earlier run: $item" }
}

# Runs one step of Invoke-ModuleStep.ps1 in its own process and returns its result
function Invoke-CleanSetupStep {
    param(
        [string]$Step,
        [object]$Session,
        [string]$BranchStrategy,
        [switch]$Preview
    )

    $resultPath = Join-Path $Session.WorkFolder "result-$([guid]::NewGuid()).json"
    $arguments = @(
        '-NoProfile', '-NonInteractive', '-File', "$PSScriptRoot/Invoke-ModuleStep.ps1", '-Step', $Step,
        '-ModulePath', $Session.ModulePath, '-TemplateFolder', $Session.TemplateFolder,
        '-WorkFolder', $Session.WorkFolder, '-ResultPath', $resultPath
    )
    if ($BranchStrategy) { $arguments += '-BranchStrategy', $BranchStrategy }
    if ($Preview) { $arguments += '-Preview' }

    $output = & pwsh @arguments 2>&1
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -Path $resultPath)) {
        $last = @($output | ForEach-Object { "$_" -replace '\x1b\[[0-9;]*m', '' } | Select-Object -Last 10)
        throw "Step $Step failed with exit code $LASTEXITCODE`: $($last -join ' ')"
    }

    return Get-Content -Path $resultPath -Raw | ConvertFrom-Json
}

# Points the new config set at the sandbox subscription and the autotests repository, and returns it in the shape the
# verification of part 'verify' expects
function Get-CleanSetupContext {
    param([object]$Context, [string]$ConfigFolder, [string]$UniqueId)

    $globalPath = Join-Path $ConfigFolder 'global-config.jsonc'
    $global = Get-Content -Path $globalPath -Raw | ConvertFrom-Json
    $owner, $repositoryName = $script:AutotestsRepository -split '/'

    $global.tenantId = $Context.Global.tenantId
    $global.subscriptionId = $Context.Global.subscriptionId
    $global.uniqueId = $UniqueId
    $global.serviceShort = $script:CleanSetupService
    $global.displayName = $script:CleanSetupDisplayName
    $global.sourceControl.owner = $owner
    $global.sourceControl.repository = $repositoryName
    $global.sourceControl.branchStrategy = 'release'
    $global | ConvertTo-Json -Depth 5 | Set-Content -Path $globalPath -Encoding utf8NoBOM

    $platform = Join-Path $ConfigFolder 'platform'
    $read = { param($File) Get-Content -Path (Join-Path $platform $File) -Raw | ConvertFrom-Json }

    return [pscustomobject]@{
        Repository     = Invoke-SandboxApi
        Global         = $global
        Environments   = & $read 'environments.jsonc'
        ResourceGroups = @((& $read 'resource-groups.jsonc').resourceGroups)
        SecurityGroups = @((& $read 'security-groups.jsonc').securityGroups)
    }
}

# One entry per thing Set-Platform reports an action for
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

# Runs Set-Platform and judges its result. Mode says which actions are expected: 'Preview' only intended ones, 'Create'
# only new ones, 'Repeat' no changes. Returns true when it passed
function Test-SetPlatformRun {
    param(
        [object]$Session,
        [object]$Setup,

        [ValidateSet('Preview', 'Create', 'Repeat')]
        [string]$Mode,

        [string]$Check
    )

    $run = Invoke-CleanSetupStep -Step 'Platform' -Session $Session -Preview:($Mode -eq 'Preview')
    $result = $run.Result
    if ($run.Warnings) {
        Add-Result -Status INFO -Check "$Check warnings" -Detail "$(@($run.Warnings).Count), first: $("$(@($run.Warnings)[0])".Trim())"
    }

    $actions = @(Get-SetupAction -Result $result)
    $unexpected = @(foreach ($item in $actions) {
            $expected = switch ($Mode) {
                'Preview' { $item.Action -like 'Would*' }
                'Create' { $item.Action -in 'Created', 'Added' }
                # GitHub environments are always written again, and secrets can't be compared
                'Repeat' { $item.Action -eq 'Unchanged' -or ($item.Kind -in 'GitHubEnvironment', 'Secret' -and $item.Action -eq 'Updated') }
            }
            if (-not $expected) { $item }
        })

    $pipelineCount = @(Get-SandboxPipeline -Context $Setup).Count
    $counts = @(
        @{ Name = 'resource groups'; Found = @($result.ResourceGroups).Count; Expected = $Setup.ResourceGroups.Count }
        @{ Name = 'security groups'; Found = @($result.SecurityGroups).Count; Expected = $Setup.SecurityGroups.Count }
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
    return -not $problems
}

# New-PlatformWorkflow must copy exactly the files the workflow manifest lists for a branch strategy
function Test-CleanSetupWorkflow {
    param([object]$Session)

    $manifest = Get-Content -Path (Join-Path $Session.TemplateFolder 'github/workflows/manifest.jsonc') -Raw | ConvertFrom-Json

    foreach ($strategy in 'github', 'release') {
        $run = Invoke-CleanSetupStep -Step 'Workflow' -Session $Session -BranchStrategy $strategy

        # A file that several bundles share is listed more than once
        $expected = @{}
        $files = @(
            $manifest.platform.shared; $manifest.platform.files
            foreach ($bundle in $manifest.workload, $manifest.infra) { $bundle.shared; $bundle.strategies.$strategy.files }
        )
        foreach ($file in $files) { $expected[$file.destination] = $file.source }

        $output = (Get-Item -Path (Join-Path $Session.WorkFolder "workflows-$strategy")).FullName
        $actual = @(Get-ChildItem -Path $output -Recurse -File -Force |
                ForEach-Object { [IO.Path]::GetRelativePath($output, $_.FullName).Replace('\', '/') })

        $missing = @($expected.Keys | Where-Object { $_ -notin $actual })
        $extra = @($actual | Where-Object { $_ -notin $expected.Keys })
        $different = @($actual | Where-Object { $_ -in $expected.Keys } | Where-Object {
                (Get-FileHash -Path (Join-Path $output $_)).Hash -ne (Get-FileHash -Path (Join-Path $Session.TemplateFolder $expected[$_])).Hash
            })

        $problems = @(
            if (-not $run.Result.Success) { "it reports no success: $($run.Errors -join ' ')" }
            if ($missing) { "missing: $($missing -join ', ')" }
            if ($extra) { "unlisted: $($extra -join ', ')" }
            if ($different) { "different from the template: $($different -join ', ')" }
        )
        $detail = if ($problems) { $problems -join '; ' } else { "$($actual.Count) files" }
        Test-Condition -Condition (-not $problems) -Check "New-PlatformWorkflow copies the '$strategy' workflows" -Detail $detail
    }
}

# Removes what this run created. Every item is removed on its own, so one failure doesn't leave the others behind
function Clear-CleanSetupResource {
    param([object]$Setup)

    # Without a real uniqueId the names below would match more than this run's resources
    $uniqueId = $Setup.Global.uniqueId
    if ($uniqueId -cnotmatch '^[A-Za-z0-9]{8}$') {
        throw "Nothing was removed: '$uniqueId' is not a uniqueId."
    }
    $own = "$script:CleanSetupService$uniqueId"
    $subscriptionScope = "/subscriptions/$($Setup.Global.subscriptionId)"
    $principalIds = [System.Collections.Generic.List[string]]::new()

    $configured = @(Get-SandboxPipeline -Context $Setup).Name
    $existing = @((Invoke-SandboxApi -Path 'environments?per_page=100').environments)
    foreach ($environmentName in $existing.name | Where-Object { $_ -in $configured }) {
        Invoke-CheckGroup -Name "Delete GitHub environment $environmentName" -Script {
            # The repository is spelled out, so this can only ever delete from the autotests repository
            $null = Invoke-Gh -Arguments @('api', '--method', 'DELETE', "repos/$script:AutotestsRepository/environments/$environmentName")
            Add-Result -Status PASS -Check "Deleted GitHub environment $environmentName"
        }
    }

    $groupNames = @($Setup.ResourceGroups | ForEach-Object { Expand-Placeholder -Value $_.name -Global $Setup.Global } |
            Where-Object { $_.Contains($own) })

    # Role assignments on the subscription outlive the resource groups, so they go first, while the identities exist
    foreach ($groupName in $groupNames) {
        Invoke-CheckGroup -Name "Remove subscription roles of the identities in $groupName" -Script {
            if (-not (Get-AzResourceGroup -Name $groupName -ErrorAction SilentlyContinue)) { return }
            foreach ($identity in Get-AzUserAssignedIdentity -ResourceGroupName $groupName -ErrorAction Stop) {
                # Without a principal id, role assignments of others would be looked up
                if (-not $identity.PrincipalId) { continue }
                $principalIds.Add($identity.PrincipalId)
                $assignments = @(Get-AzRoleAssignment -ObjectId $identity.PrincipalId -ErrorAction Stop |
                        Where-Object { $_.Scope -eq $subscriptionScope -and $_.ObjectId -eq $identity.PrincipalId })
                foreach ($assignment in $assignments) {
                    $null = Remove-AzRoleAssignment -ObjectId $identity.PrincipalId -RoleDefinitionName $assignment.RoleDefinitionName -Scope $subscriptionScope -ErrorAction Stop
                    Add-Result -Status PASS -Check "Removed subscription role $($assignment.RoleDefinitionName) of $($identity.Name)"
                }
            }
        }
    }

    foreach ($config in $Setup.SecurityGroups) {
        $nickname = Expand-Placeholder -Value $config.mailNickname -Global $Setup.Global
        if (-not $nickname.Contains($own)) { continue }
        Invoke-CheckGroup -Name "Delete Entra group $nickname" -Script {
            foreach ($group in Get-AzADGroup -Filter "mailNickname eq '$nickname'" -ErrorAction Stop) {
                if (-not $group.Id -or $group.MailNickname -ne $nickname) { continue }
                $null = Remove-AzADGroup -ObjectId $group.Id -ErrorAction Stop
                Add-Result -Status PASS -Check "Deleted Entra group $nickname"
            }
        }
    }

    foreach ($groupName in $groupNames) {
        Invoke-CheckGroup -Name "Delete resource group $groupName" -Script {
            if (-not (Get-AzResourceGroup -Name $groupName -ErrorAction SilentlyContinue)) { return }
            $null = Remove-AzResourceGroup -Name $groupName -Force -ErrorAction Stop
            Add-Result -Status PASS -Check "Deleted resource group $groupName"
        }
    }

    # Nothing existed before the run, so whatever is found now is left of it. Entra needs a moment to catch up
    $seen = @{}
    $null = Wait-ForResult -TimeoutSeconds 180 -Script {
        $seen.Left = @(
            Get-CleanSetupResource
            Get-AzRoleAssignment -Scope $subscriptionScope -ErrorAction Stop |
                Where-Object { $_.Scope -eq $subscriptionScope -and $_.ObjectId -in $principalIds } |
                ForEach-Object { "subscription role $($_.RoleDefinitionName) of $($_.ObjectId)" }
        )
        $seen.Left.Count -eq 0
    }
    $detail = if ($seen.Left) { "remove by hand: $($seen.Left -join '; ')" } else { '' }
    Test-Condition -Condition (-not $seen.Left) -Check 'Nothing is left of the run' -Detail $detail
}

function Invoke-CleanSetupTest {
    param([object]$Context, [string]$RepositoryRoot, [switch]$DryRun)

    $workFolder = ''
    $setup = $null
    $applied = $false
    # Sends the API calls of this part to its own repository
    $script:ApiRepository = $script:AutotestsRepository

    try {
        $problems = @(Get-CleanSetupProblem)
        if ($problems) {
            Add-Result -Status FAIL -Check 'Ready for a clean setup' -Detail "$($problems -join '; '); no attempt was made"
            return
        }

        $workFolder = (New-Item -ItemType Directory -Path (Join-Path ([IO.Path]::GetTempPath()) "kite-clean-setup-$([guid]::NewGuid())")).FullName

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

        $session = [pscustomobject]@{
            # The manifest, not the DLL: only then does the module report a version, as it does when installed
            ModulePath     = Join-Path $RepositoryRoot 'src/bin/Debug/netstandard2.0/MSCKite.Azure.Platform.psd1'
            TemplateFolder = Join-Path $RepositoryRoot 'templates'
            WorkFolder     = $workFolder
        }

        $initial = Invoke-CleanSetupStep -Step 'Initialize' -Session $session
        $setup = Get-CleanSetupContext -Context $Context -ConfigFolder (Join-Path $workFolder 'config') -UniqueId $initial.Result.UniqueId
        $uniqueId = $setup.Global.uniqueId
        if ($uniqueId -cnotmatch '^[A-Za-z0-9]{8}$' -or $uniqueId -eq $Context.Global.uniqueId) {
            Add-Result -Status FAIL -Check 'New uniqueId' -Detail "'$uniqueId' can't be used; no attempt was made"
            return
        }
        Add-Result -Status INFO -Check 'uniqueId of this run' -Detail $uniqueId
        Test-Condition -Condition ([bool]$setup.Global.kiteVersion) -Check 'New-PlatformConfigStructure fills in kiteVersion' -Detail $setup.Global.kiteVersion

        $previewed = Test-SetPlatformRun -Session $session -Setup $setup -Mode Preview -Check 'Set-Platform -WhatIf previews the whole setup'
        $created = @(Get-CleanSetupResource)
        Test-Condition -Condition (-not $created) -Check 'Set-Platform -WhatIf changes nothing' -Detail ($created -join '; ')
        if ($created -or -not $previewed) { return }

        Test-CleanSetupWorkflow -Session $session

        if ($DryRun) {
            Add-Result -Status SKIP -Check 'clean setup (dry run)' -Detail "ready. Would run Set-Platform twice for uniqueId $uniqueId, verify the result, then remove what it created"
            return
        }

        $applied = $true
        if (-not (Test-SetPlatformRun -Session $session -Setup $setup -Mode Create -Check 'Set-Platform creates the platform')) { return }

        Invoke-CheckGroup -Name 'GitHub environments' -Script { Test-SandboxEnvironment -Context $setup }
        Invoke-CheckGroup -Name 'Azure and Entra' -Script { Test-SandboxAzure -Context $setup -SkipDeploymentStack }

        $null = Test-SetPlatformRun -Session $session -Setup $setup -Mode Repeat -Check 'Set-Platform run again changes nothing'
    } finally {
        if ($setup) {
            # Also after a preview, dry run or not: if it created something by mistake, that has to go too
            Invoke-CheckGroup -Name 'Remove what the run created' -Script {
                if ($applied -or @(Get-CleanSetupResource)) { Clear-CleanSetupResource -Setup $setup }
            }
        }
        if ($workFolder) { Remove-Item -Path $workFolder -Recurse -Force -ErrorAction SilentlyContinue }
        $script:ApiRepository = $script:SandboxRepository
    }
}
