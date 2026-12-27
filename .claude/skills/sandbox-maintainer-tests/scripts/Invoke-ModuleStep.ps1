#Requires -Version 7.0
<#
.SYNOPSIS
    Runs one step of part 'setup' with a locally built module and writes its result to a JSON file.

.DESCRIPTION
    Test-Setup.ps1 starts this in a process of its own, so the test run never holds the module DLL. The cmdlets run
    with the default error preference, as they do for a user.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateSet('Initialize', 'Platform', 'Workflow', 'Labels')]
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

    # The repository to label, as 'owner/name'
    [string]$Repository,

    # The branch strategy of the sandbox
    [ValidateSet('github', 'release')]
    [string]$BranchStrategy = 'github',

    # Runs Set-PlatformProject with -WhatIf
    [switch]$Preview
)

Import-Module -Name $ModulePath -ErrorAction Stop
Set-Location -Path $WorkFolder -ErrorAction Stop

$stepErrors = @()
$stepWarnings = @()
$result = switch ($Step) {
    'Initialize' {
        $configTemplates = Join-Path $TemplateFolder 'config'
        # The sandbox uses GitHub Flow, so it has no stg entries, and it has the platform environments but no platform workflows
        $config = New-PlatformConfigStructure -InputFolder $configTemplates -OutputFolder ./config -BranchStrategy $BranchStrategy -PlatformWorkflow -ErrorAction Stop
        @{ UniqueId = New-RandomUniqueId; Config = $config }
    }
    'Platform' {
        Set-PlatformProject -WhatIf:$Preview -ErrorVariable stepErrors -WarningVariable stepWarnings
    }
    'Workflow' {
        $output = Join-Path $WorkFolder 'pipelines'
        New-PlatformWorkflow -InputFolder $TemplateFolder -OutputFolder $output -BranchStrategy $BranchStrategy -WorkflowType both `
            -ErrorVariable stepErrors -WarningVariable stepWarnings
    }
    'Labels' {
        $owner, $name = $Repository -split '/'
        $labels = Join-Path $TemplateFolder 'skills/github-issue-status-labels/assets/github-labels.jsonc'
        Set-GitHubLabels -LabelFilePath $labels -Owner $owner -Repository $name -KeepExistingLabels `
            -ErrorVariable stepErrors -WarningVariable stepWarnings
    }
}

@{
    Result   = $result
    Errors   = @($stepErrors | ForEach-Object { "$_" })
    Warnings = @($stepWarnings | ForEach-Object { "$_" })
} | ConvertTo-Json -Depth 8 | Set-Content -Path $ResultPath -Encoding utf8NoBOM
