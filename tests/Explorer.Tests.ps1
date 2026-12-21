#Requires -Version 5.1
<#
.SYNOPSIS
    Tests for lib\Explorer.psm1 and the optional collectors\ContentExplorer.ps1 and
    collectors\ActivityExplorer.ps1. No tenant connection.

.DESCRIPTION
    Unit tests cover label resolution, the content explorer tags and counts, and the
    activity explorer page parser, rows, and summary. Collector tests run the real collector
    scripts in this process against the fake ExchangeOnlineManagement module in
    tests\fixtures\modules, which serves tests\fixtures\exchange\contoso. Their output must
    match tests\fixtures\contoso\raw\ContentExplorer and tests\fixtures\contoso\raw\ActivityExplorer.

    The fixtures follow the cmdlet output shapes marked # VERIFY: in lib\Explorer.psm1. These
    tests prove the parser and the collector logic, not the real cmdlet output.
#>

BeforeDiscovery {
    $script:ContentFileCases = @(Get-ChildItem -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath 'fixtures/contoso/raw/ContentExplorer') -File |
            Sort-Object -Property Name | ForEach-Object { @{ File = $_.Name } })
    $script:ActivityFileCases = @(Get-ChildItem -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath 'fixtures/contoso/raw/ActivityExplorer') -File |
            Sort-Object -Property Name | ForEach-Object { @{ File = $_.Name } })
}

BeforeAll {
    $script:RepoRoot = Split-Path -Path $PSScriptRoot -Parent
    $script:ExoData = Join-Path -Path $PSScriptRoot -ChildPath 'fixtures/exchange/contoso'
    $script:FakeModules = Join-Path -Path $PSScriptRoot -ChildPath 'fixtures/modules'
    $script:TenantInfo = Join-Path -Path $PSScriptRoot -ChildPath 'fixtures/contoso/raw/Licensing/TenantInfo.csv'
    $script:TenantId = '7e57c0de-0000-4000-8000-000000000001'

    if (-not (($env:PSModulePath -split [System.IO.Path]::PathSeparator) -contains $script:FakeModules)) {
        $env:PSModulePath = $script:FakeModules + [System.IO.Path]::PathSeparator + $env:PSModulePath
    }
    Import-Module -Name (Join-Path -Path $script:RepoRoot -ChildPath 'lib/Common.psm1') -Force
    Import-Module -Name (Join-Path -Path $script:RepoRoot -ChildPath 'lib/Purview.psm1') -Force
    Import-Module -Name (Join-Path -Path $script:RepoRoot -ChildPath 'lib/Explorer.psm1') -Force

    $script:Labels = @(Get-Content -LiteralPath (Join-Path -Path $script:ExoData -ChildPath 'Label.json') -Raw | ConvertFrom-Json)
    $script:Lookup = Get-LabelLookup -Labels $script:Labels

    function Get-NormalizedText {
        # JSON is compared after a parse and a compact rewrite, because Windows PowerShell 5.1
        # and PowerShell 7 indent ConvertTo-Json output differently.
        param([string]$Path)
        $text = ([System.IO.File]::ReadAllText($Path)).TrimStart([char]0xFEFF) -replace "`r`n", "`n"
        if ($Path -like '*.json') { $text = ConvertTo-Json -InputObject @($text | ConvertFrom-Json) -Depth 20 -Compress }
        $text
    }

    function Get-DataPoint {
        param($Status, [string]$Name)
        @($Status.DataPoints | Where-Object { $_.Name -eq $Name }) | Select-Object -First 1
    }

    # Runs one collector in this process against the fake module. Returns the folder, output, calls, and status.
    function Get-ExplorerRunResult {
        param(
            [Parameter(Mandatory = $true)][string]$Section,
            [Parameter(Mandatory = $true)][string]$Name,
            [string]$Fail = '',
            [string]$PageSize = '',
            [string]$DataFolder = $script:ExoData,
            [switch]$NoTenantInfo,
            [switch]$BrowserAuth,
            [hashtable]$Extra = @{}
        )
        $runFolder = Join-Path -Path $TestDrive -ChildPath $Name
        if (-not $NoTenantInfo) {
            $licensing = Join-Path -Path $runFolder -ChildPath 'raw/Licensing'
            New-Item -ItemType Directory -Path $licensing -Force | Out-Null
            [System.IO.File]::Copy($script:TenantInfo, (Join-Path -Path $licensing -ChildPath 'TenantInfo.csv'), $true)
        }
        $log = Join-Path -Path $TestDrive -ChildPath ($Name + '.exo.log')
        $env:PURVIEW_DISCOVERY_FAKE_EXO_DATA = $DataFolder
        $env:PURVIEW_DISCOVERY_FAKE_EXO_LOG = $log
        $env:PURVIEW_DISCOVERY_FAKE_EXO_FAIL = $Fail
        $env:PURVIEW_DISCOVERY_FAKE_AE_PAGESIZE = $PageSize
        $arguments = @{ OutputPath = $runFolder; TenantName = 'contoso'; AdminUpn = 'admin@contoso.com' }
        if ($BrowserAuth) { $arguments['BrowserAuth'] = $true }
        foreach ($key in $Extra.Keys) { $arguments[$key] = $Extra[$key] }
        $output = & "$PSScriptRoot/../collectors/$Section.ps1" @arguments *>&1 | Out-String
        $calls = @()
        if (Test-Path -LiteralPath $log) { $calls = @(Get-Content -LiteralPath $log | ForEach-Object { $_ | ConvertFrom-Json }) }
        [pscustomobject]@{
            RunFolder = $runFolder
            Raw       = Join-Path -Path $runFolder -ChildPath ('raw/' + $Section)
            Output    = $output
            Calls     = $calls
            Status    = (Get-Content -LiteralPath (Join-Path -Path $runFolder -ChildPath ('status/{0}.json' -f $Section)) -Raw | ConvertFrom-Json)
        }
    }

    # A copy of the fake data folder with one fixture file replaced.
    function Get-AlteredDataFolder {
        param([string]$Name, [string]$File, [string]$Json)
        $folder = Join-Path -Path $TestDrive -ChildPath ('data-' + $Name)
        New-Item -ItemType Directory -Path $folder -Force | Out-Null
        foreach ($item in @(Get-ChildItem -LiteralPath $script:ExoData -File)) {
            [System.IO.File]::Copy($item.FullName, (Join-Path -Path $folder -ChildPath $item.Name), $true)
        }
        [System.IO.File]::WriteAllText((Join-Path -Path $folder -ChildPath $File), $Json)
        $folder
    }
}

