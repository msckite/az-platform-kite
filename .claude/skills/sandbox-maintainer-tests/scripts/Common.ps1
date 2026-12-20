# Shared helpers of the sandbox-maintainer-tests skill. Dot-sourced by Invoke-SandboxTest.ps1.

# The only repository and subscriptions the sandbox parts may touch. These are deliberately not read from the sandbox
# configuration, so a changed configuration can't point a test somewhere else. clean-up and verify look in all three.
# What setup creates follows the -Subscriptions parameter: with multiple, the platform, dev and prd resource groups
# each live in a subscription of their own (stg, with the release strategy, in the dev one); with single, all of them
# live in the prd one.
$script:SandboxRepository = 'msckite/az-platform-kite-sandbox'
$script:SandboxSubscriptionId = [ordered]@{
    platform = 'fb806ddb-a9c8-4c23-ade6-4d35ba393dd7'
    dev = '78bc1153-2aea-42f9-ad6a-54f5170a4c03'
    prd = '02f3a45f-f2a6-4598-b9a3-0e5b8e8a056d'
}
# What setup creates; Invoke-SandboxTest.ps1 sets both from its parameters
$script:SandboxBranchStrategy = 'github'
$script:SandboxSubscriptionLayout = 'single'
# Part of the name of every resource and Entra group of the sandbox
$script:SandboxServiceShort = 'kitesbx'

# Starts the title of every issue a test creates, so a leftover one can be found
$script:TestIssuePrefix = '[sandbox-test]'

$script:Results = [System.Collections.Generic.List[object]]::new()
$script:CurrentPart = ''

function Add-Result {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification = 'Progress and results are console output; the pipeline carries return values.')]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('PASS', 'FAIL', 'WARN', 'SKIP', 'INFO')]
        [string]$Status,

        [Parameter(Mandatory)]
        [string]$Check,

        [string]$Detail = ''
    )

    $script:Results.Add([pscustomobject]@{ Part = $script:CurrentPart; Status = $Status; Check = $Check; Detail = $Detail })
    $line = "$Status  [$script:CurrentPart] $Check"
    if ($Detail) { $line += " - $Detail" }
    Write-Host $line
}

# Adds PASS or FAIL for a condition; the detail is shown for both
function Test-Condition {
    param(
        [Parameter(Mandatory)]
        [bool]$Condition,

        [Parameter(Mandatory)]
        [string]$Check,

        [string]$Detail = ''
    )

    $status = if ($Condition) { 'PASS' } else { 'FAIL' }
    Add-Result -Status $status -Check $Check -Detail $Detail
}

# Runs one group of checks, so an unexpected error fails that group without stopping the others
function Invoke-CheckGroup {
    param(
        [Parameter(Mandatory)]
        [string]$Name,

        [Parameter(Mandatory)]
        [scriptblock]$Script
    )

    try {
        & $Script
    } catch {
        Add-Result -Status FAIL -Check $Name -Detail "Check stopped: $($_.Exception.Message)"
    }
}

# Runs gh and returns its output as one string; throws when gh fails
function Invoke-Gh {
    param(
        [Parameter(Mandatory)]
        [string[]]$Arguments,

        [string]$InputText
    )

    # A request body goes through a file: from standard input gh can't send its length, which some endpoints reject
    $bodyFile = $null
    try {
        if ($PSBoundParameters.ContainsKey('InputText')) {
            $bodyFile = New-TemporaryFile
            Set-Content -Path $bodyFile -Value $InputText -Encoding utf8NoBOM -NoNewline
            $Arguments += '--input', $bodyFile.FullName
        }

        $output = & gh @Arguments 2>&1
        if ($LASTEXITCODE -ne 0) {
            throw "gh $($Arguments -join ' ') failed: $($output -join ' ')"
        }
    } finally {
        if ($bodyFile) { Remove-Item -Path $bodyFile }
    }

    return ($output | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] }) -join "`n"
}

# Calls a REST endpoint of the sandbox repository, e.g. 'environments'; an empty path is the repository itself
function Invoke-SandboxApi {
    param(
        [string]$Path = '',

        [ValidateSet('GET', 'POST', 'PUT', 'PATCH', 'DELETE')]
        [string]$Method = 'GET',

        [object]$Body
    )

    $uri = "repos/$script:SandboxRepository"
    if ($Path) { $uri += "/$Path" }
    $arguments = @('api', '--method', $Method, $uri)

    $json = if ($null -ne $Body) {
        Invoke-Gh -Arguments $arguments -InputText ($Body | ConvertTo-Json -Depth 10)
    } else {
        Invoke-Gh -Arguments $arguments
    }

    if ($json) { return $json | ConvertFrom-Json }
}

