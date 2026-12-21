#Requires -Version 5.1
<#
.SYNOPSIS
    Optional, experimental collector: sensitivity label applied, changed, and removed events
    for the last 30 days, from activity explorer.

.DESCRIPTION
    Read-only. Runs only with -IncludeActivityExplorer (or -Section ActivityExplorer). Uses
    one Security and Compliance (IPPS) session and Get-Label and Export-ActivityExplorerData
    only.

    Pages through Export-ActivityExplorerData -OutputFormat Json with the page watermark
    until the last page, and stops early (section Partial) when:
      - MaxRecords records have been read (the export would be incomplete), or
      - the service returns the same watermark twice (paging would never end).

    Writes, under <OutputPath>\raw\ActivityExplorer\:
      LabelActivity_Full.json     every record as returned
      LabelActivity.csv           Timestamp, Activity, User, Workload, Label, LabelGuid,
                                  OldLabel, OldLabelGuid, IsExternalLabel, IsDirectEncryption
      LabelActivity_Summary.csv   counts by label, activity, and workload
      Labels_Full.json            Get-Label output used to resolve label paths

    The tenant ID comes from raw\Licensing\TenantInfo.csv. Without it, an unresolved label
    GUID cannot be told apart from direct encryption, and both flags are left empty.

    Writes <OutputPath>\status\ActivityExplorer.json and appends to
    <OutputPath>\logs\ActivityExplorer.transcript.txt.

.PARAMETER OutputPath
    Run folder.
.PARAMETER TenantName
    Tenant prefix before .onmicrosoft.com.
.PARAMETER AdminUpn
    UPN of the signing-in admin.
.PARAMETER BrowserAuth
    Adds -DisableWAM to the IPPS connect, when the installed module has it.
.PARAMETER Days
    Days of activity to export, ending now. Default 30, the activity explorer retention.
.PARAMETER MaxRecords
    Stop after this many records. Default 200000.
.EXAMPLE
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\collectors\ActivityExplorer.ps1 -OutputPath C:\Runs\contoso_20260101-0900 -TenantName contoso -AdminUpn admin@contoso.com
#>
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Parameters are read inside data point script blocks, which the analyzer does not follow.')]
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$OutputPath,
    [Parameter(Mandatory = $true)][string]$TenantName,
    [Parameter(Mandatory = $true)][string]$AdminUpn,
    [switch]$BrowserAuth,
    [ValidateRange(1, 30)][int]$Days = 30,
    [ValidateRange(1, 10000000)][int]$MaxRecords = 200000
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

$sectionName = 'ActivityExplorer'
$repoRoot = Split-Path -Path $PSScriptRoot -Parent
Import-Module -Name (Join-Path -Path $repoRoot -ChildPath 'lib/Common.psm1') -Force
Import-Module -Name (Join-Path -Path $repoRoot -ChildPath 'lib/Purview.psm1') -Force
Import-Module -Name (Join-Path -Path $repoRoot -ChildPath 'lib/Explorer.psm1') -Force

$OutputPath = Get-FullPath -Path $OutputPath
$rawFolder = Join-Path -Path (Join-Path -Path $OutputPath -ChildPath 'raw') -ChildPath $sectionName
if (-not (Test-Path -LiteralPath $rawFolder)) { New-Item -Path $rawFolder -ItemType Directory -Force | Out-Null }
$logFolder = Join-Path -Path $OutputPath -ChildPath 'logs'
if (-not (Test-Path -LiteralPath $logFolder)) { New-Item -Path $logFolder -ItemType Directory -Force | Out-Null }
$transcript = Join-Path -Path $logFolder -ChildPath ($sectionName + '.transcript.txt')
Start-Transcript -Path $transcript -Append | Out-Null

Write-Section -Title 'Activity explorer label activity (optional, experimental)'
$status = New-SectionStatus -Section $sectionName -OutputPath $OutputPath
$forcedResult = $null
$ippsConnected = $false
$ippsPoints = @('Labels (raw)', 'Label activity (raw)', 'Label activity paging', 'Label activity', 'Label activity summary')

function Test-DataPointSucceeded {
    <#
    .SYNOPSIS
        True when the named data point in the section status succeeded.
    .PARAMETER Name
        Data point name.
    .EXAMPLE
        Test-DataPointSucceeded -Name 'Labels (raw)'
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)][string]$Name
    )
    $entry = @($status.DataPoints | Where-Object { $_.Name -eq $Name }) | Select-Object -Last 1
    return (($null -ne $entry) -and ($entry.Result -eq 'Success'))
}