AfterAll {
    foreach ($name in @('PURVIEW_DISCOVERY_FAKE_EXO_DATA', 'PURVIEW_DISCOVERY_FAKE_EXO_LOG', 'PURVIEW_DISCOVERY_FAKE_EXO_FAIL', 'PURVIEW_DISCOVERY_FAKE_AE_PAGESIZE')) {
        [Environment]::SetEnvironmentVariable($name, $null)
    }
}

Describe 'Explorer label references' {
    It 'resolves a tenant label GUID to its path' {
        $info = ConvertTo-ExplorerLabelInfo -Lookup $script:Lookup -Reference '7e57c0de-1abe-4000-8000-000000000011' -TenantId $script:TenantId
        $info.Label | Should -Be 'Highly Confidential/Project Falcon (7e57c0de-1abe-4000-8000-000000000011)'
        $info.IsExternalLabel | Should -BeFalse
        $info.IsDirectEncryption | Should -BeFalse
    }

    It 'resolves an upper-case GUID in braces' {
        (ConvertTo-ExplorerLabelInfo -Lookup $script:Lookup -Reference '{7E57C0DE-1ABE-4000-8000-000000000005}' -TenantId $script:TenantId).LabelGuid |
            Should -Be '7e57c0de-1abe-4000-8000-000000000005'
    }

    It 'treats the tenant ID as direct encryption, not a label' {
        $info = ConvertTo-ExplorerLabelInfo -Lookup $script:Lookup -Reference $script:TenantId.ToUpperInvariant() -TenantId $script:TenantId
        $info.Label | Should -Be ('Direct encryption ({0})' -f $script:TenantId)
        $info.IsDirectEncryption | Should -BeTrue
        $info.IsExternalLabel | Should -BeFalse
    }

    It 'treats an unknown GUID as an external label when the tenant ID is known' {
        $info = ConvertTo-ExplorerLabelInfo -Lookup $script:Lookup -Reference 'e7e7e7e7-0000-4000-8000-0000000000ff' -TenantId $script:TenantId
        $info.Label | Should -Be 'External label (e7e7e7e7-0000-4000-8000-0000000000ff)'
        $info.IsExternalLabel | Should -BeTrue
        $info.IsDirectEncryption | Should -BeFalse
    }

    It 'leaves both flags unknown for an unknown GUID when the tenant ID is not known' {
        $info = ConvertTo-ExplorerLabelInfo -Lookup $script:Lookup -Reference $script:TenantId -TenantId ''
        $info.Label | Should -BeLike 'Unresolved label (*'
        $info.IsExternalLabel | Should -BeNullOrEmpty
        $info.IsDirectEncryption | Should -BeNullOrEmpty
    }

    It 'does not call a GUID external when the label list could not be read' {
        $empty = Get-LabelLookup -Labels @()
        $info = ConvertTo-ExplorerLabelInfo -Lookup $empty -Reference '7e57c0de-1abe-4000-8000-000000000005' -TenantId $script:TenantId -LabelsUnknown
        $info.Label | Should -BeLike 'Unresolved label (*'
        $info.IsExternalLabel | Should -BeNullOrEmpty
        (ConvertTo-ExplorerLabelInfo -Lookup $empty -Reference $script:TenantId -TenantId $script:TenantId -LabelsUnknown).IsDirectEncryption | Should -BeTrue
    }

    It 'reports a shared display name as ambiguous, and a name that is not a label as unknown' {
        (ConvertTo-ExplorerLabelInfo -Lookup $script:Lookup -Reference 'All Employees' -TenantId $script:TenantId).Label | Should -Be 'Ambiguous label name (All Employees)'
        (ConvertTo-ExplorerLabelInfo -Lookup $script:Lookup -Reference 'Not A Label' -TenantId $script:TenantId).Label | Should -Be 'Unknown label (Not A Label)'
        (ConvertTo-ExplorerLabelInfo -Lookup $script:Lookup -Reference 'Project Falcon' -TenantId $script:TenantId).LabelGuid | Should -Be '7e57c0de-1abe-4000-8000-000000000011'
    }

    It 'returns empty values for no reference' {
        $info = ConvertTo-ExplorerLabelInfo -Lookup $script:Lookup -Reference '  ' -TenantId $script:TenantId
        $info.Label | Should -Be ''
        $info.IsExternalLabel | Should -BeNullOrEmpty
    }

    It 'combines new and old label flags: <First> and <Second> give <Expected>' -ForEach @(
        @{ First = $true; Second = $null; Expected = $true }
        @{ First = $null; Second = $true; Expected = $true }
        @{ First = $false; Second = $null; Expected = $false }
        @{ First = $null; Second = $false; Expected = $false }
        @{ First = $false; Second = $true; Expected = $true }
        @{ First = $null; Second = $null; Expected = $null }
    ) {
        Get-CombinedExplorerFlag -First $First -Second $Second | Should -Be $Expected
    }
}

