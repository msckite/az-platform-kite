# Part 'clean-up': removes the sandbox from Azure and Entra, which is whatever carries its serviceShort and uniqueId.
# Deleting the repository is the maintainer's step. Dot-sourced by Invoke-SandboxTest.ps1.
#
# The configuration on the sandbox's main says what the uniqueId is, so the repository may only be deleted once Azure
# and Entra are clean, and the part says when that is. Resources with the sandbox's serviceShort but another uniqueId,
# or without a configuration to go by, are only listed.

# The sandbox repository, or nothing when it doesn't exist
function Get-SandboxRepository {
    try {
        return Invoke-SandboxApi
    } catch {
        if ($_.Exception.Message -notmatch 'HTTP 404') { throw }
    }
}

# A configuration file on the sandbox's main, or nothing when it doesn't exist
function Get-OptionalSandboxFile {
    param([string]$Path)

    try {
        return Get-SandboxFile -Path $Path
    } catch {
        if ($_.Exception.Message -notmatch 'HTTP 404') { throw }
    }
}

# What to remove. Throws when it isn't certain that all of it belongs to the sandbox
function Get-CleanUpTarget {
    $null = Invoke-Gh -Arguments @('auth', 'status')

    $tenantId = Get-SandboxAzureTenant

    $target = [pscustomobject]@{
        SubscriptionScopes = @($script:SandboxSubscriptionId.Values | ForEach-Object { "/subscriptions/$_" })
        Repository         = Get-SandboxRepository
        # serviceShort and uniqueId; empty when there is no configuration to read them from
        Own                = ''
        ConfiguredGroups   = @()
    }
    if (-not $target.Repository) { return $target }

    # GitHub answers for a renamed repository under its old name too
    if ($target.Repository.full_name -cne $script:SandboxRepository) {
        throw "'$script:SandboxRepository' leads to repository '$($target.Repository.full_name)'."
    }

    $global = Get-OptionalSandboxFile -Path 'config/global-config.jsonc'
    if (-not $global) { return $target }

    $configured = "$($global.sourceControl.owner)/$($global.sourceControl.repository)"
    if ($configured -ne $script:SandboxRepository) {
        throw "The sandbox configuration names repository '$configured' instead of '$script:SandboxRepository'."
    }
    if ($global.tenantId -ne $tenantId) {
        throw 'The sandbox configuration names another tenant than the one of the sandbox subscriptions.'
    }
    if ($global.serviceShort -cne $script:SandboxServiceShort) {
        throw "The sandbox configuration has serviceShort '$($global.serviceShort)' instead of '$script:SandboxServiceShort'."
    }
    if ($global.uniqueId -cnotmatch '^[A-Za-z0-9]{4,12}$') {
        throw "The sandbox configuration has uniqueId '$($global.uniqueId)', which can't be used to find its resources."
    }
    $target.Own = "$($global.serviceShort)$($global.uniqueId)"

    $groups = Get-OptionalSandboxFile -Path 'config/platform/security-groups.jsonc'
    $target.ConfiguredGroups = @($groups.securityGroups | Where-Object { $_ } |
            ForEach-Object { Expand-Placeholder -Value $_.mailNickname -Global $global } |
            Where-Object { $_.Contains($target.Own) })

    return $target
}

# The resource groups and Entra groups of the sandbox, and those of its serviceShort that aren't
function Get-SandboxResource {
    param([object]$Target)

    $service = $script:SandboxServiceShort
    # Resource group name -> the subscription it is in
    $subscription = @{}
    foreach ($id in $script:SandboxSubscriptionId.Values) {
        Use-SandboxSubscription -SubscriptionId $id
        foreach ($group in Get-AzResourceGroup -ErrorAction Stop | Where-Object { $_.ResourceGroupName -like "*$service*" }) {
            $subscription[$group.ResourceGroupName] = $id
        }
    }
    $resourceGroups = @($subscription.Keys | Sort-Object)
    $entraGroups = @(
        Get-AzADGroup -Filter "startswith(mailNickname,'sg-$service')" -ErrorAction Stop
        foreach ($nickname in $Target.ConfiguredGroups) { Get-AzADGroup -Filter "mailNickname eq '$nickname'" -ErrorAction Stop }
    ) | Where-Object { $_.Id } | Sort-Object -Property Id -Unique

    $isOwn = { param($Name) [bool]$Target.Own -and $Name -like "*$($Target.Own)*" }

    return [pscustomobject]@{
        ResourceGroups = @($resourceGroups | Where-Object { & $isOwn $_ })
        Subscription   = $subscription
        EntraGroups    = @($entraGroups | Where-Object { & $isOwn $_.MailNickname })
        Others         = @(
            $resourceGroups | Where-Object { -not (& $isOwn $_) } | ForEach-Object { "resource group $_" }
            $entraGroups | Where-Object { -not (& $isOwn $_.MailNickname) } | ForEach-Object { "Entra group $($_.MailNickname)" }
        )
    }
}

