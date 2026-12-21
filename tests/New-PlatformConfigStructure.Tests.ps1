$ErrorActionPreference = 'Stop'

Describe 'New-PlatformConfigStructure' {
    BeforeAll {
        $modulePath = if ($env:MODULE_UNDER_TEST) {
            Convert-Path $env:MODULE_UNDER_TEST
        } else {
            Convert-Path (Join-Path (Get-Location) 'src\bin\Debug\netstandard2.0\MSCKite.Azure.Platform.dll')
        }

        Import-Module $modulePath -Force

        # CI imports the stamped manifest (a real version), a local run may import the bare DLL (no version to pin)
        $module = Get-Module -Name 'MSCKite.Azure.Platform'
        $script:ExpectedKiteVersion = if ($module.PrivateData -is [hashtable] -and $module.Version.Major + $module.Version.Minor + [Math]::Max($module.Version.Build, 0) -gt 0) {
            $version = '{0}.{1}.{2}' -f $module.Version.Major, $module.Version.Minor, [Math]::Max($module.Version.Build, 0)
            if ($module.PrivateData.PSData.Prerelease) { "$version-$($module.PrivateData.PSData.Prerelease)" } else { $version }
        } else {
            ''
        }

        function Get-KiteVersion([string] $Path) {
            (Get-Content -Path $Path -Raw | ConvertFrom-Json).kiteVersion
        }
    }

    AfterAll {
        Remove-Module MSCKite.Azure.Platform -ErrorAction SilentlyContinue
    }

    It 'pins kiteVersion to the loaded module version in the built-in template' {
        $output = Join-Path $TestDrive 'config-builtin'

        New-PlatformConfigStructure -OutputFolder $output | Out-Null

        Get-KiteVersion (Join-Path $output 'global-config.jsonc') | Should -BeExactly $script:ExpectedKiteVersion
    }

    It 'pins an empty kiteVersion in a downloaded template' {
        $templates = Join-Path $TestDrive 'templates-empty'
        $output = Join-Path $TestDrive 'config-empty'
        New-Item -Path $templates -ItemType Directory | Out-Null
        "{`n  `"templateVersion`": `"1.1.0`",`n  `"kiteVersion`": `"`", // comment`n  `"tenantId`": `"`"`n}" | Set-Content -Path (Join-Path $templates 'global-config.jsonc')

        New-PlatformConfigStructure -InputFolder $templates -OutputFolder $output | Out-Null

        Get-KiteVersion (Join-Path $output 'global-config.jsonc') | Should -BeExactly $script:ExpectedKiteVersion
    }

    It 'points $schema at the release tag of the loaded module, or keeps main without a release version' {
        $output = Join-Path $TestDrive 'config-schema'

        New-PlatformConfigStructure -OutputFolder $output | Out-Null

        $expectedRef = if ($script:ExpectedKiteVersion) { "refs/tags/v$($script:ExpectedKiteVersion)" } else { 'refs/heads/main' }
        (Get-Content -Path (Join-Path $output 'global-config.jsonc') -Raw | ConvertFrom-Json).'$schema' |
            Should -BeExactly "https://raw.githubusercontent.com/msckite/az-platform-kite/$expectedRef/schemas/global-config.schema.json"
    }

    It 'keeps a kiteVersion the template already sets' {
        $templates = Join-Path $TestDrive 'templates-pinned'
        $output = Join-Path $TestDrive 'config-pinned'
        New-Item -Path $templates -ItemType Directory | Out-Null
        '{ "templateVersion": "1.1.0", "kiteVersion": "9.9.9" }' | Set-Content -Path (Join-Path $templates 'global-config.jsonc')

        New-PlatformConfigStructure -InputFolder $templates -OutputFolder $output | Out-Null

        Get-KiteVersion (Join-Path $output 'global-config.jsonc') | Should -BeExactly '9.9.9'
    }
    Context 'platform files' {
        BeforeAll {
            $script:RepositoryRoot = Split-Path $PSScriptRoot -Parent

            function New-ScaffoldedConfig {
                [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test helper that only writes fixture files to the Pester TestDrive.')]
                param([string] $Name, [hashtable] $Parameters = @{})

                $output = Join-Path $TestDrive $Name
                $templates = Join-Path $script:RepositoryRoot 'templates/config'
                New-PlatformConfigStructure -InputFolder $templates -OutputFolder $output @Parameters | Out-Null
                $output
            }

            function Get-PlatformConfig([string] $Output, [string] $Name) {
                (Get-Content -Path (Join-Path $Output "platform/$Name.jsonc") -Raw) -replace '(?m)^\s*//.*$', '' | ConvertFrom-Json
            }
        }

        It 'leaves out stg and the platform entries for GitHub Flow by default' {
            $output = New-ScaffoldedConfig 'platform-github'

            (Get-PlatformConfig $output 'resource-groups').resourceGroups.environmentCode | Should -Be @('dev', 'prd')
            $environments = (Get-PlatformConfig $output 'environments').environments
            $environments.environmentCode | Should -Be @('dev', 'prd')
            $environments.displayName | Should -Not -Contain 'Platform'
            foreach ($group in (Get-PlatformConfig $output 'security-groups').securityGroups) {
                $group.roleAssignments.environmentCode | Should -Not -Contain 'stg'
                $group.roleAssignments.Count | Should -BeGreaterThan 0
            }
        }

        It 'keeps stg for Release Flow and sets the branch strategy' {
            $output = New-ScaffoldedConfig 'platform-release' @{ BranchStrategy = 'release' }

            (Get-PlatformConfig $output 'resource-groups').resourceGroups.environmentCode | Should -Be @('dev', 'stg', 'prd')
            (Get-PlatformConfig $output 'environments').environments.environmentCode | Should -Be @('dev', 'stg', 'prd')
            (Get-Content -Path (Join-Path $output 'global-config.jsonc') -Raw | ConvertFrom-Json).sourceControl.branchStrategy | Should -BeExactly 'release'
        }

        It 'keeps the platform entries with -PlatformWorkflow' {
            $output = New-ScaffoldedConfig 'platform-workflow' @{ PlatformWorkflow = $true }

            (Get-PlatformConfig $output 'resource-groups').resourceGroups.environmentCode | Should -Be @('platform', 'dev', 'prd')
            (Get-PlatformConfig $output 'environments').environments.displayName | Should -Be @('Platform', 'Platform (plan)', 'Development', 'Production')
        }

        It 'copies the templates unchanged when every entry is used' {
            $output = New-ScaffoldedConfig 'platform-all' @{ BranchStrategy = 'release'; PlatformWorkflow = $true }

            foreach ($name in 'resource-groups', 'security-groups', 'environments') {
                $copy = Get-Content -Path (Join-Path $output "platform/$name.jsonc") -Raw
                $template = Get-Content -Path (Join-Path $script:RepositoryRoot "templates/config/platform/$name.jsonc") -Raw
                $copy | Should -BeExactly $template
            }
        }

        It 'keeps the comments of the entries it keeps' {
            $output = New-ScaffoldedConfig 'platform-comments'

            Get-Content -Path (Join-Path $output 'platform/environments.jsonc') -Raw | Should -Match 'Broad rights, including deployment stacks'
            Get-Content -Path (Join-Path $output 'platform/environments.jsonc') -Raw | Should -Not -Match 'Read-only twin'
        }

        It 'copies no platform files when the input folder has none' {
            $templates = Join-Path $TestDrive 'templates-no-platform'
            $output = Join-Path $TestDrive 'config-no-platform'
            New-Item -Path $templates -ItemType Directory | Out-Null
            '{ "templateVersion": "1.1.0" }' | Set-Content -Path (Join-Path $templates 'global-config.jsonc')

            New-PlatformConfigStructure -InputFolder $templates -OutputFolder $output | Out-Null

            Test-Path (Join-Path $output 'platform') | Should -BeFalse
        }
    }
}
