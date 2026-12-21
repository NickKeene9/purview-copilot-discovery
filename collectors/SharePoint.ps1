#Requires -Version 5.1
<#
.SYNOPSIS
    SharePoint collector: tenant sharing settings, every site, and a site summary.

.DESCRIPTION
    Read-only. Connects to the SharePoint Online admin center and uses Get-SPOTenant and
    Get-SPOSite only. The orchestrator runs this script in its own powershell.exe process,
    after the Purview collector, so site labels can be resolved with the run's Labels_Full.json.

    Writes to <OutputPath>\raw\SharePoint\:
      SPOTenant.csv, SPOTenant_Full.json, SPOSites.csv, SPOSites_Full.json, SPOSites_Summary.csv

    Writes <OutputPath>\status\SharePoint.json and appends to
    <OutputPath>\logs\SharePoint.transcript.txt.

.PARAMETER OutputPath
    Run folder.
.PARAMETER TenantName
    Tenant prefix before .onmicrosoft.com. Builds https://<TenantName>-admin.sharepoint.com.
.PARAMETER AdminUpn
    UPN of the signing-in admin. Connect-SPOService has no parameter for it; it is used in messages.
.PARAMETER BrowserAuth
    Adds -UseSystemBrowser $true to Connect-SPOService, when the installed module has it.
.PARAMETER IncludeOneDrive
    Include OneDrive personal sites.
.PARAMETER ReferenceDateUtc
    Tests only. The date staleness is measured from. Default: the time the collector starts.
.EXAMPLE
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\collectors\SharePoint.ps1 -OutputPath C:\Runs\contoso_20260101-0900 -TenantName contoso -AdminUpn admin@contoso.com -IncludeOneDrive
#>
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Parameters are read inside data point script blocks, which the analyzer does not follow.')]
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$OutputPath,
    [Parameter(Mandatory = $true)][string]$TenantName,
    [Parameter(Mandatory = $true)][string]$AdminUpn,
    [switch]$BrowserAuth,
    [switch]$IncludeOneDrive,
    [string]$ReferenceDateUtc
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

$sectionName = 'SharePoint'
$repoRoot = Split-Path -Path $PSScriptRoot -Parent
Import-Module -Name (Join-Path -Path $repoRoot -ChildPath 'lib/Common.psm1') -Force
Import-Module -Name (Join-Path -Path $repoRoot -ChildPath 'lib/Purview.psm1') -Force
Import-Module -Name (Join-Path -Path $repoRoot -ChildPath 'lib/SharePoint.psm1') -Force

$OutputPath = Get-FullPath -Path $OutputPath
$rawFolder = Join-Path -Path (Join-Path -Path $OutputPath -ChildPath 'raw') -ChildPath $sectionName
if (-not (Test-Path -LiteralPath $rawFolder)) { New-Item -Path $rawFolder -ItemType Directory -Force | Out-Null }
$logFolder = Join-Path -Path $OutputPath -ChildPath 'logs'
if (-not (Test-Path -LiteralPath $logFolder)) { New-Item -Path $logFolder -ItemType Directory -Force | Out-Null }
$transcript = Join-Path -Path $logFolder -ChildPath ($sectionName + '.transcript.txt')
Start-Transcript -Path $transcript -Append | Out-Null

$referenceDate = [DateTime]::UtcNow
if ($ReferenceDateUtc) { $referenceDate = ConvertTo-UtcDateTime -Value $ReferenceDateUtc }
$adminUrl = Get-SpoAdminUrl -TenantName $TenantName

Write-Section -Title 'SharePoint Online'
$status = New-SectionStatus -Section $sectionName -OutputPath $OutputPath
$forcedResult = $null
$connected = $false
$sitePoints = @('Tenant settings (raw)', 'Tenant settings', 'Sites (raw)', 'Sites', 'Site summary')

function Test-DataPointSucceeded {
    <#
    .SYNOPSIS
        True when the named data point in the section status succeeded.
    .PARAMETER Name
        Data point name.
    .EXAMPLE
        Test-DataPointSucceeded -Name 'Sites (raw)'
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)][string]$Name
    )
    $entry = @($status.DataPoints | Where-Object { $_.Name -eq $Name }) | Select-Object -Last 1
    return (($null -ne $entry) -and ($entry.Result -eq 'Success'))
}

