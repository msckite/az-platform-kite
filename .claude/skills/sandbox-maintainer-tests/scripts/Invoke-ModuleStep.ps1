#Requires -Version 7.0
<#
.SYNOPSIS
    Runs one step of part 'clean-setup' with a locally built module and writes its result to a JSON file.

.DESCRIPTION
    Test-CleanSetup.ps1 starts this in a process of its own, so the test run never holds the module DLL. The cmdlets
    run with the default error preference, as they do for a user.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateSet('Initialize', 'Platform', 'Workflow')]
    [string]$Step,

    [Parameter(Mandatory)]
    [string]$ModulePath,

    [Parameter(Mandatory)]
    [string]$TemplateFolder,

    # Holds the config set of this run; the cmdlets use it as their location
    [Parameter(Mandatory)]
    [string]$WorkFolder,

    [Parameter(Mandatory)]
    [string]$ResultPath,

    [string]$BranchStrategy,

    # Runs Set-Platform with -WhatIf
    [switch]$Preview
)

Import-Module -Name $ModulePath -ErrorAction Stop
Set-Location -Path $WorkFolder -ErrorAction Stop

$stepErrors = @()
$stepWarnings = @()
$result = switch ($Step) {
    'Initialize' {
        $config = New-PlatformConfigStructure -InputFolder $TemplateFolder -OutputFolder ./config -ErrorAction Stop
        Copy-Item -Path (Join-Path $TemplateFolder 'platform') -Destination ./config -Recurse -ErrorAction Stop
        @{ UniqueId = New-RandomUniqueId; Config = $config }
    }
    'Platform' {
        Set-Platform -WhatIf:$Preview -ErrorVariable stepErrors -WarningVariable stepWarnings
    }
    'Workflow' {
        $output = Join-Path $WorkFolder "workflows-$BranchStrategy"
        New-PlatformWorkflow -InputFolder $TemplateFolder -OutputFolder $output -BranchStrategy $BranchStrategy -WorkflowType all `
            -ErrorVariable stepErrors -WarningVariable stepWarnings
    }
}

@{
    Result   = $result
    Errors   = @($stepErrors | ForEach-Object { "$_" })
    Warnings = @($stepWarnings | ForEach-Object { "$_" })
} | ConvertTo-Json -Depth 8 | Set-Content -Path $ResultPath -Encoding utf8NoBOM