# Deletes a ref of the sandbox, e.g. 'heads/test/x'. Returns $false when it was already gone: the sandbox deletes the
# head branch of a merged pull request itself
function Clear-SandboxRef {
    param(
        [Parameter(Mandatory)]
        [string]$Ref
    )

    try {
        $null = Invoke-SandboxApi -Path "git/refs/$Ref" -Method DELETE
        return $true
    } catch {
        if ($_.Exception.Message -notmatch 'Reference does not exist|HTTP 404') { throw }
        return $false
    }
}

# Reports the deletion of a test ref
function Clear-TestRef {
    param(
        [Parameter(Mandatory)]
        [string]$Ref
    )

    $detail = if (Clear-SandboxRef -Ref $Ref) { 'deleted' } else { 'already deleted' }
    Add-Result -Status PASS -Check "Test ref $Ref is gone" -Detail $detail
}

# Commits files on top of a commit of the sandbox without a local clone and returns the new SHA; no branch points at
# it yet. Each file is a hashtable with path, mode and content
function Push-SandboxCommit {
    param(
        [Parameter(Mandatory)]
        [string]$ParentSha,

        [Parameter(Mandatory)]
        [hashtable[]]$File,

        [Parameter(Mandatory)]
        [string]$Message
    )

    $baseTree = (Invoke-SandboxApi -Path "git/commits/$ParentSha").tree.sha
    $entries = @($File | ForEach-Object { @{ path = $_.path; mode = $_.mode; type = 'blob'; content = $_.content.Replace("`r`n", "`n") } })

    $tree = Invoke-SandboxApi -Path 'git/trees' -Method POST -Body @{ base_tree = $baseTree; tree = $entries }
    return (Invoke-SandboxApi -Path 'git/commits' -Method POST -Body @{ message = $Message; tree = $tree.sha; parents = @($ParentSha) }).sha
}

# Polls until the script block returns something; returns $null when it doesn't within the timeout
function Wait-ForResult {
    param([scriptblock]$Script, [int]$TimeoutSeconds = 300)

    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    while ([DateTime]::UtcNow -lt $deadline) {
        $result = & $Script
        if ($result) { return $result }
        Start-Sleep -Seconds 10
    }
}

function Wait-SandboxRun {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'RunId', Justification = 'Used inside a script block, which the analyzer cannot follow.')]
    param([long]$RunId, [int]$TimeoutSeconds = 420)

    Wait-ForResult -TimeoutSeconds $TimeoutSeconds -Script {
        $run = Invoke-SandboxApi -Path "actions/runs/$RunId"
        if ($run.status -eq 'completed') { $run }
    }
}

# The jobs of a finished run. GitHub can report a run as completed before it has recorded the conclusion of every job,
# so this waits for those. Returns the jobs as last seen when they aren't complete in time
function Get-SandboxRunJob {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'RunId', Justification = 'Used inside a script block, which the analyzer cannot follow.')]
    param([long]$RunId)

    $seen = @{}
    $null = Wait-ForResult -TimeoutSeconds 120 -Script {
        $seen.Jobs = @((Invoke-SandboxApi -Path "actions/runs/$RunId/jobs").jobs)
        $unfinished = @($seen.Jobs | Where-Object { $_.status -ne 'completed' -or -not $_.conclusion })
        $seen.Jobs.Count -gt 0 -and $unfinished.Count -eq 0
    }
    return $seen.Jobs
}

# Squash-merges a pull request, but only while it changes nothing but the allowed files. Returns the SHA of the merge
# commit, or nothing when it didn't merge
function Merge-SandboxPullRequest {
    param([int]$Number, [string]$HeadSha, [string]$Title, [string[]]$AllowedPath, [string]$Check)

    # GitHub works out whether a pull request can be merged after it changes
    $pull = Wait-ForResult -TimeoutSeconds 120 -Script {
        $current = Invoke-SandboxApi -Path "pulls/$Number"
        if ($null -ne $current.mergeable) { $current }
    }
    $files = @(Invoke-SandboxApi -Path "pulls/$Number/files?per_page=100")
    # 'changed' is a file whose mode alone differs
    $other = @($files | Where-Object { $_.filename -cnotin $AllowedPath -or $_.status -notin 'added', 'modified', 'changed' })
    if (-not $files -or $other) {
        $found = ($files | ForEach-Object { "$($_.status) $($_.filename)" }) -join ', '
        Add-Result -Status FAIL -Check $Check -Detail "not merged: pull request #$Number has these changes: $found"
        return
    }
    if (-not $pull.mergeable) {
        Add-Result -Status FAIL -Check $Check -Detail "not merged: GitHub doesn't report it as mergeable, https://github.com/$script:SandboxRepository/pull/$Number"
        return
    }

    # 'sha' makes GitHub refuse the merge when the branch no longer points at the expected commit
    $merge = Invoke-SandboxApi -Path "pulls/$Number/merge" -Method PUT -Body @{ merge_method = 'squash'; sha = $HeadSha; commit_title = "$Title (#$Number)" }
    Test-Condition -Condition ([bool]$merge.merged) -Check $Check -Detail $pull.html_url
    if ($merge.merged) { return $merge.sha }
}