try {
    # -DisableNameChecking: the module has cmdlet names with unapproved verbs, which only causes a warning.
    Import-Module -Name 'Microsoft.Online.SharePoint.PowerShell' -DisableNameChecking

    $systemBrowser = $false
    if ($BrowserAuth) {
        # VERIFY: -UseSystemBrowser on Connect-SPOService.
        $command = Get-Command -Name 'Connect-SPOService' -ErrorAction SilentlyContinue
        $systemBrowser = ($null -ne $command) -and $command.Parameters.ContainsKey('UseSystemBrowser')
        if (-not $systemBrowser) {
            Write-Warn -Message 'BrowserAuth was set, but this SharePoint Online module has no -UseSystemBrowser. Update the module if sign-in keeps failing.'
        }
    }

    try {
        Write-Step -Message ('Signing in to {0} (sign in as {1})' -f $adminUrl, $AdminUpn)
        if ($systemBrowser) {
            Connect-SPOService -Url $adminUrl -UseSystemBrowser $true
        }
        else {
            Connect-SPOService -Url $adminUrl
        }
        $connected = $true
        Write-DataPointResult -Status $status -Name 'SharePoint admin sign-in' -Result Success
        Write-Step -Message 'Signed in to SharePoint Online.' -Level Ok
    }
    catch {
        Write-DataPointResult -Status $status -Name 'SharePoint admin sign-in' -Result Failed -Cmdlet 'Connect-SPOService' -ErrorMessage $_.Exception.Message
        foreach ($name in $sitePoints) {
            Write-DataPointResult -Status $status -Name $name -Result Failed -ErrorMessage 'Skipped: SharePoint Online sign-in failed.'
        }
        throw ('SharePoint Online sign-in failed: {0}' -f $_.Exception.Message)
    }

    $tenant = Invoke-DataPoint -Name 'Tenant settings (raw)' -OutFile (Join-Path -Path $rawFolder -ChildPath 'SPOTenant_Full.json') -Status $status -PassThru -ScriptBlock {
        Get-SPOTenant
    }
    $tenantOk = Test-DataPointSucceeded -Name 'Tenant settings (raw)'
    Invoke-DataPoint -Name 'Tenant settings' -OutFile (Join-Path -Path $rawFolder -ChildPath 'SPOTenant.csv') -Status $status -Columns (Get-SharePointColumn -File 'SPOTenant.csv') -ScriptBlock {
        if (-not $tenantOk) { throw 'Get-SPOTenant failed, so this file cannot be built.' }
        ConvertTo-SpoTenantRow -Tenant @($tenant)
    }

    if ($IncludeOneDrive) { Write-Step -Message 'Including OneDrive personal sites. This can take a while in a large tenant.' -Level Detail }
    # VERIFY: -Detailed on current module versions (it may be ignored or slow) and the property set it adds.
    $sites = Invoke-DataPoint -Name 'Sites (raw)' -OutFile (Join-Path -Path $rawFolder -ChildPath 'SPOSites_Full.json') -Status $status -PassThru -ScriptBlock {
        if ($IncludeOneDrive) {
            Get-SPOSite -Limit All -Detailed -IncludePersonalSite $true
        }
        else {
            Get-SPOSite -Limit All -Detailed
        }
    }
    $sitesOk = Test-DataPointSucceeded -Name 'Sites (raw)'

    $lookup = Get-RunLabelLookup -OutputPath $OutputPath
    if ($null -eq $lookup) {
        Write-Warn -Message 'raw\Purview\Labels_Full.json was not found in this run folder, so site labels are written as GUIDs without paths. Run the Purview section first to resolve them.'
    }

    $siteRows = Invoke-DataPoint -Name 'Sites' -OutFile (Join-Path -Path $rawFolder -ChildPath 'SPOSites.csv') -Status $status -PassThru -Columns (Get-SharePointColumn -File 'SPOSites.csv') -ScriptBlock {
        if (-not $sitesOk) { throw 'Get-SPOSite failed, so this file cannot be built.' }
        ConvertTo-SpoSiteRow -Sites @($sites) -Lookup $lookup -ReferenceDate $referenceDate
    }
    $siteRowsOk = Test-DataPointSucceeded -Name 'Sites'
    Invoke-DataPoint -Name 'Site summary' -OutFile (Join-Path -Path $rawFolder -ChildPath 'SPOSites_Summary.csv') -Status $status -Columns (Get-SharePointColumn -File 'SPOSites_Summary.csv') -ScriptBlock {
        if (-not $siteRowsOk) { throw 'SPOSites.csv was not built, so the summary cannot be built.' }
        ConvertTo-SpoSiteSummaryRow -SiteRows @($siteRows) -ReferenceDate $referenceDate
    }
}
catch {
    $forcedResult = 'Failed'
    $status.Error = $_.Exception.Message
    Write-Warn -Message ('SharePoint collector stopped: {0}' -f $_.Exception.Message)
    Write-RerunHint -Section $sectionName -RunFolder $OutputPath -Reason $_.Exception.Message -TenantName $TenantName -AdminUpn $AdminUpn
}
finally {
    if ($connected) {
        try {
            Disconnect-SPOService
            Write-Step -Message 'Disconnected from SharePoint Online.' -Level Detail
        }
        catch {
            Write-Warn -Message ('Disconnect-SPOService: {0}' -f $_.Exception.Message)
        }
    }
    # The orchestrator prints the rerun hint for a Partial or Failed result.
    if ($forcedResult) {
        Write-SectionStatus -Status $status -Final -Result $forcedResult
    }
    else {
        Write-SectionStatus -Status $status -Final
    }
    Stop-Transcript | Out-Null
}