Describe 'Get-TenantIdFromRun' {
    It 'reads the tenant ID from raw\Licensing\TenantInfo.csv' {
        $folder = Join-Path -Path $TestDrive -ChildPath 'tenant-id'
        New-Item -ItemType Directory -Path (Join-Path -Path $folder -ChildPath 'raw/Licensing') -Force | Out-Null
        [System.IO.File]::Copy($script:TenantInfo, (Join-Path -Path $folder -ChildPath 'raw/Licensing/TenantInfo.csv'), $true)
        Get-TenantIdFromRun -RunFolder $folder | Should -Be $script:TenantId
    }

    It 'returns null when the file is missing or the value is not a GUID' {
        $folder = Join-Path -Path $TestDrive -ChildPath 'tenant-id-bad'
        Get-TenantIdFromRun -RunFolder $folder | Should -BeNullOrEmpty
        New-Item -ItemType Directory -Path (Join-Path -Path $folder -ChildPath 'raw/Licensing') -Force | Out-Null
        [System.IO.File]::WriteAllText((Join-Path -Path $folder -ChildPath 'raw/Licensing/TenantInfo.csv'), "`"TenantId`"`n`"not-a-guid`"`n")
        Get-TenantIdFromRun -RunFolder $folder | Should -BeNullOrEmpty
    }
}