# The roles on the subscription that the identities and Entra groups of the sandbox hold. These outlive the resource
# groups
function Get-SandboxSubscriptionRole {
    param([object]$Target, [object]$Resource)

    $principals = @(
        foreach ($groupName in $Resource.ResourceGroups) {
            Use-SandboxSubscription -SubscriptionId $Resource.Subscription[$groupName]
            Get-AzUserAssignedIdentity -ResourceGroupName $groupName -ErrorAction Stop |
                ForEach-Object { [pscustomobject]@{ Id = $_.PrincipalId; Name = $_.Name } }
        }
        $Resource.EntraGroups | ForEach-Object { [pscustomobject]@{ Id = $_.Id; Name = $_.MailNickname } }
    )

    # Without a principal id, role assignments of others would be found
    foreach ($principal in $principals | Where-Object { $_.Id }) {
        Get-SandboxRoleAssignment -ObjectId $principal.Id |
            Where-Object { $_.Scope -in $Target.SubscriptionScopes -and $_.ObjectId -eq $principal.Id } |
            ForEach-Object { [pscustomobject]@{ PrincipalId = $principal.Id; Principal = $principal.Name; Role = $_.RoleDefinitionName; Scope = $_.Scope } }
    }
}

# What stands in the way of a real run
function Get-CleanUpProblem {
    param([object]$Target)

    if (-not $Target.Repository) { return }

    # A running deployment would create resources while they're being deleted
    $runs = @((Invoke-SandboxApi -Path 'actions/runs?per_page=100').workflow_runs)
    foreach ($run in $runs | Where-Object { $_.status -and $_.status -ne 'completed' }) {
        "a workflow run is still active: $($run.html_url)"
    }
}

# The local clone of the sandbox: a sibling folder of this repository
function Get-LocalSandboxClone {
    param([string]$RepositoryRoot)

    return Join-Path (Split-Path -Path $RepositoryRoot -Parent) ($script:SandboxRepository -split '/')[1]
}

# Empties the local clone of the sandbox, which a new sandbox makes stale. The folder itself stays, since a terminal or
# editor may have it open. Only a clone of the sandbox repository is touched
function Clear-LocalSandboxClone {
    param([string]$RepositoryRoot, [switch]$DryRun)

    $path = Get-LocalSandboxClone -RepositoryRoot $RepositoryRoot
    $content = @(if (Test-Path -LiteralPath $path -PathType Container) { Get-ChildItem -LiteralPath $path -Force })
    if (-not $content) {
        Add-Result -Status PASS -Check 'No local clone of the sandbox to remove' -Detail $path
        return
    }

    $origin = (& git -C $path remote get-url origin 2>$null) -join ''
    $repository = ($script:SandboxRepository -replace '[.]', '[.]')
    if ($LASTEXITCODE -ne 0 -or $origin -inotmatch "github[.]com[:/]$repository(?:[.]git)?/?$") {
        Add-Result -Status WARN -Check 'Local folder not removed, because it is not a clone of the sandbox' -Detail $path
        return
    }

    if ($DryRun) {
        Add-Result -Status INFO -Check "Would remove the $($content.Count) items in the local clone of the sandbox" -Detail $path
        return
    }
    try {
        $content | Remove-Item -Recurse -Force -ErrorAction Stop
        Add-Result -Status PASS -Check 'Removed the content of the local clone of the sandbox' -Detail $path
    } catch {
        Add-Result -Status FAIL -Check 'Remove the content of the local clone of the sandbox' -Detail "$($_.Exception.Message); $path"
    }
}

# Removes the sandbox from Azure and Entra and empties its local clone. The clone stays when Azure or Entra aren't clean
function Invoke-CleanUpTest {
    param([string]$RepositoryRoot, [switch]$DryRun)

    Invoke-AzureCleanUp -DryRun:$DryRun
    if ($script:Results | Where-Object { $_.Part -eq 'clean-up' -and $_.Status -eq 'FAIL' }) { return }
    Clear-LocalSandboxClone -RepositoryRoot $RepositoryRoot -DryRun:$DryRun
}

