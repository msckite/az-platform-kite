$ErrorActionPreference = 'Stop'

Describe 'Set-PlatformSecurityGroup' {
    BeforeAll {
        $modulePath = if ($env:MODULE_UNDER_TEST) {
            Convert-Path $env:MODULE_UNDER_TEST
        } else {
            Convert-Path (Join-Path (Get-Location) 'src\bin\Debug\netstandard2.0\MSCKite.Azure.Platform.dll')
        }

        Import-Module $modulePath -Force

        # Shadows the real Az.Accounts cmdlet so the cmdlet's sign-in check passes without a real Azure login;
        # the underlying Az.Resources cmdlets still run for real and no-op gracefully when unauthenticated
        # Every subscription the config names is visible to the fake sign-in
        function Get-AzSubscription {
            [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Mirrors the real cmdlet signature.')]
            param($SubscriptionId, $TenantId)
            [PSCustomObject]@{ Id = $SubscriptionId }
        }

        function Get-AzContext {
            [PSCustomObject]@{
                Account      = [PSCustomObject]@{ Id = 'tester@example.com' }
                Tenant       = [PSCustomObject]@{ Id = '11111111-1111-1111-1111-111111111111' }
                Subscription = [PSCustomObject]@{ Id = '22222222-2222-2222-2222-222222222222'; Name = 'Test Subscription' }
                Environment  = [PSCustomObject]@{ Name = 'AzureCloud' }
            }
        }

        $script:ValidGlobalConfig = @'
{
  "templateVersion": "1.0.0",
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

    AfterAll {
        Remove-Module MSCKite.Azure.Platform -ErrorAction SilentlyContinue
    }

    It 'throws when the global config file does not exist' {
        $global = Join-Path $TestDrive 'missing-global.jsonc'
        $platform = Join-Path $TestDrive 'platform.jsonc'
        '{"templateVersion":"1.0.0","resourceGroups":[],"securityGroups":[]}' | Set-Content -Path $platform

        { Set-PlatformSecurityGroup -GlobalConfigPath $global -ResourceGroupsConfigPath $platform -SecurityGroupsConfigPath $platform } | Should -Throw '*Global config file not found*'
    }

    It 'throws when the platform config does not have a securityGroups array' {
        $global = Join-Path $TestDrive 'global.jsonc'
        $platform = Join-Path $TestDrive 'platform-noarray.jsonc'
        $script:ValidGlobalConfig | Set-Content -Path $global
        '{"templateVersion":"1.0.0","resourceGroups":[]}' | Set-Content -Path $platform

        { Set-PlatformSecurityGroup -GlobalConfigPath $global -ResourceGroupsConfigPath $platform -SecurityGroupsConfigPath $platform } | Should -Throw '*must contain a "securityGroups" array*'
    }

    It 'reads each phase from its own config file and names the file that is wrong' {
        $global = Join-Path $TestDrive 'global.jsonc'
        $resourceGroups = Join-Path $TestDrive 'split-resource-groups.jsonc'
        $securityGroups = Join-Path $TestDrive 'split-security-groups.jsonc'
        $script:ValidGlobalConfig | Set-Content -Path $global
        '{"templateVersion":"2.0.0","resourceGroups":[]}' | Set-Content -Path $resourceGroups
        '{"templateVersion":"2.0.0"}' | Set-Content -Path $securityGroups

        { Set-PlatformSecurityGroup -GlobalConfigPath $global -ResourceGroupsConfigPath $resourceGroups -SecurityGroupsConfigPath $securityGroups } | Should -Throw '*split-security-groups.jsonc*securityGroups*'
    }

    It 'throws when a security group is missing a mailNickname' {
        $global = Join-Path $TestDrive 'global.jsonc'
        $platform = Join-Path $TestDrive 'platform-nomail.jsonc'
        $script:ValidGlobalConfig | Set-Content -Path $global
        '{"templateVersion":"1.0.0","resourceGroups":[],"securityGroups":[{"displayName":"Devs","roleAssignments":[{"role":"Contributor","environmentCode":"dev"}]}]}' | Set-Content -Path $platform

        { Set-PlatformSecurityGroup -GlobalConfigPath $global -ResourceGroupsConfigPath $platform -SecurityGroupsConfigPath $platform } | Should -Throw '*must have a non-empty "mailNickname"*'
    }

    It 'throws when a security group has no roleAssignments' {
        $global = Join-Path $TestDrive 'global.jsonc'
        $platform = Join-Path $TestDrive 'platform-noroles.jsonc'
        $script:ValidGlobalConfig | Set-Content -Path $global
        '{"templateVersion":"1.0.0","resourceGroups":[],"securityGroups":[{"displayName":"Devs","mailNickname":"sg-devs","roleAssignments":[]}]}' | Set-Content -Path $platform

        { Set-PlatformSecurityGroup -GlobalConfigPath $global -ResourceGroupsConfigPath $platform -SecurityGroupsConfigPath $platform } | Should -Throw '*must have a non-empty "roleAssignments" array*'
    }

    It 'throws when a role assignment names no environmentCode' {
        $global = Join-Path $TestDrive 'global.jsonc'
        $platform = Join-Path $TestDrive 'platform-noscope.jsonc'
        $script:ValidGlobalConfig | Set-Content -Path $global
        '{"templateVersion":"1.0.0","resourceGroups":[],"securityGroups":[{"displayName":"Devs","mailNickname":"sg-devs","roleAssignments":[{"role":"Contributor"}]}]}' | Set-Content -Path $platform

        { Set-PlatformSecurityGroup -GlobalConfigPath $global -ResourceGroupsConfigPath $platform -SecurityGroupsConfigPath $platform } | Should -Throw '*role assignment without an "environmentCode"*'
    }

    It 'throws when a role assignment names an environment without a resource group' {
        $global = Join-Path $TestDrive 'global.jsonc'
        $platform = Join-Path $TestDrive 'platform-unknownenv.jsonc'
        $script:ValidGlobalConfig | Set-Content -Path $global
        '{"templateVersion":"5.0.0","resourceGroups":[{"environmentCode":"dev","name":"rg-dev","location":"westeurope","subscriptionId":"22222222-2222-2222-2222-222222222222"}],"securityGroups":[{"displayName":"Devs","mailNickname":"sg-devs","roleAssignments":[{"role":"Contributor","environmentCode":"prd"}]}]}' | Set-Content -Path $platform

        { Set-PlatformSecurityGroup -GlobalConfigPath $global -ResourceGroupsConfigPath $platform -SecurityGroupsConfigPath $platform } | Should -Throw "*role assignment for environment 'prd', which has no resource group*"
    }

    It 'throws when a subscription scope role assignment names no environmentCode' {
        $global = Join-Path $TestDrive 'global.jsonc'
        $platform = Join-Path $TestDrive 'platform-bothscope.jsonc'
        $script:ValidGlobalConfig | Set-Content -Path $global
        '{"templateVersion":"1.0.0","resourceGroups":[],"securityGroups":[{"displayName":"Devs","mailNickname":"sg-devs","roleAssignments":[{"role":"Contributor","scope":"subscription"}]}]}' | Set-Content -Path $platform

        { Set-PlatformSecurityGroup -GlobalConfigPath $global -ResourceGroupsConfigPath $platform -SecurityGroupsConfigPath $platform } | Should -Throw '*role assignment without an "environmentCode"*'
    }

    It 'throws when a role assignment scope is not ''subscription''' {
        $global = Join-Path $TestDrive 'global.jsonc'
        $platform = Join-Path $TestDrive 'platform-badscope.jsonc'
        $script:ValidGlobalConfig | Set-Content -Path $global
        '{"templateVersion":"1.0.0","resourceGroups":[],"securityGroups":[{"displayName":"Devs","mailNickname":"sg-devs","roleAssignments":[{"role":"Contributor","environmentCode":"dev","scope":"managementGroup"}]}]}' | Set-Content -Path $platform

        { Set-PlatformSecurityGroup -GlobalConfigPath $global -ResourceGroupsConfigPath $platform -SecurityGroupsConfigPath $platform } | Should -Throw '*unsupported "scope" value*'
    }

    It 'does not require the referenced resource group to exist when scope is ''subscription''' -Skip {
        $global = Join-Path $TestDrive 'global.jsonc'
        $platform = Join-Path $TestDrive 'platform-subscriptionscope.jsonc'
        $script:ValidGlobalConfig | Set-Content -Path $global
        '{"templateVersion":"1.0.0","resourceGroups":[],"securityGroups":[{"displayName":"SG Platform","mailNickname":"sg-msckite-tests-platform","roleAssignments":[{"role":"Contributor","scope":"subscription"}]}]}' | Set-Content -Path $platform

        { Set-PlatformSecurityGroup -GlobalConfigPath $global -ResourceGroupsConfigPath $platform -SecurityGroupsConfigPath $platform -WhatIf } | Should -Not -Throw
    }

    It 'reports an unresolved placeholder in a security group displayName' {
        $global = Join-Path $TestDrive 'global.jsonc'
        $platform = Join-Path $TestDrive 'platform-badplaceholder.jsonc'
        $script:ValidGlobalConfig | Set-Content -Path $global
        '{"templateVersion":"1.0.0","resourceGroups":[{"environmentCode":"dev","name":"rg-dev","location":"westeurope","subscriptionId":"22222222-2222-2222-2222-222222222222"}],"securityGroups":[{"displayName":"SG ${bogus}","mailNickname":"sg-devs","roleAssignments":[{"role":"Contributor","environmentCode":"dev"}]}]}' | Set-Content -Path $platform

        # The resource group does not exist in the test, so the run reports both problems; the placeholder is one of them
        Set-PlatformSecurityGroup -GlobalConfigPath $global -ResourceGroupsConfigPath $platform -SecurityGroupsConfigPath $platform -ErrorAction SilentlyContinue -ErrorVariable problems
        ($problems.Exception.Message -join "`n") | Should -BeLike '*Unresolved placeholder*bogus*'
    }

    It 'reports a role assignment referencing a resource group that does not exist' {
        $global = Join-Path $TestDrive 'global.jsonc'
        $platform = Join-Path $TestDrive 'platform-missing-rg.jsonc'
        $script:ValidGlobalConfig | Set-Content -Path $global
        @'
{
  "templateVersion": "1.0.0",
  "resourceGroups": [
    { "environmentCode": "dev", "name": "rg-does-not-exist-msckite-tests-zzz", "location": "westeurope", "subscriptionId": "22222222-2222-2222-2222-222222222222" }
  ],
  "securityGroups": [
    { "displayName": "SG Devs", "mailNickname": "sg-msckite-tests-devs", "roleAssignments": [ { "role": "Contributor", "environmentCode": "dev" } ] }
  ]
}
'@ | Set-Content -Path $platform

        { Set-PlatformSecurityGroup -GlobalConfigPath $global -ResourceGroupsConfigPath $platform -SecurityGroupsConfigPath $platform -ErrorAction Stop } | Should -Throw '*does not exist. Run Set-PlatformResourceGroup first*'
    }

    It 'throws when the active Azure tenant differs from global config' {
        $global = Join-Path $TestDrive 'global-tenant-mismatch.jsonc'
        $platform = Join-Path $TestDrive 'platform.jsonc'
        ($script:ValidGlobalConfig -replace '"tenantId": "[^"]+"', '"tenantId": "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"') | Set-Content -Path $global
        '{"templateVersion":"1.0.0","resourceGroups":[],"securityGroups":[]}' | Set-Content -Path $platform

        { Set-PlatformSecurityGroup -GlobalConfigPath $global -ResourceGroupsConfigPath $platform -SecurityGroupsConfigPath $platform } | Should -Throw '*active Azure tenant*does not match*'
    }

}