Describe 'Content explorer tags and counts' {
    BeforeAll {
        $script:Tags = @(Get-ContentExplorerTag -Lookup $script:Lookup -TenantId $script:TenantId)
    }

    It 'queries each distinct display name once, plus the tenant ID last' {
        @($script:Tags | ForEach-Object { $_.TagName }) | Should -Be @(
            'All Employees', 'Anyone (unrestricted)', 'Confidential', 'General', 'Highly Confidential',
            'Old Label (retired)', 'Project Falcon', 'Public', 'Trusted People', $script:TenantId)
    }

    It 'marks a display name shared by sub-labels under different parents as ambiguous, and lists each label' {
        $tag = @($script:Tags | Where-Object { $_.TagName -eq 'All Employees' })[0]
        $tag.IsAmbiguousName | Should -BeTrue
        $tag.LabelGuid | Should -Be ''
        $tag.Label | Should -BeLike '*Confidential/All Employees*General/All Employees*Highly Confidential/All Employees*'
    }

    It 'marks the tenant ID tag as direct encryption' {
        $tag = $script:Tags[$script:Tags.Count - 1]
        $tag.IsDirectEncryption | Should -BeTrue
        $tag.Label | Should -Be ('Direct encryption ({0})' -f $script:TenantId)
    }

    It 'leaves out the tenant ID tag when the tenant ID is not known' {
        @(Get-ContentExplorerTag -Lookup $script:Lookup -TenantId '' | Where-Object { $_.IsDirectEncryption }).Count | Should -Be 0
    }

    It 'queries the four workloads' {
        @(Get-ContentExplorerWorkload) | Should -Be @('Exchange', 'SharePoint', 'OneDrive', 'Teams')
    }

    It 'takes the summary record from the first object and ignores the items' {
        $summary = [pscustomobject]@{ TotalCount = 5; MorePagesAvailable = $true; PageCookie = 'c'; RecordsReturned = 1 }
        $item = [pscustomobject]@{ FileName = 'a.docx' }
        (Get-ContentExplorerSummaryRecord -Response @($summary, $item)).TotalCount | Should -Be 5
        Get-ContentExplorerSummaryRecord -Response @($item) | Should -BeNullOrEmpty
        Get-ContentExplorerSummaryRecord -Response @() | Should -BeNullOrEmpty
    }

    It 'builds a row for a <Case>' -ForEach @(
        @{ Case = 'count'; Summary = @{ TotalCount = 12 }; ErrorText = $null; Result = 'Success'; Count = '12' }
        @{ Case = 'count of zero'; Summary = @{ TotalCount = 0 }; ErrorText = $null; Result = 'Success'; Count = '0' }
        @{ Case = 'missing summary'; Summary = $null; ErrorText = $null; Result = 'Unparsed'; Count = '' }
        @{ Case = 'count that is not a number'; Summary = @{ TotalCount = 'many' }; ErrorText = $null; Result = 'Unparsed'; Count = '' }
        @{ Case = 'failed call'; Summary = $null; ErrorText = 'Throttled.'; Result = 'Failed'; Count = '' }
    ) {
        $summaryObject = $null
        if ($null -ne $Summary) { $summaryObject = [pscustomobject]$Summary }
        $query = [pscustomobject]@{ TagName = 'Confidential'; Workload = 'Exchange'; Summary = $summaryObject; Error = $ErrorText }
        $row = @(ConvertTo-LabelItemCountRow -Queries @($query) -Tags $script:Tags)[0]
        $row.Result | Should -Be $Result
        [string]$row.Count | Should -Be $Count
        $row.Label | Should -Be 'Confidential (7e57c0de-1abe-4000-8000-000000000005)'
        if ($Result -ne 'Success') { $row.Error | Should -Not -BeNullOrEmpty }
    }

    It 'keeps the raw tag name for a tag that is not in the list' {
        $query = [pscustomobject]@{ TagName = 'Elsewhere'; Workload = 'Teams'; Summary = [pscustomobject]@{ TotalCount = 3 }; Error = $null }
        $row = @(ConvertTo-LabelItemCountRow -Queries @($query) -Tags $script:Tags)[0]
        $row.Label | Should -Be 'Elsewhere'
        $row.IsExternalLabel | Should -Be ''
    }
}