# Removes the sandbox from Azure and Entra. Every item is removed on its own, so one failure doesn't leave the others
function Clear-SandboxAzure {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Target', Justification = 'Used inside a script block, which the analyzer cannot follow.')]
    param([object]$Target, [object]$Resource, [object[]]$Role)

    foreach ($assignment in $Role) {
        $label = "subscription role $($assignment.Role) of $($assignment.Principal) on $($assignment.Scope)"
        Invoke-CheckGroup -Name "Remove $label" -Script {
            Use-SandboxSubscription -SubscriptionId $assignment.Scope.Split('/')[-1]
            $null = Remove-AzRoleAssignment -ObjectId $assignment.PrincipalId -RoleDefinitionName $assignment.Role -Scope $assignment.Scope -ErrorAction Stop
            Add-Result -Status PASS -Check "Removed $label"
        }
    }

    foreach ($group in $Resource.EntraGroups) {
        Invoke-CheckGroup -Name "Delete Entra group $($group.MailNickname)" -Script {
            $null = Remove-AzADGroup -ObjectId $group.Id -ErrorAction Stop
            Add-Result -Status PASS -Check "Deleted Entra group $($group.MailNickname)"
        }
    }

    foreach ($groupName in $Resource.ResourceGroups) {
        Invoke-CheckGroup -Name "Delete resource group $groupName" -Script {
            Use-SandboxSubscription -SubscriptionId $Resource.Subscription[$groupName]
            $null = Remove-AzResourceGroup -Name $groupName -Force -ErrorAction Stop
            Add-Result -Status PASS -Check "Deleted resource group $groupName"
        }
    }
}

# What of the removed items still exists. Entra needs a moment to catch up, so this waits for them to disappear
function Get-CleanUpRemainder {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Target', Justification = 'Used inside a script block, which the analyzer cannot follow.')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Role', Justification = 'Used inside a script block, which the analyzer cannot follow.')]
    param([object]$Target, [object[]]$Role)

    $seen = @{}
    $null = Wait-ForResult -TimeoutSeconds 180 -Script {
        $current = Get-SandboxResource -Target $Target
        $seen.Left = @(
            $current.ResourceGroups | ForEach-Object { "resource group $_" }
            $current.EntraGroups | ForEach-Object { "Entra group $($_.MailNickname)" }
            foreach ($scope in $Target.SubscriptionScopes | Where-Object { $Role }) {
                Use-SandboxSubscription -SubscriptionId $scope.Split('/')[-1]
                Get-AzRoleAssignment -Scope $scope -ErrorAction Stop |
                    Where-Object { $_.Scope -eq $scope -and $_.ObjectId -in $Role.PrincipalId } |
                    ForEach-Object { "subscription role $($_.RoleDefinitionName) of $($_.ObjectId) on $scope" }
            }
        )
        $seen.Left.Count -eq 0
    }
    return $seen.Left
}

# Reports the step that is left to the maintainer, while there is a repository
function Add-RepositoryStep {
    param([object]$Target)

    if (-not $Target.Repository) { return }
    Add-Result -Status INFO -Check 'Your step: delete the repository, once Azure and Entra are clean' `
        -Detail "https://github.com/$script:SandboxRepository/settings"
}

function Invoke-AzureCleanUp {
    param([switch]$DryRun)

    $target = Get-CleanUpTarget
    $resource = Get-SandboxResource -Target $target
    $roles = @(Get-SandboxSubscriptionRole -Target $target -Resource $resource)

    if ($resource.Others) {
        $reason = if ($target.Own) { "they don't carry '$($target.Own)'" } else { 'there is no sandbox configuration to identify them' }
        Add-Result -Status WARN -Check "Not removed, because $reason" -Detail ($resource.Others -join '; ')
    }

    $items = @(
        $roles | ForEach-Object { "subscription role $($_.Role) of $($_.Principal) on $($_.Scope)" }
        $resource.EntraGroups | ForEach-Object { "Entra group $($_.MailNickname)" }
        $resource.ResourceGroups | ForEach-Object { "resource group $_" }
    )
    if (-not $items) {
        Add-Result -Status PASS -Check 'Nothing to remove in Azure and Entra'
        Add-RepositoryStep -Target $target
        return
    }
    $problems = @(Get-CleanUpProblem -Target $target)

    if ($DryRun) {
        foreach ($item in $items) { Add-Result -Status INFO -Check "Would delete $item" }
        foreach ($problem in $problems) { Add-Result -Status WARN -Check 'A real run would not start' -Detail $problem }
        Add-Result -Status SKIP -Check 'clean-up (dry run)' -Detail "$($items.Count) items would be deleted"
        Add-RepositoryStep -Target $target
        return
    }
    if ($problems) {
        Add-Result -Status FAIL -Check 'Ready to clean up' -Detail "$($problems -join '; '); nothing was removed"
        return
    }

    Clear-SandboxAzure -Target $target -Resource $resource -Role $roles
    $left = @(Get-CleanUpRemainder -Target $target -Role $roles)
    if ($left) {
        Add-Result -Status FAIL -Check 'Azure and Entra are clean' -Detail "$($left -join '; '); keep the repository and run the part again"
        return
    }
    Add-Result -Status PASS -Check 'Azure and Entra are clean'
    Add-RepositoryStep -Target $target
}