# The open pull requests of release-please
function Get-ReleasePullRequest {
    return @(Invoke-SandboxApi -Path 'pulls?state=open&per_page=100' |
            Where-Object { $_.head -and $_.head.ref.StartsWith('release-please--') })
}

# The last change of every prd deployment stack, to tell whether something deployed
function Get-PrdStackState {
    param([object[]]$Pipeline)

    foreach ($item in $Pipeline | Where-Object { $_.Variables['DEPLOYMENT_STACK_NAME'] }) {
        Use-SandboxSubscription -SubscriptionId $item.SubscriptionId
        $stackName = $item.Variables['DEPLOYMENT_STACK_NAME']
        $stack = Get-AzResourceGroupDeploymentStack -ResourceGroupName $item.Variables['RESOURCE_GROUP_NAME'] -Name $stackName -ErrorAction SilentlyContinue
        $state = if ($stack) { "$($stack.SystemData.LastModifiedAt.ToUniversalTime().ToString('o'))" } else { 'not deployed' }
        "$stackName=$state"
    }
}

# Reads a JSONC file from the sandbox's main branch, which is what the sandbox pipelines use
function Get-SandboxFile {
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )

    $content = Invoke-Gh -Arguments @('api', "repos/$script:SandboxRepository/contents/$($Path)?ref=main", '-H', 'Accept: application/vnd.github.raw')
    return $content | ConvertFrom-Json
}

# The subscription a resource group of the sandbox lives in
function Get-SandboxSubscriptionId {
    param([string]$ResourceGroupType)

    if ($script:SandboxSubscriptionLayout -eq 'single') { return $script:SandboxSubscriptionId.prd }
    $key = if ($ResourceGroupType -eq 'stg') { 'dev' } else { $ResourceGroupType }
    $id = $script:SandboxSubscriptionId[$key]
    if (-not $id) { throw "Resource group '$ResourceGroupType' has no sandbox subscription. Choose from: $($script:SandboxSubscriptionId.Keys -join ', ')" }
    return $id
}

# The tenant of the sandbox subscriptions. Throws when the sign-in can't reach both or they differ
function Get-SandboxAzureTenant {
    if (-not (Get-AzContext)) {
        throw 'Not signed in to Azure. Run Connect-AzAccount.'
    }
    $tenants = foreach ($id in $script:SandboxSubscriptionId.Values) {
        try {
            (Get-AzSubscription -SubscriptionId $id -ErrorAction Stop).TenantId
        } catch {
            throw "Subscription $id isn't available to the signed-in Azure account: $($_.Exception.Message)"
        }
    }
    if (@($tenants | Sort-Object -Unique).Count -ne 1) {
        throw 'The sandbox subscriptions are in different tenants.'
    }
    return @($tenants)[0]
}

# Points the Azure context at one of the sandbox subscriptions. Throws for any other, so a changed configuration can't
# lead a test elsewhere. Restore-AzureContext puts the original context back
function Use-SandboxSubscription {
    param([Parameter(Mandatory)][string]$SubscriptionId)

    if ($SubscriptionId -notin $script:SandboxSubscriptionId.Values) {
        throw "Subscription $SubscriptionId is not a sandbox subscription."
    }
    if (-not $script:OriginalAzureContext) { $script:OriginalAzureContext = Get-AzContext }
    if ((Get-AzContext).Subscription.Id -ne $SubscriptionId) {
        $null = Set-AzContext -Subscription $SubscriptionId -ErrorAction Stop
    }
}

function Restore-AzureContext {
    if ($script:OriginalAzureContext) {
        $null = Set-AzContext -Context $script:OriginalAzureContext
        $script:OriginalAzureContext = $null
    }
}

# The role assignments of a principal in every sandbox subscription
function Get-SandboxRoleAssignment {
    param([Parameter(Mandatory)][string]$ObjectId)

    foreach ($id in $script:SandboxSubscriptionId.Values) {
        Use-SandboxSubscription -SubscriptionId $id
        Get-AzRoleAssignment -ObjectId $ObjectId -ErrorAction Stop
    }
}

