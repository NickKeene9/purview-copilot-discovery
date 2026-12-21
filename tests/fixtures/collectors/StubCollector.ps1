#Requires -Version 5.1
<#
.SYNOPSIS
    Test stub that follows the collector contract. It never connects to anything.

.DESCRIPTION
    tests\Orchestrator.Tests.ps1 copies this file as <Section>.ps1 into a temporary
    collector folder and runs the orchestrator with -CollectorRoot pointing there. The
    section name comes from the file name.

    It shows the pattern every real collector follows: import lib\Common.psm1, start the
    transcript, create the section status, collect each data point with Invoke-DataPoint,
    and in finally write the final status and stop the transcript.

    Environment variables set by the test:
      PURVIEW_DISCOVERY_STUB_REPO      Repo root, to find lib\Common.psm1.
      PURVIEW_DISCOVERY_STUB_BEHAVIOR  Per-section behavior, for example 'Purview=Hang;SharePoint=Partial'.
                                       Values: Success (default), Partial, ConnectFail, Hang, Crash, NoStatus.

.PARAMETER OutputPath
    Run folder.
.PARAMETER TenantName
    Tenant name.
.PARAMETER AdminUpn
    Admin UPN.
.PARAMETER BrowserAuth
    Recorded only.
.PARAMETER IncludeOneDrive
    Recorded only.
#>
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Read inside the data point script block, which the analyzer does not follow.')]
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$OutputPath,
    [Parameter(Mandatory = $true)][string]$TenantName,
    [Parameter(Mandatory = $true)][string]$AdminUpn,
    [switch]$BrowserAuth,
    [switch]$IncludeOneDrive
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

$sectionName = [System.IO.Path]::GetFileNameWithoutExtension($PSCommandPath)
Import-Module -Name (Join-Path -Path $env:PURVIEW_DISCOVERY_STUB_REPO -ChildPath 'lib/Common.psm1') -Force

$behavior = 'Success'
foreach ($pair in ([string]$env:PURVIEW_DISCOVERY_STUB_BEHAVIOR -split ';')) {
    $parts = $pair -split '=', 2
    if (($parts.Count -eq 2) -and ($parts[0].Trim() -eq $sectionName)) { $behavior = $parts[1].Trim() }
}

if ($behavior -eq 'NoStatus') {
    [Environment]::Exit(0)
}

$rawFolder = Join-Path -Path (Join-Path -Path $OutputPath -ChildPath 'raw') -ChildPath $sectionName
$transcript = Join-Path -Path (Join-Path -Path $OutputPath -ChildPath 'logs') -ChildPath ($sectionName + '.transcript.txt')
Start-Transcript -Path $transcript -Append | Out-Null

Write-Section -Title ('Stub collector: {0} ({1})' -f $sectionName, $behavior)
$status = New-SectionStatus -Section $sectionName -OutputPath $OutputPath
$forcedResult = $null
try {
    if ($behavior -eq 'ConnectFail') { throw 'Simulated sign-in failure.' }

    Invoke-DataPoint -Name 'Arguments' -OutFile (Join-Path -Path $rawFolder -ChildPath 'StubArguments.csv') -Status $status -ScriptBlock {
        [pscustomobject]@{
            Section         = $sectionName
            TenantName      = $TenantName
            AdminUpn        = $AdminUpn
            BrowserAuth     = [bool]$BrowserAuth
            IncludeOneDrive = [bool]$IncludeOneDrive
            OutputPath      = $OutputPath
        }
    }

    if ($behavior -eq 'Hang') { Start-Sleep -Seconds 600 }
    if ($behavior -eq 'Crash') { [Environment]::Exit(3) }
    if ($behavior -eq 'Partial') {
        Invoke-DataPoint -Name 'Failing read' -OutFile (Join-Path -Path $rawFolder -ChildPath 'Failing.csv') -Status $status -ScriptBlock {
            throw 'Simulated read failure.'
        }
    }
}
catch {
    $forcedResult = 'Failed'
    $status.Error = $_.Exception.Message
    Write-RerunHint -Section $sectionName -RunFolder $OutputPath -Reason $_.Exception.Message -TenantName $TenantName -AdminUpn $AdminUpn
}
finally {
    if ($forcedResult) {
        Write-SectionStatus -Status $status -Final -Result $forcedResult
    }
    else {
        Write-SectionStatus -Status $status -Final
    }
    Stop-Transcript | Out-Null
}
