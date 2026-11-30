$ErrorActionPreference = 'Stop'

# The sample's resource names must follow the repository that copies it. These tests read the file instead of
# building it, so they don't need the Bicep CLI.
Describe 'Sample Bicep parameters' {
    It 'takes the shared values from config/global-config.jsonc' {
        $path = Join-Path (Split-Path $PSScriptRoot -Parent) 'templates/iac/res/sample/params/base.bicepparam'
        $content = Get-Content -Path $path -Raw

        $content | Should -Match "var globalConfig = loadJsonContent\('\.\./\.\./\.\./\.\./config/global-config\.jsonc'\)"

        foreach ($name in 'uniqueId', 'serviceShort') {
            $content | Should -Match "(?m)^param $name = string\(globalConfig\.$name\)\r?$"
        }
        $content | Should -Match '(?m)^param location = globalConfig\.location\r?$'
    }
}