function Test-CommandParameter {
    <#
    .SYNOPSIS
        True when a command has the named parameter in the installed module version.
    .PARAMETER Command
        Command name.
    .PARAMETER Parameter
        Parameter name.
    .EXAMPLE
        Test-CommandParameter -Command 'Connect-IPPSSession' -Parameter 'DisableWAM'
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)][string]$Command,
        [Parameter(Mandatory = $true)][string]$Parameter
    )
    $info = Get-Command -Name $Command -ErrorAction SilentlyContinue
    return (($null -ne $info) -and $info.Parameters.ContainsKey($Parameter))
}

function Get-RawPath {
    <#
    .SYNOPSIS
        Returns the path of a file in the ActivityExplorer raw folder.
    .PARAMETER File
        File name.
    .EXAMPLE
        Get-RawPath -File 'LabelActivity.csv'
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][string]$File
    )
    Join-Path -Path $rawFolder -ChildPath $File
}

try {
    Import-Module -Name 'ExchangeOnlineManagement' -MinimumVersion '3.0.0' -MaximumVersion '3.999.999'

    $ippsNoWam = $false
    if ($BrowserAuth) {
        # VERIFY: -DisableWAM on Connect-IPPSSession (ExchangeOnlineManagement 3.7 and later).
        $ippsNoWam = Test-CommandParameter -Command 'Connect-IPPSSession' -Parameter 'DisableWAM'
        if (-not $ippsNoWam) {
            Write-Warn -Message 'BrowserAuth was set, but this ExchangeOnlineManagement version has no -DisableWAM on Connect-IPPSSession. Update the module (3.7 or later) if WAM sign-in keeps failing.'
        }
    }

    $tenantId = Get-TenantIdFromRun -RunFolder $OutputPath
    if (-not $tenantId) {
        Write-Warn -Message 'raw\Licensing\TenantInfo.csv has no tenant ID, so unresolved label GUIDs cannot be told apart from direct encryption. Run the Licensing section into this folder first.'
    }

    # Connect-IPPSSession has no -Device parameter.
    try {
        Write-Step -Message ('Signing in to Security and Compliance (IPPS) as {0}' -f $AdminUpn)
        if ($ippsNoWam) {
            Connect-IPPSSession -UserPrincipalName $AdminUpn -ShowBanner:$false -DisableWAM
        }
        else {
            Connect-IPPSSession -UserPrincipalName $AdminUpn -ShowBanner:$false
        }
        $ippsConnected = $true
        Write-DataPointResult -Status $status -Name 'IPPS sign-in' -Result Success
        Write-Step -Message 'Signed in to Security and Compliance.' -Level Ok
    }
    catch {
        Write-DataPointResult -Status $status -Name 'IPPS sign-in' -Result Failed -Cmdlet 'Connect-IPPSSession' -ErrorMessage $_.Exception.Message
        Write-Warn -Message ('IPPS sign-in failed: {0}' -f $_.Exception.Message)
        Write-RerunHint -Section $sectionName -RunFolder $OutputPath -Reason ('IPPS sign-in failed: {0}' -f $_.Exception.Message) -TenantName $TenantName -AdminUpn $AdminUpn
    }

    if ($ippsConnected) {
        $labels = Invoke-DataPoint -Name 'Labels (raw)' -OutFile (Get-RawPath -File 'Labels_Full.json') -Status $status -PassThru -ScriptBlock {
            Get-Label
        }
        $labelsOk = Test-DataPointSucceeded -Name 'Labels (raw)'
        $lookup = Get-LabelLookup -Labels @()
        if ($labelsOk) { $lookup = Get-LabelLookup -Labels @($labels) }
        else { Write-Warn -Message 'Get-Label failed, so label GUIDs in the activity are not resolved to paths.' }

        $endUtc = [DateTime]::UtcNow
        $startUtc = $endUtc.AddDays(-1 * $Days)
        # The data point script block runs in a child scope, so paging state lives in a
        # hashtable it can change.
        $paging = @{ StopReason = $null; Pages = 0 }

        $records = Invoke-DataPoint -Name 'Label activity (raw)' -OutFile (Get-RawPath -File 'LabelActivity_Full.json') -Status $status -PassThru -ScriptBlock {
            Write-Step -Message ('Exporting label activity from {0} to {1} (UTC)' -f $startUtc.ToString('yyyy-MM-dd HH:mm'), $endUtc.ToString('yyyy-MM-dd HH:mm'))
            # VERIFY: -StartTime and -EndTime are read as UTC when given UTC DateTime values.
            # VERIFY: 5000 is the largest -PageSize the cmdlet allows.
            $request = @{
                StartTime    = $startUtc
                EndTime      = $endUtc
                OutputFormat = 'Json'
                PageSize     = 5000
                Filter1      = (Get-ActivityExplorerFilter)
            }
            $all = New-Object System.Collections.Generic.List[object]
            $seen = @{}
            while ($true) {
                $page = ConvertFrom-ActivityExplorerPage -Page (Export-ActivityExplorerData @request)
                $paging.Pages++
                foreach ($record in $page.Records) {
                    if ($all.Count -ge $MaxRecords) { break }
                    $all.Add($record)
                }
                Write-Step -Message ('Page {0}: {1} record(s), {2} in total' -f $paging.Pages, $page.Records.Count, $all.Count) -Level Detail
                if ($page.LastPage) { break }
                if ($all.Count -ge $MaxRecords) {
                    $paging.StopReason = 'Stopped after {0} records (-MaxRecords). The export is incomplete; use the activity explorer portal, or a shorter -Days window, for the rest.' -f $MaxRecords
                    break
                }
                if ($seen.ContainsKey($page.WaterMark)) {
                    $paging.StopReason = 'The service returned the same page watermark twice after {0} page(s), so paging stopped. The export may be incomplete.' -f $paging.Pages
                    break
                }
                $seen[$page.WaterMark] = $true
                $request['PageCookie'] = $page.WaterMark
            }
            $all.ToArray()
        }
        $recordsOk = Test-DataPointSucceeded -Name 'Label activity (raw)'

        if (-not $recordsOk) {
            Write-DataPointResult -Status $status -Name 'Label activity paging' -Result Failed -ErrorMessage 'Skipped: the export did not run.'
        }
        elseif ($paging.StopReason) {
            Write-DataPointResult -Status $status -Name 'Label activity paging' -Result Failed -Cmdlet 'Export-ActivityExplorerData' -ErrorMessage $paging.StopReason
            Write-Warn -Message $paging.StopReason
        }
        else {
            Write-DataPointResult -Status $status -Name 'Label activity paging' -Result Success
        }

        $rows = Invoke-DataPoint -Name 'Label activity' -OutFile (Get-RawPath -File 'LabelActivity.csv') -Status $status -PassThru -Columns (Get-ExplorerColumn -File 'LabelActivity.csv') -ScriptBlock {
            if (-not $recordsOk) { throw 'Export-ActivityExplorerData failed, so this file cannot be built.' }
            ConvertTo-LabelActivityRow -Records @($records) -Lookup $lookup -TenantId $tenantId -LabelsUnknown:(-not $labelsOk)
        }
        $rowsOk = Test-DataPointSucceeded -Name 'Label activity'

        Invoke-DataPoint -Name 'Label activity summary' -OutFile (Get-RawPath -File 'LabelActivity_Summary.csv') -Status $status -Columns (Get-ExplorerColumn -File 'LabelActivity_Summary.csv') -ScriptBlock {
            if (-not $rowsOk) { throw 'LabelActivity.csv was not built, so this file cannot be built.' }
            ConvertTo-LabelActivitySummaryRow -Rows @($rows)
        }
    }
    else {
        foreach ($name in $ippsPoints) {
            Write-DataPointResult -Status $status -Name $name -Result Failed -ErrorMessage 'Skipped: IPPS sign-in failed.'
        }
    }
}
catch {
    $forcedResult = 'Failed'
    $status.Error = $_.Exception.Message
    Write-Warn -Message ('ActivityExplorer collector stopped: {0}' -f $_.Exception.Message)
    Write-RerunHint -Section $sectionName -RunFolder $OutputPath -Reason $_.Exception.Message -TenantName $TenantName -AdminUpn $AdminUpn
}
finally {
    if ($ippsConnected) {
        try {
            Disconnect-ExchangeOnline -Confirm:$false | Out-Null
            Write-Step -Message 'Disconnected from Security and Compliance.' -Level Detail
        }
        catch {
            Write-Warn -Message ('Disconnect-ExchangeOnline: {0}' -f $_.Exception.Message)
        }
    }
    if ($forcedResult) {
        Write-SectionStatus -Status $status -Final -Result $forcedResult
    }
    else {
        Write-SectionStatus -Status $status -Final
    }
    Stop-Transcript | Out-Null
}
