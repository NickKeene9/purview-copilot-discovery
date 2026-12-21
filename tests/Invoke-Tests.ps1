#Requires -Version 5.1
<#
.SYNOPSIS
    Runs the repo's Pester tests and PSScriptAnalyzer. No tenant connection is used.

.DESCRIPTION
    1. Runs every *.Tests.ps1 file under tests\ with Pester 5.
    2. Runs PSScriptAnalyzer with its default rules on every .ps1, .psm1, and .psd1 file.
    3. Runs a second analyzer pass with tests\PSScriptAnalyzer.Compat.psd1, which checks
       syntax against PowerShell 5.1 for every file, and commands and types against the
       Windows PowerShell 5.1 profile for files outside tests\ (test files use Pester 5,
       which is not in that profile).

    Exits 0 when everything passes, 1 when a test or analyzer rule fails, and 2 when a
    required module is missing.

.PARAMETER SkipAnalyzer
    Run Pester only.

.EXAMPLE
    .\tests\Invoke-Tests.ps1

.EXAMPLE
    .\tests\Invoke-Tests.ps1 -SkipAnalyzer
#>
[CmdletBinding()]
param(
    [switch]$SkipAnalyzer
)

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Path $PSScriptRoot -Parent

$pester = Get-Module -ListAvailable -Name Pester |
    Where-Object { $_.Version.Major -eq 5 } |
    Sort-Object -Property Version -Descending |
    Select-Object -First 1
if (-not $pester) {
    Write-Warning 'Pester 5 is required. Windows PowerShell 5.1 ships with Pester 3.4, which these tests do not support.'
    Write-Warning 'Install it with: Install-Module -Name Pester -MinimumVersion 5.0 -MaximumVersion 5.99 -Scope CurrentUser -SkipPublisherCheck -Force'
    exit 2
}
Import-Module -Name $pester.Path -Force
Import-Module -Name (Join-Path -Path $PSScriptRoot -ChildPath 'helpers/Guardrails.psm1') -Force

$configuration = New-PesterConfiguration
$configuration.Run.Path = $PSScriptRoot
$configuration.Run.PassThru = $true
$configuration.Output.Verbosity = 'Detailed'
$result = Invoke-Pester -Configuration $configuration

$pesterFailed = ($result.FailedCount -gt 0) -or ($result.FailedBlocksCount -gt 0) -or ($result.FailedContainersCount -gt 0)
$analyzerFailed = $false

if (-not $SkipAnalyzer) {
    if (-not (Get-Module -ListAvailable -Name PSScriptAnalyzer)) {
        Write-Warning 'PSScriptAnalyzer is required. Install it with: Install-Module -Name PSScriptAnalyzer -Scope CurrentUser -Force'
        exit 2
    }
    Import-Module -Name PSScriptAnalyzer

    $files = @(Get-RepoFile -Root $repoRoot -Extension '.ps1', '.psm1', '.psd1')
    $compatSettings = Join-Path -Path $PSScriptRoot -ChildPath 'PSScriptAnalyzer.Compat.psd1'
    # Syntax-only settings for test files: Pester 5 commands are not in the 5.1 command profile.
    $syntaxSettings = @{
        IncludeRules = @('PSUseCompatibleSyntax')
        Rules        = @{ PSUseCompatibleSyntax = @{ Enable = $true; TargetVersions = @('5.1') } }
    }

    $findings = @()
    foreach ($file in $files) {
        $findings += @(Invoke-ScriptAnalyzer -Path $file.FullName)
        if ($file.RelativePath.StartsWith('tests/')) {
            $findings += @(Invoke-ScriptAnalyzer -Path $file.FullName -Settings $syntaxSettings)
        }
        else {
            $findings += @(Invoke-ScriptAnalyzer -Path $file.FullName -Settings $compatSettings)
        }
    }
    $findings = @($findings | Sort-Object -Property ScriptPath, Line, RuleName -Unique)

    Write-Output ''
    Write-Output ('PSScriptAnalyzer: {0} file(s), {1} finding(s)' -f $files.Count, $findings.Count)
    if ($findings.Count -gt 0) {
        $analyzerFailed = $true
        $findings |
            Select-Object -Property Severity, RuleName, @{ Name = 'File'; Expression = { $_.ScriptName } }, Line, Message |
            Out-String -Width 220 |
            Write-Output
    }
}

Write-Output ''
Write-Output ('Pester: {0} passed, {1} failed, {2} skipped' -f $result.PassedCount, $result.FailedCount, $result.SkippedCount)
if ($pesterFailed -or $analyzerFailed) {
    exit 1
}
exit 0