Describe 'Activity explorer pages, rows, and summary' {
    It 'reads a JSON page with its watermark' {
        $page = [pscustomobject]@{ RecordCount = 2; LastPage = $false; WaterMark = 'wm-2'; ResultData = '[{"Activity":"LabelApplied"},{"Activity":"LabelRemoved"}]' }
        $parsed = ConvertFrom-ActivityExplorerPage -Page $page
        $parsed.Records.Count | Should -Be 2
        $parsed.LastPage | Should -BeFalse
        $parsed.WaterMark | Should -Be 'wm-2'
    }

    It 'ends paging on <Case>' -ForEach @(
        @{ Case = 'LastPage true'; Page = @{ LastPage = $true; WaterMark = 'wm-9'; ResultData = '[]' } }
        @{ Case = 'LastPage as text'; Page = @{ LastPage = 'True'; WaterMark = 'wm-9'; ResultData = '' } }
        @{ Case = 'no watermark'; Page = @{ LastPage = $false; WaterMark = ''; ResultData = '[{"Activity":"LabelApplied"}]' } }
        @{ Case = 'no page at all'; Page = $null }
    ) {
        $pageObject = $null
        if ($null -ne $Page) { $pageObject = [pscustomobject]$Page }
        (ConvertFrom-ActivityExplorerPage -Page $pageObject).LastPage | Should -BeTrue
    }

    It 'accepts ResultData that is already parsed' {
        $page = [pscustomobject]@{ LastPage = $true; ResultData = @([pscustomobject]@{ Activity = 'LabelApplied' }) }
        (ConvertFrom-ActivityExplorerPage -Page $page).Records.Count | Should -Be 1
    }

    It 'reads the nested and alternate property names' {
        $record = '{"CreationTime":"2026-11-25T13:45:00Z","Activity":"LabelApplied","UserId":"megan.bowen@contoso.com","Workload":"SharePoint","SensitivityLabelEventData":{"SensitivityLabelId":"7e57c0de-1abe-4000-8000-000000000005","OldSensitivityLabelId":"7e57c0de-1abe-4000-8000-000000000009"}}' | ConvertFrom-Json
        $row = @(ConvertTo-LabelActivityRow -Records @($record) -Lookup $script:Lookup -TenantId $script:TenantId)[0]
        $row.Timestamp | Should -Be '2026-11-25T13:45:00Z'
        $row.User | Should -Be 'megan.bowen@contoso.com'
        $row.Label | Should -Be 'Confidential (7e57c0de-1abe-4000-8000-000000000005)'
        $row.OldLabel | Should -Be 'Highly Confidential (7e57c0de-1abe-4000-8000-000000000009)'
    }

    It 'sorts rows oldest first' {
        $records = @(
            [pscustomobject]@{ Happened = '2026-11-26T00:00:00Z'; Activity = 'LabelApplied' }
            [pscustomobject]@{ Happened = '2026-11-20T00:00:00Z'; Activity = 'LabelApplied' }
        )
        @(ConvertTo-LabelActivityRow -Records $records -Lookup $script:Lookup -TenantId $script:TenantId | ForEach-Object { $_.Timestamp }) |
            Should -Be @('2026-11-20T00:00:00Z', '2026-11-26T00:00:00Z')
    }

    It 'groups the summary by label, old label, activity, and workload, counting distinct users' {
        $rows = @(
            [pscustomobject]@{ Timestamp = '2026-11-20T08:00:00Z'; Activity = 'LabelApplied'; User = 'Megan.Bowen@contoso.com'; Workload = 'SharePoint'; Label = 'Confidential (x)'; OldLabel = '' }
            [pscustomobject]@{ Timestamp = '2026-11-21T08:00:00Z'; Activity = 'LabelApplied'; User = 'megan.bowen@contoso.com'; Workload = 'SharePoint'; Label = 'Confidential (x)'; OldLabel = '' }
            [pscustomobject]@{ Timestamp = '2026-11-22T08:00:00Z'; Activity = 'LabelApplied'; User = 'alex.wilber@contoso.com'; Workload = 'SharePoint'; Label = 'Confidential (x)'; OldLabel = '' }
            [pscustomobject]@{ Timestamp = '2026-11-23T08:00:00Z'; Activity = 'LabelChanged'; User = 'alex.wilber@contoso.com'; Workload = 'Exchange'; Label = 'General (g)'; OldLabel = 'Highly Confidential (h)' }
            [pscustomobject]@{ Timestamp = '2026-11-24T08:00:00Z'; Activity = 'LabelChanged'; User = 'alex.wilber@contoso.com'; Workload = 'Exchange'; Label = 'General (g)'; OldLabel = 'Public (p)' }
        )
        $summary = @(ConvertTo-LabelActivitySummaryRow -Rows $rows)
        $summary.Count | Should -Be 3
        $summary[0].Label | Should -Be 'Confidential (x)'
        $summary[0].Count | Should -Be 3
        $summary[0].Users | Should -Be 2
        $summary[0].FirstUtc | Should -Be '2026-11-20T08:00:00Z'
        $summary[0].LastUtc | Should -Be '2026-11-22T08:00:00Z'
        @($summary | Where-Object { $_.OldLabel -eq 'Highly Confidential (h)' }).Count | Should -Be 1
    }

    It 'uses the Activity filter for label applied, changed, and removed' {
        $filter = Get-ActivityExplorerFilter
        , $filter | Should -BeOfType [string[]]
        $filter | Should -Be @('Activity', 'LabelApplied', 'LabelChanged', 'LabelRemoved')
    }
}

