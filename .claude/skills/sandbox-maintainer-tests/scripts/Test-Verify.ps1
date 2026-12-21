# Part 'verify': read-only comparison of the sandbox with its configuration on main. Dot-sourced by
# Invoke-SandboxTest.ps1. Nothing in this file may change GitHub, Azure or Entra.

function Test-SandboxRepository {
    param([object]$Context)

    Test-Condition -Condition ($Context.Repository.visibility -eq 'public' -and $Context.Repository.default_branch -eq 'main') `
        -Check 'Repository is public with default branch main' -Detail "$($Context.Repository.visibility), $($Context.Repository.default_branch)"

    $rules = @(Invoke-SandboxApi -Path 'rules/branches/main' | ForEach-Object { $_.type })
    Test-Condition -Condition ($rules -contains 'pull_request') -Check 'main requires pull requests' -Detail "rules: $($rules -join ', ')"

    if ($Context.Global.sourceControl.branchStrategy -eq 'release') {
        $workflow = Invoke-SandboxApi -Path 'actions/permissions/workflow'
        Test-Condition -Condition $workflow.can_approve_pull_request_reviews -Check 'GitHub Actions may create pull requests (needed by release-please)'
    }

    $pinned = $Context.Global.kiteVersion
    $latest = (Invoke-Gh -Arguments @('api', 'repos/msckite/az-platform-kite/releases/latest') | ConvertFrom-Json).tag_name.TrimStart('v')
    $status = if ($pinned -eq $latest) { 'PASS' } else { 'WARN' }
    Add-Result -Status $status -Check 'kiteVersion is the latest Kite release' -Detail "pinned $pinned, latest $latest"

    $branches = @(Invoke-SandboxApi -Path 'git/matching-refs/heads/test/' | ForEach-Object { $_.ref })
    $tags = @(Invoke-SandboxApi -Path 'git/matching-refs/tags/' | ForEach-Object { $_.ref } | Where-Object { $_ -match 'prd-lock' })
    $issues = @(Invoke-SandboxApi -Path 'issues?state=open&per_page=100' |
            Where-Object { $_.title -and $_.title.StartsWith($script:TestIssuePrefix) } | ForEach-Object { "issue #$($_.number)" })
    $leftovers = @($branches) + @($tags) + @($issues) | Where-Object { $_ }
    $status = if ($leftovers) { 'WARN' } else { 'PASS' }
    Add-Result -Status $status -Check 'No leftover test branches, tags or issues' -Detail ($leftovers -join ', ')

    if ($Context.Global.sourceControl.branchStrategy -eq 'release') {
        # Part 'release-flow' refuses to start while one is open
        $open = @(Get-ReleasePullRequest | ForEach-Object { "#$($_.number) $($_.title)" })
        $status = if ($open) { 'WARN' } else { 'PASS' }
        Add-Result -Status $status -Check 'No open release pull requests' -Detail ($open -join ', ')
    }
}

function Test-SandboxEnvironment {
    param([object]$Context)

    $pipelines = @(Get-SandboxPipeline -Context $Context)
    $actual = @((Invoke-SandboxApi -Path 'environments?per_page=100').environments)

    $extra = @($actual.name | Where-Object { $_ -notin $pipelines.Name })
    if ($extra) { Add-Result -Status WARN -Check 'Environments without configuration' -Detail ($extra -join ', ') }

    foreach ($pipeline in $pipelines) {
        $name = $pipeline.Name
        $environment = $actual | Where-Object { $_.name -eq $name }
        if (-not $environment) {
            Add-Result -Status FAIL -Check "Environment $name" -Detail 'missing'
            continue
        }

        $expected = @(@($pipeline.Branches | ForEach-Object { "branch:$_" }) + @($pipeline.Tags | ForEach-Object { "tag:$_" }) | Sort-Object)
        $found = @(Get-DeploymentPolicy -Environment $environment)
        $foundText = if ($found) { $found -join ', ' } else { 'any ref' }
        Test-Condition -Condition (($expected -join ',') -eq ($found -join ',')) -Check "Environment $name deployment policy" -Detail $foundText

        # The lock the templates promise, checked apart from the configuration so a loosened configuration fails too
        if ($pipeline.EnvironmentCode -eq 'prd') {
            Test-Condition -Condition (($found -join ',') -eq 'branch:main') -Check "Environment $name accepts main only" -Detail $foundText
        }

        $secrets = @((Invoke-SandboxApi -Path "environments/$name/secrets?per_page=30").secrets.name)
        $missing = @($pipeline.Secrets | Where-Object { $_ -notin $secrets })
        $detail = if ($missing) { "missing: $($missing -join ', ')" } else { "$($pipeline.Secrets.Count) present (values can't be read)" }
        Test-Condition -Condition (-not $missing) -Check "Environment $name secrets" -Detail $detail

        $variables = @((Invoke-SandboxApi -Path "environments/$name/variables?per_page=30").variables)
        $wrong = foreach ($key in $pipeline.Variables.Keys) {
            $value = ($variables | Where-Object { $_.name -eq $key }).value
            if ($value -cne $pipeline.Variables[$key]) { "$key is '$value', expected '$($pipeline.Variables[$key])'" }
        }
        Test-Condition -Condition (-not $wrong) -Check "Environment $name variables" -Detail ($wrong -join '; ')
    }
}

# True when the principal holds the role directly on exactly this scope
function Test-RoleAssignment {
    param([object[]]$Assignments, [string]$Role, [string]$Scope)

    return [bool]($Assignments | Where-Object { $_.RoleDefinitionName -eq $Role -and $_.Scope -eq $Scope })
}

function Test-SandboxAzure {
    param([object]$Context)

    $global = $Context.Global
    $resourceGroups = @{}
    $subscriptionOf = @{}

    foreach ($config in $Context.ResourceGroups) {
        $name = Expand-Placeholder -Value $config.name -Global $global
        $subscriptionOf[$config.environmentCode] = if ($config.subscriptionId) { $config.subscriptionId } else { Get-SandboxSubscriptionId -EnvironmentCode $config.environmentCode }
        Use-SandboxSubscription -SubscriptionId $subscriptionOf[$config.environmentCode]
        $group = Get-AzResourceGroup -Name $name -ErrorAction SilentlyContinue
        if (-not $group) {
            Add-Result -Status FAIL -Check "Resource group $name" -Detail 'missing'
            continue
        }
        $resourceGroups[$config.environmentCode] = $group

        $location = Expand-Placeholder -Value $config.location -Global $global
        $wrong = @(
            if ($group.Location -ne $location) { "location is $($group.Location), expected $location" }
            foreach ($tag in $config.tags.PSObject.Properties) {
                $value = Expand-Placeholder -Value $tag.Value -Global $global
                if ($group.Tags[$tag.Name] -cne $value) { "tag $($tag.Name) is '$($group.Tags[$tag.Name])', expected '$value'" }
            }
        )
        Test-Condition -Condition (-not $wrong) -Check "Resource group $name" -Detail ($wrong -join '; ')
    }

    $subject = "$($Context.Repository.owner.login)@$($Context.Repository.owner.id)/$($Context.Repository.name)@$($Context.Repository.id)"
    $classicSubject = $Context.Repository.full_name

    foreach ($pipeline in Get-SandboxPipeline -Context $Context) {
        $group = $resourceGroups[$pipeline.EnvironmentCode]
        $identityName = Expand-Placeholder -Value $pipeline.Identity.name -Global $global -EnvironmentCode $pipeline.EnvironmentCode
        if (-not $group) {
            Add-Result -Status SKIP -Check "Identity $identityName" -Detail 'its resource group is missing'
            continue
        }

        Use-SandboxSubscription -SubscriptionId $subscriptionOf[$pipeline.EnvironmentCode]
        $identity = Get-AzUserAssignedIdentity -ResourceGroupName $group.ResourceGroupName -Name $identityName -ErrorAction SilentlyContinue
        if (-not $identity) {
            Add-Result -Status FAIL -Check "Identity $identityName" -Detail 'missing'
            continue
        }

        $credentialName = Expand-Placeholder -Value $pipeline.Identity.federatedCredential.name -Global $global -EnvironmentCode $pipeline.EnvironmentCode
        $credential = Get-AzFederatedIdentityCredential -ResourceGroupName $group.ResourceGroupName -IdentityName $identityName |
            Where-Object { $_.Name -eq $credentialName }
        $expectedSubjects = @("repo:$($subject):environment:$($pipeline.Name)", "repo:$($classicSubject):environment:$($pipeline.Name)")
        Test-Condition -Condition ([bool]$credential -and $credential.Subject -cin $expectedSubjects) `
            -Check "Identity $identityName federated credential" -Detail $(if ($credential) { $credential.Subject } else { 'missing' })

        $assignments = @(Get-SandboxRoleAssignment -ObjectId $identity.PrincipalId)
        $missing = foreach ($assignment in $pipeline.Identity.roleAssignments) {
            # A role assignment without an environmentCode applies to the environment's own resource group
            $roleEnvironment = if ($assignment.environmentCode) { $assignment.environmentCode } else { $pipeline.EnvironmentCode }
            $scope = if ($assignment.scope -eq 'subscription') { "/subscriptions/$($subscriptionOf[$roleEnvironment])" } else { $resourceGroups[$roleEnvironment].ResourceId }
            if (-not $scope -or -not (Test-RoleAssignment -Assignments $assignments -Role $assignment.role -Scope $scope)) {
                "$($assignment.role) on $(if ($assignment.scope -eq 'subscription') { 'the subscription' } else { $roleEnvironment })"
            }
        }
        $detail = if ($missing) { "missing: $($missing -join ', ')" } else { '' }
        Test-Condition -Condition (-not $missing) -Check "Identity $identityName role assignments" -Detail $detail

        $subscriptionScopes = @($script:SandboxSubscriptionId.Values | ForEach-Object { "/subscriptions/$_" })
        $unexpected = @($assignments | Where-Object {
                $assigned = $_
                $assigned.Scope -in $subscriptionScopes -and -not ($pipeline.Identity.roleAssignments | Where-Object {
                        $_.scope -eq 'subscription' -and $_.role -eq $assigned.RoleDefinitionName -and "/subscriptions/$($subscriptionOf[$(if ($_.environmentCode) { $_.environmentCode } else { $pipeline.EnvironmentCode })])" -eq $assigned.Scope
                    })
            })
        if ($unexpected) {
            Add-Result -Status WARN -Check "Identity $identityName has subscription roles the configuration doesn't list" -Detail ($unexpected.RoleDefinitionName -join ', ')
        }

        $stackName = $pipeline.Variables['DEPLOYMENT_STACK_NAME']
        if ($stackName) {
            Use-SandboxSubscription -SubscriptionId $subscriptionOf[$pipeline.EnvironmentCode]
            $stack = Get-AzResourceGroupDeploymentStack -ResourceGroupName $group.ResourceGroupName -Name $stackName -ErrorAction SilentlyContinue
            if (-not $stack) {
                Add-Result -Status WARN -Check "Deployment stack $stackName" -Detail 'not deployed yet'
            } else {
                Test-Condition -Condition ($stack.ProvisioningState -eq 'succeeded') -Check "Deployment stack $stackName" -Detail $stack.ProvisioningState
            }
        }
    }

    foreach ($config in $Context.SecurityGroups) {
        $displayName = Expand-Placeholder -Value $config.displayName -Global $global
        $mailNickname = Expand-Placeholder -Value $config.mailNickname -Global $global
        $entraGroup = @(Get-AzADGroup -Filter "mailNickname eq '$mailNickname'")
        if ($entraGroup.Count -ne 1) {
            Add-Result -Status FAIL -Check "Entra group $displayName" -Detail "$($entraGroup.Count) groups with mail nickname $mailNickname"
            continue
        }

        $assignments = @(Get-SandboxRoleAssignment -ObjectId $entraGroup[0].Id)
        $missing = foreach ($assignment in $config.roleAssignments) {
            $scope = $resourceGroups[$assignment.environmentCode].ResourceId
            if (-not $scope -or -not (Test-RoleAssignment -Assignments $assignments -Role $assignment.role -Scope $scope)) {
                "$($assignment.role) on $($assignment.environmentCode)"
            }
        }
        $wrong = @(
            if ($entraGroup[0].DisplayName -cne $displayName) { "display name is '$($entraGroup[0].DisplayName)'" }
            if ($missing) { "missing: $($missing -join ', ')" }
        )
        Test-Condition -Condition (-not $wrong) -Check "Entra group $displayName" -Detail ($wrong -join '; ')
    }
}