# Checks the sign-ins and that they point at the sandbox, then returns the sandbox configuration. Throws otherwise.
function Get-SandboxContext {
    $null = Invoke-Gh -Arguments @('auth', 'status')
    $repository = Invoke-SandboxApi
    $global = Get-SandboxFile -Path 'config/global-config.jsonc'

    $configured = "$($global.sourceControl.owner)/$($global.sourceControl.repository)"
    if ($configured -ne $script:SandboxRepository) {
        throw "The sandbox configuration names repository '$configured' instead of '$script:SandboxRepository'."
    }

    if ((Get-SandboxAzureTenant) -ne $global.tenantId) {
        throw 'The sandbox configuration names another tenant than the one of the sandbox subscriptions.'
    }

    # A saved context can hold an expired sign-in, which only shows on the first real request
    foreach ($id in $script:SandboxSubscriptionId.Values) {
        Use-SandboxSubscription -SubscriptionId $id
        $null = Get-AzResourceGroup -ErrorAction Stop
    }

    return [pscustomobject]@{
        Repository     = $repository
        Global         = $global
        Environments   = Get-SandboxFile -Path 'config/platform/environments.jsonc'
        ResourceGroups = @((Get-SandboxFile -Path 'config/platform/resource-groups.jsonc').resourceGroups)
        SecurityGroups = @((Get-SandboxFile -Path 'config/platform/security-groups.jsonc').securityGroups)
    }
}

# Fills in Kite's ${name} placeholders
function Expand-Placeholder {
    param(
        [string]$Value,

        [Parameter(Mandatory)]
        [object]$Global,

        [string]$EnvironmentCode = '',

        [string]$SubscriptionId = $script:SandboxSubscriptionId.platform
    )

    $map = @{
        serviceShort    = $Global.serviceShort
        uniqueId        = $Global.uniqueId
        displayName     = $Global.displayName
        location        = $Global.location
        regionCode      = $Global.regionCode
        subscriptionId  = $SubscriptionId
        tenantId        = $Global.tenantId
        owner           = $Global.sourceControl.owner
        repository      = $Global.sourceControl.repository
        tool            = $Global.sourceControl.tool
        environmentCode = $EnvironmentCode
    }
    if (-not $map.tool) { $map.tool = 'github' }

    foreach ($key in $map.Keys) {
        $Value = $Value.Replace('${' + $key + '}', [string]$map[$key])
    }
    return $Value
}

# One entry per configured pipeline, with its resolved GitHub environment name and branch policy
function Get-SandboxPipeline {
    param(
        [Parameter(Mandatory)]
        [object]$Context
    )

    $defaults = $Context.Environments.defaults.githubEnvironment

    foreach ($environment in $Context.Environments.environments) {
        # An environment follows the subscription of its resource group
        $group = $Context.ResourceGroups | Where-Object { $_.type -eq $environment.resourceGroupType }
        $subscriptionId = if ($group.subscriptionId) { $group.subscriptionId } else { Get-SandboxSubscriptionId -ResourceGroupType $environment.resourceGroupType }

        foreach ($pipeline in $environment.pipelines) {
            $github = $pipeline.githubEnvironment
            $policy = $github.protectionRules.deploymentBranchPolicy
            if (-not $policy) { $policy = $defaults.protectionRules.deploymentBranchPolicy }

            # A value on the environment wins over a default with the same name
            $secrets = @(@($defaults.secrets) + @($github.secrets) | Where-Object { $_ } | ForEach-Object { $_.name } | Sort-Object -Unique)
            $variables = [ordered]@{}
            foreach ($variable in @(@($defaults.variables) + @($github.variables) | Where-Object { $_ })) {
                $variables[$variable.name] = Expand-Placeholder -Value $variable.value -Global $Context.Global -EnvironmentCode $environment.environmentCode -SubscriptionId $subscriptionId
            }

            [pscustomobject]@{
                EnvironmentCode   = $environment.environmentCode
                ResourceGroupType = $environment.resourceGroupType
                SubscriptionId    = $subscriptionId
                Name              = Expand-Placeholder -Value $github.name -Global $Context.Global -EnvironmentCode $environment.environmentCode
                Branches          = @($policy.branches | Where-Object { $_ })
                Tags              = @($policy.tags | Where-Object { $_ })
                Secrets           = $secrets
                Variables         = $variables
                Identity          = $pipeline.userAssignedIdentity
            }
        }
    }
}

# The branch and tag patterns that may deploy to a GitHub environment, as 'branch:main'; empty when any ref may
function Get-DeploymentPolicy {
    param(
        [Parameter(Mandatory)]
        [object]$Environment
    )

    if (-not $Environment.deployment_branch_policy) { return @() }
    if (-not $Environment.deployment_branch_policy.custom_branch_policies) { return @('protected-branches') }

    $policies = (Invoke-SandboxApi -Path "environments/$($Environment.name)/deployment-branch-policies").branch_policies
    return @($policies | ForEach-Object { "$($_.type):$($_.name)" } | Sort-Object)
}
