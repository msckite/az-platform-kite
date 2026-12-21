$ErrorActionPreference = 'Stop'

# Every resource group names the subscription it lives in; the active Az subscription is only where a run starts
Describe 'Platform resource groups in several subscriptions' {
    BeforeAll {
        $modulePath = if ($env:MODULE_UNDER_TEST) {
            Convert-Path $env:MODULE_UNDER_TEST
        } else {
            Convert-Path (Join-Path (Get-Location) 'src\bin\Debug\netstandard2.0\MSCKite.Azure.Platform.dll')
        }

        Import-Module $modulePath -Force

        $script:Primary = '22222222-2222-2222-2222-222222222222'
        $script:Secondary = '33333333-3333-3333-3333-333333333333'

        # Stand-ins for the Az cmdlets. State lives in script scope, which the stand-ins share with the tests
        function Get-AzContext {
            [PSCustomObject]@{
                Account      = [PSCustomObject]@{ Id = 'tester@example.com' }
                Tenant       = [PSCustomObject]@{ Id = '11111111-1111-1111-1111-111111111111' }
                Subscription = [PSCustomObject]@{ Id = $script:KiteTestActiveSubscription; Name = 'Test Subscription' }
                Environment  = [PSCustomObject]@{ Name = 'AzureCloud' }
            }
        }

        function Set-AzContext {
            [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test stand-in that only records the subscription.')]
            param($SubscriptionId)
            $script:KiteTestActiveSubscription = $SubscriptionId
            $script:KiteTestSwitches += $SubscriptionId
        }

        function Get-AzSubscription {
            param($SubscriptionId, $TenantId)
            if ($SubscriptionId -eq '99999999-9999-9999-9999-999999999999') { throw 'Subscription not found.' }
            [PSCustomObject]@{ Id = $SubscriptionId; TenantId = $TenantId }
        }

        function Get-AzResourceGroup {
            param($Name)
            $key = "$($script:KiteTestActiveSubscription)/$Name"
            if ($script:KiteTestResourceGroups.ContainsKey($key)) {
                [PSCustomObject]@{
                    ResourceGroupName = $Name
                    Location          = 'westeurope'
                    ResourceId        = "/subscriptions/$($script:KiteTestActiveSubscription)/resourceGroups/$Name"
                    Tags              = @{}
                }
            }
        }

        function New-AzResourceGroup {
            [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test stand-in that only records the resource group.')]
            [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Mirrors the real cmdlet signature.')]
            param($Name, $Location, $Tag)
            $script:KiteTestResourceGroups["$($script:KiteTestActiveSubscription)/$Name"] = $true
        }

        $script:GlobalConfig = @'
{
  "templateVersion": "2.0.0",
  "tenantId": "11111111-1111-1111-1111-111111111111",
  "uniqueId": "testid",
  "serviceShort": "tst",
  "displayName": "Test Service",
  "location": "westeurope",
  "regionCode": "weu",
  "sourceControl": { "tool": "github", "owner": "msckite", "repository": "az-platform-kite", "branchStrategy": "github" }
}
'@
    }

    BeforeEach {
        $script:KiteTestActiveSubscription = $script:Primary
        $script:KiteTestSwitches = @()
        $script:KiteTestResourceGroups = @{}
    }

    AfterAll {
        Remove-Module MSCKite.Azure.Platform -ErrorAction SilentlyContinue
        # State lives in script scope and goes away with the file
    }

    It 'creates each resource group in its own subscription and leaves the active subscription as it was' {
        $global = Join-Path $TestDrive 'global.jsonc'
        $platform = Join-Path $TestDrive 'resource-groups.jsonc'
        $script:GlobalConfig | Set-Content -Path $global
        @"
{
  "templateVersion": "5.0.0",
  "resourceGroups": [
    { "environmentCode": "dev", "name": "rg-dev", "location": "westeurope", "subscriptionId": "$script:Primary" },
    { "environmentCode": "prd", "name": "rg-prd", "location": "westeurope", "subscriptionId": "$script:Secondary" }
  ]
}
"@ | Set-Content -Path $platform

        $result = Set-PlatformResourceGroup -GlobalConfigPath $global -ResourceGroupsConfigPath $platform

        $dev = $result | Where-Object { $_.EnvironmentCode -eq 'dev' }
        $prd = $result | Where-Object { $_.EnvironmentCode -eq 'prd' }
        $dev.SubscriptionId | Should -Be $script:Primary
        $dev.ResourceId | Should -Be "/subscriptions/$script:Primary/resourceGroups/rg-dev"
        $prd.SubscriptionId | Should -Be $script:Secondary
        $prd.ResourceId | Should -Be "/subscriptions/$script:Secondary/resourceGroups/rg-prd"
        $prd.Action | Should -Be 'Created'
        $script:KiteTestResourceGroups.Keys | Should -Contain "$script:Secondary/rg-prd"
        $script:KiteTestResourceGroups.Keys | Should -Not -Contain "$script:Primary/rg-prd"
        $script:KiteTestSwitches | Should -Be @($script:Secondary, $script:Primary)
        $script:KiteTestActiveSubscription | Should -Be $script:Primary
    }

    It 'reports the subscription a resource group would be created in under -WhatIf' {
        $global = Join-Path $TestDrive 'global.jsonc'
        $platform = Join-Path $TestDrive 'resource-groups-whatif.jsonc'
        $script:GlobalConfig | Set-Content -Path $global
        "{`"templateVersion`":`"5.0.0`",`"resourceGroups`":[{`"environmentCode`":`"prd`",`"name`":`"rg-prd`",`"location`":`"westeurope`",`"subscriptionId`":`"$script:Secondary`"}]}" | Set-Content -Path $platform

        $result = Set-PlatformResourceGroup -GlobalConfigPath $global -ResourceGroupsConfigPath $platform -WhatIf

        $result.Action | Should -Be 'WouldCreate'
        $result.ResourceId | Should -Be "/subscriptions/$script:Secondary/resourceGroups/rg-prd"
        $script:KiteTestResourceGroups.Count | Should -Be 0
        $script:KiteTestActiveSubscription | Should -Be $script:Primary
    }

    It 'does not switch the Azure context when every resource group uses the active subscription' {
        $global = Join-Path $TestDrive 'global.jsonc'
        $platform = Join-Path $TestDrive 'resource-groups-single.jsonc'
        $script:GlobalConfig | Set-Content -Path $global
        "{`"templateVersion`":`"5.0.0`",`"resourceGroups`":[{`"environmentCode`":`"dev`",`"name`":`"rg-dev`",`"location`":`"westeurope`",`"subscriptionId`":`"$script:Primary`"},{`"environmentCode`":`"stg`",`"name`":`"rg-stg`",`"location`":`"westeurope`",`"subscriptionId`":`"$script:Primary`"}]}" | Set-Content -Path $platform

        Set-PlatformResourceGroup -GlobalConfigPath $global -ResourceGroupsConfigPath $platform | Out-Null

        $script:KiteTestSwitches.Count | Should -Be 0
    }

    It 'works from an active subscription that no resource group uses' {
        $global = Join-Path $TestDrive 'global.jsonc'
        $platform = Join-Path $TestDrive 'resource-groups-other.jsonc'
        $script:GlobalConfig | Set-Content -Path $global
        "{`"templateVersion`":`"5.0.0`",`"resourceGroups`":[{`"environmentCode`":`"prd`",`"name`":`"rg-prd`",`"location`":`"westeurope`",`"subscriptionId`":`"$script:Secondary`"}]}" | Set-Content -Path $platform

        Set-PlatformResourceGroup -GlobalConfigPath $global -ResourceGroupsConfigPath $platform | Out-Null

        $script:KiteTestResourceGroups.Keys | Should -Contain "$script:Secondary/rg-prd"
        $script:KiteTestActiveSubscription | Should -Be $script:Primary
    }

    It 'throws when a resource group has no subscriptionId' {
        $global = Join-Path $TestDrive 'global.jsonc'
        $platform = Join-Path $TestDrive 'resource-groups-nosubscription.jsonc'
        $script:GlobalConfig | Set-Content -Path $global
        '{"templateVersion":"5.0.0","resourceGroups":[{"environmentCode":"dev","name":"rg-dev","location":"westeurope"}]}' | Set-Content -Path $platform

        { Set-PlatformResourceGroup -GlobalConfigPath $global -ResourceGroupsConfigPath $platform } | Should -Throw '*Resource group ''dev'' must have a non-empty "subscriptionId"*'
    }

    It 'stops before changing anything when a resource group subscription is not accessible' {
        $global = Join-Path $TestDrive 'global.jsonc'
        $platform = Join-Path $TestDrive 'resource-groups-denied.jsonc'
        $script:GlobalConfig | Set-Content -Path $global
        "{`"templateVersion`":`"5.0.0`",`"resourceGroups`":[{`"environmentCode`":`"dev`",`"name`":`"rg-dev`",`"location`":`"westeurope`",`"subscriptionId`":`"$script:Primary`"},{`"environmentCode`":`"prd`",`"name`":`"rg-prd`",`"location`":`"westeurope`",`"subscriptionId`":`"99999999-9999-9999-9999-999999999999`"}]}" | Set-Content -Path $platform

        { Set-PlatformResourceGroup -GlobalConfigPath $global -ResourceGroupsConfigPath $platform } | Should -Throw '*99999999-9999-9999-9999-999999999999*cannot access*'
        $script:KiteTestResourceGroups.Count | Should -Be 0
    }

    It 'reports an unresolved placeholder in a resource group subscriptionId' {
        $global = Join-Path $TestDrive 'global.jsonc'
        $platform = Join-Path $TestDrive 'resource-groups-badsubscription.jsonc'
        $script:GlobalConfig | Set-Content -Path $global
        '{"templateVersion":"5.0.0","resourceGroups":[{"environmentCode":"dev","name":"rg-dev","location":"westeurope","subscriptionId":"${bogus}"}]}' | Set-Content -Path $platform

        { Set-PlatformResourceGroup -GlobalConfigPath $global -ResourceGroupsConfigPath $platform } | Should -Throw '*Unresolved placeholder*bogus*'
    }

    It 'rejects the removed subscriptionId on a role assignment by requiring an environmentCode' {
        $global = Join-Path $TestDrive 'global.jsonc'
        $platform = Join-Path $TestDrive 'security-groups-noresourcegroup.jsonc'
        $script:GlobalConfig | Set-Content -Path $global
        '{"templateVersion":"5.0.0","resourceGroups":[],"securityGroups":[{"displayName":"Devs","mailNickname":"sg-devs","roleAssignments":[{"role":"Contributor","scope":"subscription","subscriptionId":"33333333-3333-3333-3333-333333333333"}]}]}' | Set-Content -Path $platform

        { Set-PlatformSecurityGroup -GlobalConfigPath $global -ResourceGroupsConfigPath $platform -SecurityGroupsConfigPath $platform } | Should -Throw '*role assignment without an "environmentCode"*'
    }
}
