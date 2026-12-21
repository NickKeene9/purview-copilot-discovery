#Requires -Version 5.1
<#
.SYNOPSIS
    Optional, experimental collector: sensitivity label item counts by workload, from content explorer.

.DESCRIPTION
    Read-only. Runs only with -IncludeContentExplorer (or -Section ContentExplorer). Uses one
    Security and Compliance (IPPS) session and Get-Label and Export-ContentExplorerData only.

    For each label display name, plus the tenant ID (direct encryption), and for each
    workload, it calls Export-ContentExplorerData -TagType Sensitivity with the smallest page
    size and reads the total count from the summary record. Items are never paged through
    and no file names are kept: LabelItemCounts_Full.json holds only the summary records.

    One failed query never stops the others. When any query fails or cannot be parsed, the
    'Label item count queries' data point fails, so the section is Partial and ManualSteps.md
    keeps the portal step.

    Limits:
      - Only this tenant's labels are queried. Labels from other organizations show in the
        content explorer portal, not here.
      - Sub-labels that share a display name are counted together (IsAmbiguousName).
      - The tenant ID comes from raw\Licensing\TenantInfo.csv. Without it, direct encryption
        is not counted.

    Needs the Content Explorer List Viewer role (Global Administrator does not include it).
    # VERIFY: the role needed to run Export-ContentExplorerData, and whether Global Administrator alone is refused.

    Writes to <OutputPath>\raw\ContentExplorer\, <OutputPath>\status\ContentExplorer.json,
    and appends to <OutputPath>\logs\ContentExplorer.transcript.txt.

.PARAMETER OutputPath
    Run folder.
.PARAMETER TenantName
    Tenant prefix before .onmicrosoft.com.
.PARAMETER AdminUpn
    UPN of the signing-in admin.
.PARAMETER BrowserAuth
    Adds -DisableWAM to the IPPS connect, when the installed module has it.
.EXAMPLE
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\collectors\ContentExplorer.ps1 -OutputPath C:\Runs\contoso_20260101-0900 -TenantName contoso -AdminUpn admin@contoso.com
#>
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Parameters are read inside data point script blocks, which the analyzer does not follow.')]
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$OutputPath,
    [Parameter(Mandatory = $true)][string]$TenantName,
    [Parameter(Mandatory = $true)][string]$AdminUpn,
    [switch]$BrowserAuth
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

$sectionName = 'ContentExplorer'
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

Write-Section -Title 'Content explorer label counts (optional, experimental)'
$status = New-SectionStatus -Section $sectionName -OutputPath $OutputPath
$forcedResult = $null
$ippsConnected = $false
$ippsPoints = @('Labels (raw)', 'Label item counts (raw)', 'Label item counts', 'Label item count queries')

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
        Returns the path of a file in the ContentExplorer raw folder.
    .PARAMETER File
        File name.
    .EXAMPLE
        Get-RawPath -File 'LabelItemCounts.csv'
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
    if ($tenantId) {
        Write-Step -Message ('Tenant ID from raw\Licensing\TenantInfo.csv: {0}' -f $tenantId) -Level Detail
    }
    else {
        Write-Warn -Message 'raw\Licensing\TenantInfo.csv has no tenant ID, so items with direct encryption are not counted. Run the Licensing section into this folder first to include them.'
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
        $tags = @()
        if ($labelsOk) { $tags = @(Get-ContentExplorerTag -Lookup (Get-LabelLookup -Labels @($labels)) -TenantId $tenantId) }
        $workloads = @(Get-ContentExplorerWorkload)

        $queries = Invoke-DataPoint -Name 'Label item counts (raw)' -OutFile (Get-RawPath -File 'LabelItemCounts_Full.json') -Status $status -PassThru -ScriptBlock {
            if (-not $labelsOk) { throw 'Get-Label failed, so there are no label names to query.' }
            $total = $tags.Count * $workloads.Count
            $done = 0
            foreach ($tag in $tags) {
                foreach ($workload in $workloads) {
                    $done++
                    Write-Step -Message ('[{0}/{1}] {2} in {3}' -f $done, $total, $tag.TagName, $workload) -Level Detail
                    $summary = $null
                    $errorText = $null
                    try {
                        # VERIFY: -PageSize 1 is accepted (the smallest page size) and TotalCount still
                        # reports every matching item, not only the page.
                        $response = @(Export-ContentExplorerData -TagType Sensitivity -TagName $tag.TagName -Workload $workload -PageSize 1)
                        $summary = Get-ContentExplorerSummaryRecord -Response $response
                    }
                    catch {
                        $errorText = $_.Exception.Message
                        Write-Warn -Message ('Export-ContentExplorerData for {0} in {1}: {2}' -f $tag.TagName, $workload, $errorText)
                    }
                    [pscustomobject][ordered]@{
                        TagName  = $tag.TagName
                        Workload = $workload
                        Summary  = $summary
                        Error    = $errorText
                    }
                }
            }
        }
        $queriesOk = Test-DataPointSucceeded -Name 'Label item counts (raw)'

        $rows = Invoke-DataPoint -Name 'Label item counts' -OutFile (Get-RawPath -File 'LabelItemCounts.csv') -Status $status -PassThru -Columns (Get-ExplorerColumn -File 'LabelItemCounts.csv') -ScriptBlock {
            if (-not $queriesOk) { throw 'The content explorer queries did not run, so this file cannot be built.' }
            ConvertTo-LabelItemCountRow -Queries @($queries) -Tags $tags
        }

        if ($queriesOk) {
            $bad = @($rows | Where-Object { $_.Result -ne 'Success' })
            if ($bad.Count -gt 0) {
                $message = '{0} of {1} queries failed or could not be parsed. See the Result and Error columns in LabelItemCounts.csv.' -f $bad.Count, @($rows).Count
                Write-DataPointResult -Status $status -Name 'Label item count queries' -Result Failed -Cmdlet 'Export-ContentExplorerData' -ErrorMessage $message
                Write-Warn -Message $message
            }
            else {
                Write-DataPointResult -Status $status -Name 'Label item count queries' -Result Success
            }
        }
        else {
            Write-DataPointResult -Status $status -Name 'Label item count queries' -Result Failed -ErrorMessage 'Skipped: the content explorer queries did not run.'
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
    Write-Warn -Message ('ContentExplorer collector stopped: {0}' -f $_.Exception.Message)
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