Describe 'ContentExplorer collector against the fake Exchange module' {
    BeforeAll {
        $script:Content = Get-ExplorerRunResult -Section ContentExplorer -Name 'content'
        $script:ContentQueries = @($script:Content.Calls | Where-Object { $_.Command -eq 'Export-ContentExplorerData' })
    }

    It 'writes <File> exactly as the committed fixture' -ForEach $script:ContentFileCases {
        Get-NormalizedText -Path (Join-Path -Path $script:Content.Raw -ChildPath $File) |
            Should -BeExactly (Get-NormalizedText -Path (Join-Path -Path $PSScriptRoot -ChildPath ('fixtures/contoso/raw/ContentExplorer/' + $File)))
    }

    It 'runs one query per tag and workload, by sensitivity label, with the smallest page size' {
        $script:ContentQueries.Count | Should -Be 40
        @($script:ContentQueries | Where-Object { $_.Parameters.TagType -ne 'Sensitivity' }).Count | Should -Be 0
        @($script:ContentQueries | Where-Object { $_.Parameters.PageSize -ne 1 }).Count | Should -Be 0
        @($script:ContentQueries | Where-Object { $_.Parameters.TagName -eq $script:TenantId }).Count | Should -Be 4
    }

    It 'signs in to IPPS only, with the admin UPN and no -Device, and disconnects' {
        @($script:Content.Calls | Where-Object { $_.Command -eq 'Connect-IPPSSession' })[0].UserPrincipalName | Should -Be 'admin@contoso.com'
        @($script:Content.Calls | Where-Object { $_.Command -eq 'Connect-ExchangeOnline' }).Count | Should -Be 0
        @($script:Content.Calls | Where-Object { $_.Command -eq 'Disconnect-ExchangeOnline' }).Count | Should -Be 1
        @($script:Content.Calls | Where-Object { $_.Command -like 'Set-*' -or $_.Command -like 'New-*' -or $_.Command -like 'Remove-*' }).Count | Should -Be 0
    }

    It 'keeps only the summary records, never item names' {
        [System.IO.File]::ReadAllText((Join-Path -Path $script:Content.Raw -ChildPath 'LabelItemCounts_Full.json')) | Should -Not -BeLike '*Fictional item*'
    }

    It 'records the failed and unparsed queries, and finishes Partial' {
        $script:Content.Status.Result | Should -Be 'Partial'
        $point = Get-DataPoint -Status $script:Content.Status -Name 'Label item count queries'
        $point.Result | Should -Be 'Failed'
        $point.Error | Should -BeLike '2 of 40 queries*'
        (Get-DataPoint -Status $script:Content.Status -Name 'Label item counts').RowCount | Should -Be 40
        $script:Content.Output | Should -BeLike '*throttled*'
    }

    It 'passes -DisableWAM with -BrowserAuth' {
        $run = Get-ExplorerRunResult -Section ContentExplorer -Name 'content-browser' -BrowserAuth
        @($run.Calls | Where-Object { $_.Command -eq 'Connect-IPPSSession' })[0].DisableWAM | Should -BeTrue
    }
}

Describe 'ContentExplorer collector failures' {
    It 'finishes Success when every query succeeds' {
        $data = Get-AlteredDataFolder -Name 'content-clean' -File 'ContentExplorerData.json' -Json '{ "Counts": { "Public|Exchange": 5 }, "Errors": {}, "Unparsed": [] }'
        $run = Get-ExplorerRunResult -Section ContentExplorer -Name 'content-clean' -DataFolder $data
        $run.Status.Result | Should -Be 'Success'
        (Get-DataPoint -Status $run.Status -Name 'Label item count queries').Result | Should -Be 'Success'
    }

    It 'skips direct encryption, with a warning, when the tenant ID is not known' {
        $run = Get-ExplorerRunResult -Section ContentExplorer -Name 'content-no-tenant' -NoTenantInfo
        @($run.Calls | Where-Object { $_.Command -eq 'Export-ContentExplorerData' }).Count | Should -Be 36
        $run.Output | Should -BeLike '*direct encryption are not counted*'
    }

    It 'records every data point as skipped when the IPPS sign-in fails' {
        $run = Get-ExplorerRunResult -Section ContentExplorer -Name 'content-no-ipps' -Fail 'ConnectIPPS'
        $run.Status.Result | Should -Be 'Failed'
        foreach ($name in @('IPPS sign-in', 'Labels (raw)', 'Label item counts (raw)', 'Label item counts', 'Label item count queries')) {
            (Get-DataPoint -Status $run.Status -Name $name).Result | Should -Be 'Failed' -Because $name
        }
        $run.Output | Should -BeLike '*-Section ContentExplorer -ResumeFolder*'
        @($run.Calls | Where-Object { $_.Command -eq 'Disconnect-ExchangeOnline' }).Count | Should -Be 0
    }

    It 'runs no query when Get-Label fails' {
        $run = Get-ExplorerRunResult -Section ContentExplorer -Name 'content-no-labels' -Fail 'Get-Label'
        @($run.Calls | Where-Object { $_.Command -eq 'Export-ContentExplorerData' }).Count | Should -Be 0
        (Get-DataPoint -Status $run.Status -Name 'Label item counts (raw)').Error | Should -BeLike '*Get-Label failed*'
        $run.Status.Result | Should -Be 'Partial'
        @($run.Calls | Where-Object { $_.Command -eq 'Disconnect-ExchangeOnline' }).Count | Should -Be 1
    }
}