function Test-SandboxRun {
    $workflows = @((Invoke-SandboxApi -Path 'actions/workflows?per_page=100').workflows | Where-Object { $_.state -eq 'active' })
    $files = @(Invoke-SandboxApi -Path 'contents/.github/workflows?ref=main' | ForEach-Object { $_.path })

    foreach ($workflow in $workflows | Where-Object { $_.path -in $files }) {
        $run = (Invoke-SandboxApi -Path "actions/workflows/$($workflow.id)/runs?branch=main&per_page=1").workflow_runs | Select-Object -First 1
        $check = "Latest run on main of '$($workflow.name)'"
        if (-not $run) {
            Add-Result -Status SKIP -Check $check -Detail 'no run on main'
            continue
        }

        # A warning, not a failure: part 'prd-lock' leaves an expected failed release run behind
        $status = if ($run.conclusion -in 'success', 'skipped') { 'PASS' } else { 'WARN' }
        $result = if ($run.conclusion) { $run.conclusion } else { $run.status }
        Add-Result -Status $status -Check $check -Detail "$result, $($run.html_url)"
    }
}

function Invoke-VerifyTest {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Context', Justification = 'Used inside script blocks, which the analyzer cannot follow.')]
    param([object]$Context)

    Invoke-CheckGroup -Name 'Repository' -Script { Test-SandboxRepository -Context $Context }
    Invoke-CheckGroup -Name 'GitHub environments' -Script { Test-SandboxEnvironment -Context $Context }
    Invoke-CheckGroup -Name 'Azure and Entra' -Script { Test-SandboxAzure -Context $Context }
    Invoke-CheckGroup -Name 'Workflow runs' -Script { Test-SandboxRun }
}