Describe 'ActivityExplorer collector against the fake Exchange module' {
    BeforeAll {
        $script:Activity = Get-ExplorerRunResult -Section ActivityExplorer -Name 'activity'
        $script:ActivityPaged = Get-ExplorerRunResult -Section ActivityExplorer -Name 'activity-paged' -PageSize '2'
    }

    It 'writes <File> exactly as the committed fixture' -ForEach $script:ActivityFileCases {
        Get-NormalizedText -Path (Join-Path -Path $script:Activity.Raw -ChildPath $File) |
            Should -BeExactly (Get-NormalizedText -Path (Join-Path -Path $PSScriptRoot -ChildPath ('fixtures/contoso/raw/ActivityExplorer/' + $File)))
    }

    It 'asks for 30 days of label applied, changed, and removed events as JSON' {
        $call = @($script:Activity.Calls | Where-Object { $_.Command -eq 'Export-ActivityExplorerData' })[0]
        $call.Parameters.OutputFormat | Should -Be 'Json'
        $call.Parameters.PageSize | Should -Be 5000
        @($call.Parameters.Filter1) | Should -Be @('Activity', 'LabelApplied', 'LabelChanged', 'LabelRemoved')
        $start = ConvertTo-UtcDateTime -Value $call.Parameters.StartTime
        $end = ConvertTo-UtcDateTime -Value $call.Parameters.EndTime
        ($end - $start).TotalDays | Should -Be 30
        ([DateTime]::UtcNow - $end).TotalMinutes | Should -BeLessThan 10
    }

    It 'finishes Success' {
        $script:Activity.Status.Result | Should -Be 'Success'
        (Get-DataPoint -Status $script:Activity.Status -Name 'Label activity paging').Result | Should -Be 'Success'
    }

    It 'follows the watermark across pages and gets the same rows' {
        $calls = @($script:ActivityPaged.Calls | Where-Object { $_.Command -eq 'Export-ActivityExplorerData' })
        $calls.Count | Should -Be 4
        @($calls | ForEach-Object { [string]$_.Parameters.PageCookie }) | Should -Be @('', 'wm-2', 'wm-4', 'wm-6')
        Get-NormalizedText -Path (Join-Path -Path $script:ActivityPaged.Raw -ChildPath 'LabelActivity.csv') |
            Should -BeExactly (Get-NormalizedText -Path (Join-Path -Path $script:Activity.Raw -ChildPath 'LabelActivity.csv'))
    }

    It 'flags the external label, direct encryption, and the downgrade' {
        $rows = @(Import-Csv -LiteralPath (Join-Path -Path $script:Activity.Raw -ChildPath 'LabelActivity.csv'))
        @($rows | Where-Object { $_.IsExternalLabel -eq 'True' }).Count | Should -Be 1
        @($rows | Where-Object { $_.IsDirectEncryption -eq 'True' }).Count | Should -Be 1
        $change = @($rows | Where-Object { $_.Activity -eq 'LabelChanged' })[0]
        $change.OldLabel | Should -BeLike 'Highly Confidential (*'
        $change.Label | Should -BeLike 'General/Anyone (unrestricted) (*'
    }
}

Describe 'ActivityExplorer collector limits and failures' {
    It 'stops at -MaxRecords and finishes Partial' {
        $run = Get-ExplorerRunResult -Section ActivityExplorer -Name 'activity-capped' -PageSize '2' -Extra @{ MaxRecords = 3 }
        $run.Status.Result | Should -Be 'Partial'
        (Get-DataPoint -Status $run.Status -Name 'Label activity paging').Error | Should -BeLike 'Stopped after 3 records*'
        @(Import-Csv -LiteralPath (Join-Path -Path $run.Raw -ChildPath 'LabelActivity.csv')).Count | Should -Be 3
        @($run.Calls | Where-Object { $_.Command -eq 'Export-ActivityExplorerData' }).Count | Should -Be 2
    }

    It 'stops when the service repeats a watermark' {
        $run = Get-ExplorerRunResult -Section ActivityExplorer -Name 'activity-stuck' -PageSize '2' -Fail 'ActivityExplorerStuckCookie'
        $run.Status.Result | Should -Be 'Partial'
        (Get-DataPoint -Status $run.Status -Name 'Label activity paging').Error | Should -BeLike '*same page watermark*'
        @($run.Calls | Where-Object { $_.Command -eq 'Export-ActivityExplorerData' }).Count | Should -Be 2
    }

    It 'records the export failure and still disconnects' {
        $run = Get-ExplorerRunResult -Section ActivityExplorer -Name 'activity-export-fail' -Fail 'Export-ActivityExplorerData'
        $run.Status.Result | Should -Be 'Partial'
        foreach ($name in @('Label activity (raw)', 'Label activity paging', 'Label activity', 'Label activity summary')) {
            (Get-DataPoint -Status $run.Status -Name $name).Result | Should -Be 'Failed' -Because $name
        }
        @($run.Calls | Where-Object { $_.Command -eq 'Disconnect-ExchangeOnline' }).Count | Should -Be 1
    }

    It 'keeps the activity, unresolved, when Get-Label fails' {
        $run = Get-ExplorerRunResult -Section ActivityExplorer -Name 'activity-no-labels' -Fail 'Get-Label'
        $run.Status.Result | Should -Be 'Partial'
        $rows = @(Import-Csv -LiteralPath (Join-Path -Path $run.Raw -ChildPath 'LabelActivity.csv'))
        $rows.Count | Should -Be 7
        @($rows | Where-Object { $_.Label -like 'External label*' }).Count | Should -Be 0
        @($rows | Where-Object { $_.IsDirectEncryption -eq 'True' }).Count | Should -Be 1
        $run.Output | Should -BeLike '*not resolved to paths*'
    }

    It 'records every data point as skipped when the IPPS sign-in fails' {
        $run = Get-ExplorerRunResult -Section ActivityExplorer -Name 'activity-no-ipps' -Fail 'ConnectIPPS'
        $run.Status.Result | Should -Be 'Failed'
        @($run.Status.DataPoints | Where-Object { $_.Result -ne 'Failed' }).Count | Should -Be 0
        @($run.Status.DataPoints).Count | Should -Be 6
    }
}

Describe 'Orchestrator with the optional collectors' {
    BeforeAll {
        $script:SavedPath = $env:PATH
        if ([System.IO.Path]::DirectorySeparatorChar -ne '\') {
            $bin = Join-Path -Path $TestDrive -ChildPath 'bin'
            New-Item -ItemType Directory -Path $bin -Force | Out-Null
            $shim = Join-Path -Path $bin -ChildPath 'powershell.exe'
            [System.IO.File]::WriteAllText($shim, "#!/bin/sh`nPOWERSHELL_TELEMETRY_OPTOUT=1 exec pwsh `"`$@`"`n")
            & chmod +x $shim
            $env:PATH = $bin + [System.IO.Path]::PathSeparator + $env:PATH
        }
        $env:PURVIEW_DISCOVERY_FAKE_EXO_DATA = $script:ExoData
        $env:PURVIEW_DISCOVERY_FAKE_EXO_LOG = Join-Path -Path $TestDrive -ChildPath 'orchestrator.exo.log'
        $env:PURVIEW_DISCOVERY_FAKE_EXO_FAIL = ''
        $env:PURVIEW_DISCOVERY_FAKE_AE_PAGESIZE = ''

        # A run folder from an earlier invocation that holds the Licensing tenant information.
        $script:Run = Join-Path -Path $TestDrive -ChildPath 'orchestrated/contoso_20261201-0900'
        New-Item -ItemType Directory -Path (Join-Path -Path $script:Run -ChildPath 'raw/Licensing') -Force | Out-Null
        [System.IO.File]::Copy($script:TenantInfo, (Join-Path -Path $script:Run -ChildPath 'raw/Licensing/TenantInfo.csv'), $true)

        $script:OrchestratorOutput = & "$PSScriptRoot/../Invoke-PurviewDiscovery.ps1" -TenantName contoso -AdminUpn admin@contoso.com `
            -Section ContentExplorer, ActivityExplorer -ResumeFolder $script:Run -SkipPreflight *>&1 | Out-String
        $script:OrchestratorExit = $LASTEXITCODE
    }

    AfterAll {
        $env:PATH = $script:SavedPath
    }

    It 'runs both collectors in child processes and reads their status' {
        (Get-Content -LiteralPath (Join-Path -Path $script:Run -ChildPath 'status/ContentExplorer.json') -Raw | ConvertFrom-Json).Result | Should -Be 'Partial'
        (Get-Content -LiteralPath (Join-Path -Path $script:Run -ChildPath 'status/ActivityExplorer.json') -Raw | ConvertFrom-Json).Result | Should -Be 'Success'
        Test-Path -LiteralPath (Join-Path -Path $script:Run -ChildPath 'raw/ContentExplorer/LabelItemCounts.csv') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path -Path $script:Run -ChildPath 'raw/ActivityExplorer/LabelActivity_Summary.csv') | Should -BeTrue
        $script:OrchestratorExit | Should -Be 1
    }

    It 'keeps the content explorer portal step and drops the activity explorer one in ManualSteps.md' {
        $text = [System.IO.File]::ReadAllText((Join-Path -Path $script:Run -ChildPath 'ManualSteps.md'))
        $text.Contains('Save to `Imports\ContentExplorer\`.') | Should -BeTrue
        $text.Contains('Collected by the optional ActivityExplorer collector') | Should -BeTrue
        $text.Contains('Save to `Imports\ActivityExplorer\`.') | Should -BeFalse
    }

    It 'shows both sections in Summary.md with the rerun command for the Partial one' {
        $text = [System.IO.File]::ReadAllText((Join-Path -Path $script:Run -ChildPath 'Summary.md'))
        $text | Should -BeLike '*| ContentExplorer | Partial |*'
        $text | Should -BeLike '*| ActivityExplorer | Success |*'
        $text | Should -BeLike '*-Section Licensing,Purview,SharePoint,ContentExplorer -ResumeFolder*'
    }
}
