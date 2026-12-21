#Requires -Version 5.1
<#
.SYNOPSIS
    Tests for lib\SharePoint.psm1 and collectors\SharePoint.ps1. No tenant connection.

.DESCRIPTION
    Unit tests cover the tenant row, site rows, and summary. Collector tests run the real
    collector script in this process against the fake Microsoft.Online.SharePoint.PowerShell
    module in tests\fixtures\modules, which serves tests\fixtures\sharepoint\contoso. Output
    with -IncludeOneDrive must match tests\fixtures\contoso\raw\SharePoint, and output without
    it must match tests\fixtures\sharepoint\expected-no-onedrive.

    The run folder of each collector test gets a copy of the Purview fixture Labels_Full.json,
    as the Purview collector would have written it earlier in the same run.
#>

BeforeDiscovery {
    $script:ExpectedFileCases = @(Get-ChildItem -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath 'fixtures/contoso/raw/SharePoint') -File |
            Sort-Object -Property Name | ForEach-Object { @{ File = $_.Name } })
    $script:NoOneDriveCases = @(Get-ChildItem -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath 'fixtures/sharepoint/expected-no-onedrive') -File |
            Sort-Object -Property Name | ForEach-Object { @{ File = $_.Name } })
    $script:CsvCases = @($script:ExpectedFileCases | Where-Object { $_.File -like '*.csv' })
}

BeforeAll {
    $script:RepoRoot = Split-Path -Path $PSScriptRoot -Parent
    $script:SpoData = Join-Path -Path $PSScriptRoot -ChildPath 'fixtures/sharepoint/contoso'
    $script:ExpectedFolder = Join-Path -Path $PSScriptRoot -ChildPath 'fixtures/contoso/raw/SharePoint'
    $script:NoOneDriveFolder = Join-Path -Path $PSScriptRoot -ChildPath 'fixtures/sharepoint/expected-no-onedrive'
    $script:LabelsJson = Join-Path -Path $PSScriptRoot -ChildPath 'fixtures/contoso/raw/Purview/Labels_Full.json'
    $script:FakeModules = Join-Path -Path $PSScriptRoot -ChildPath 'fixtures/modules'
    $script:Reference = '2026-12-01T00:00:00Z'
    $script:ReferenceDate = [DateTime]::Parse($script:Reference, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]'AdjustToUniversal,AssumeUniversal')

    if (-not (($env:PSModulePath -split [System.IO.Path]::PathSeparator) -contains $script:FakeModules)) {
        $env:PSModulePath = $script:FakeModules + [System.IO.Path]::PathSeparator + $env:PSModulePath
    }
    Import-Module -Name (Join-Path -Path $script:RepoRoot -ChildPath 'lib/Common.psm1') -Force
    Import-Module -Name (Join-Path -Path $script:RepoRoot -ChildPath 'lib/Purview.psm1') -Force
    Import-Module -Name (Join-Path -Path $script:RepoRoot -ChildPath 'lib/SharePoint.psm1') -Force

    function Get-SpoFixture {
        param([string]$Name)
        @(Get-Content -LiteralPath (Join-Path -Path $script:SpoData -ChildPath ($Name + '.json')) -Raw | ConvertFrom-Json)
    }

    function Get-SharePointRunResult {
        param([string]$Name, [string]$Fail = '', [switch]$BrowserAuth, [switch]$IncludeOneDrive, [switch]$NoLabels)
        $runFolder = Join-Path -Path $TestDrive -ChildPath $Name
        if (-not $NoLabels) {
            $purview = Join-Path -Path $runFolder -ChildPath 'raw/Purview'
            New-Item -ItemType Directory -Path $purview -Force | Out-Null
            Copy-Item -LiteralPath $script:LabelsJson -Destination $purview
        }
        $log = Join-Path -Path $TestDrive -ChildPath ($Name + '.spo.log')
        $env:PURVIEW_DISCOVERY_FAKE_SPO_DATA = $script:SpoData
        $env:PURVIEW_DISCOVERY_FAKE_SPO_LOG = $log
        $env:PURVIEW_DISCOVERY_FAKE_SPO_FAIL = $Fail
        $arguments = @{ OutputPath = $runFolder; TenantName = 'contoso'; AdminUpn = 'admin@contoso.com'; ReferenceDateUtc = $script:Reference }
        if ($BrowserAuth) { $arguments['BrowserAuth'] = $true }
        if ($IncludeOneDrive) { $arguments['IncludeOneDrive'] = $true }
        $output = & "$PSScriptRoot/../collectors/SharePoint.ps1" @arguments *>&1 | Out-String
        $calls = @()
        if (Test-Path -LiteralPath $log) { $calls = @(Get-Content -LiteralPath $log | ForEach-Object { $_ | ConvertFrom-Json }) }
        [pscustomobject]@{
            RunFolder = $runFolder
            Raw       = Join-Path -Path $runFolder -ChildPath 'raw/SharePoint'
            Output    = $output
            Calls     = $calls
            Status    = (Get-Content -LiteralPath (Join-Path -Path $runFolder -ChildPath 'status/SharePoint.json') -Raw | ConvertFrom-Json)
        }
    }

    function Get-DataPointResult {
        param($Status, [string]$Name)
        (@($Status.DataPoints | Where-Object { $_.Name -eq $Name }) | Select-Object -First 1).Result
    }

    function Get-NormalizedText {
        # JSON is compared after a parse and a compact rewrite, because Windows PowerShell 5.1
        # and PowerShell 7 indent ConvertTo-Json output differently.
        param([string]$Path)
        $text = ([System.IO.File]::ReadAllText($Path)).TrimStart([char]0xFEFF) -replace "`r`n", "`n"
        if ($Path -like '*.json') { $text = ConvertTo-Json -InputObject @($text | ConvertFrom-Json) -Depth 20 -Compress }
        $text
    }

    function Get-TestSite {
        param([hashtable]$Values)
        $site = [ordered]@{ Url = 'https://contoso.sharepoint.com/sites/Test'; Title = 'Test'; Template = 'STS#3'; Owner = 'admin@contoso.com'; SharingCapability = 'Disabled'; SensitivityLabel = ''; LastContentModifiedDate = '2026-11-30T00:00:00Z' }
        foreach ($key in $Values.Keys) { $site[$key] = $Values[$key] }
        [pscustomobject]$site
    }

    $script:Lookup = Get-LabelLookup -Labels @(Get-Content -LiteralPath $script:LabelsJson -Raw | ConvertFrom-Json)
    $script:Sites = Get-SpoFixture -Name 'Site'
    $script:SiteRows = @(ConvertTo-SpoSiteRow -Sites $script:Sites -Lookup $script:Lookup -ReferenceDate $script:ReferenceDate)
}

AfterAll {
    foreach ($name in @('PURVIEW_DISCOVERY_FAKE_SPO_DATA', 'PURVIEW_DISCOVERY_FAKE_SPO_LOG', 'PURVIEW_DISCOVERY_FAKE_SPO_FAIL')) {
        [Environment]::SetEnvironmentVariable($name, $null)
    }
}

Describe 'Tenant settings' {
    It 'builds the admin URL from the tenant name' {
        Get-SpoAdminUrl -TenantName 'Contoso' | Should -BeExactly 'https://contoso-admin.sharepoint.com'
    }

    It 'writes one row with every listed setting from the fixture' {
        $row = ConvertTo-SpoTenantRow -Tenant (Get-SpoFixture -Name 'Tenant')
        $row.SharingCapability | Should -Be 'ExternalUserAndGuestSharing'
        $row.DefaultSharingLinkType | Should -Be 'AnonymousAccess'
        $row.EnableAIPIntegration | Should -Be 'False'
        $row.ShowEveryoneExceptExternalUsersClaim | Should -Be 'True'
        $row.MissingProperties | Should -BeExactly ''
        @($row.PSObject.Properties.Name) | Should -Be (Get-SharePointColumn -File 'SPOTenant.csv')
    }

    It 'lists properties the tenant object does not have instead of failing' {
        $row = ConvertTo-SpoTenantRow -Tenant @([pscustomobject]@{ SharingCapability = 'Disabled'; EnableAIPIntegration = $true })
        $row.SharingCapability | Should -Be 'Disabled'
        $row.EnableAIPIntegration | Should -Be 'True'
        $row.MissingProperties | Should -BeLike '*DefaultSharingLinkType*'
        $row.MissingProperties | Should -Not -BeLike '*EnableAIPIntegration*'
        $row.DefaultSharingLinkType | Should -BeExactly ''
    }

    It 'throws when Get-SPOTenant returned nothing, so the data point is marked Failed' {
        { ConvertTo-SpoTenantRow -Tenant @() } | Should -Throw
        { ConvertTo-SpoTenantRow -Tenant $null } | Should -Throw
    }
}

Describe 'Site rows' {
    It 'resolves site labels to path and GUID, including a duplicate sub-label name' {
        ($script:SiteRows | Where-Object { $_.Title -eq 'Finance Budget' }).SensitivityLabelPath | Should -BeExactly 'Confidential/All Employees (7e57c0de-1abe-4000-8000-000000000007)'
        ($script:SiteRows | Where-Object { $_.Title -eq 'Executive Leadership' }).SensitivityLabelPath | Should -BeExactly 'Highly Confidential/All Employees (7e57c0de-1abe-4000-8000-000000000010)'
    }

    It 'marks a label GUID that is not in the label list as unknown' {
        ($script:SiteRows | Where-Object { $_.Title -eq 'Marketing' }).SensitivityLabelPath | Should -BeLike 'Unknown label (*'
    }

    It 'keeps the GUID and leaves the path empty when there is no label list' {
        $row = @(ConvertTo-SpoSiteRow -Sites @(Get-TestSite -Values @{ SensitivityLabel = '7e57c0de-1abe-4000-8000-000000000007' }) -Lookup $null -ReferenceDate $script:ReferenceDate)[0]
        $row.SensitivityLabel | Should -Be '7e57c0de-1abe-4000-8000-000000000007'
        $row.SensitivityLabelPath | Should -BeExactly ''
        $row.HasSensitivityLabel | Should -BeTrue
    }

    It 'treats an empty, null, or zero GUID label and group as none' {
        foreach ($value in @('', $null, '00000000-0000-0000-0000-000000000000')) {
            $row = @(ConvertTo-SpoSiteRow -Sites @(Get-TestSite -Values @{ SensitivityLabel = $value; GroupId = $value }) -Lookup $script:Lookup -ReferenceDate $script:ReferenceDate)[0]
            $row.HasSensitivityLabel | Should -BeFalse
            $row.SensitivityLabel | Should -BeExactly ''
            $row.GroupId | Should -BeExactly ''
        }
    }

    It 'marks a site stale at exactly 180 days and not at 179' {
        $at180 = @(ConvertTo-SpoSiteRow -Sites @(Get-TestSite -Values @{ LastContentModifiedDate = '2026-06-04T00:00:00Z' }) -Lookup $null -ReferenceDate $script:ReferenceDate)[0]
        $at180.DaysSinceContentModified | Should -Be 180
        $at180.IsStale | Should -BeTrue
        $at179 = @(ConvertTo-SpoSiteRow -Sites @(Get-TestSite -Values @{ LastContentModifiedDate = '2026-06-05T00:00:00Z' }) -Lookup $null -ReferenceDate $script:ReferenceDate)[0]
        $at179.IsStale | Should -BeFalse
    }

    It 'reads the modified date the same way as a string and as a DateTime' {
        $text = @(ConvertTo-SpoSiteRow -Sites @(Get-TestSite -Values @{ LastContentModifiedDate = '2026-11-01T08:00:00Z' }) -Lookup $null -ReferenceDate $script:ReferenceDate)[0]
        $date = [DateTime]::SpecifyKind([DateTime]'2026-11-01 08:00:00', [DateTimeKind]::Utc)
        $typed = @(ConvertTo-SpoSiteRow -Sites @(Get-TestSite -Values @{ LastContentModifiedDate = $date }) -Lookup $null -ReferenceDate $script:ReferenceDate)[0]
        $typed.LastContentModifiedDate | Should -BeExactly $text.LastContentModifiedDate
        $typed.DaysSinceContentModified | Should -Be $text.DaysSinceContentModified
    }

    It 'leaves staleness empty when there is no modified date' {
        $row = @(ConvertTo-SpoSiteRow -Sites @(Get-TestSite -Values @{ LastContentModifiedDate = $null }) -Lookup $null -ReferenceDate $script:ReferenceDate)[0]
        $row.DaysSinceContentModified | Should -BeNullOrEmpty
        $row.IsStale | Should -BeFalse
    }

    It 'flags ownerless sites, external sharing, and personal sites from the fixture' {
        @($script:SiteRows | Where-Object { $_.IsOwnerless } | ForEach-Object { $_.Title }) | Should -Be @('Search Center', 'Archive 2019')
        @($script:SiteRows | Where-Object { -not $_.AllowsExternalSharing } | ForEach-Object { $_.Title }) | Should -Be @('Executive Leadership', 'Project Falcon')
        @($script:SiteRows | Where-Object { $_.IsPersonalSite }).Count | Should -Be 2
    }

    It 'detects personal sites by template or by OneDrive URL' {
        Test-PersonalSite -Site ([pscustomobject]@{ Template = 'SPSPERS#10'; Url = 'https://contoso.sharepoint.com/x' }) | Should -BeTrue
        Test-PersonalSite -Site ([pscustomobject]@{ Template = ''; Url = 'https://contoso-my.sharepoint.com/personal/megan_bowen_contoso_com' }) | Should -BeTrue
        Test-PersonalSite -Site ([pscustomobject]@{ Template = 'STS#3'; Url = 'https://contoso.sharepoint.com/sites/HR' }) | Should -BeFalse
    }

    It 'reads Restricted Content Discovery and Restricted Access Control, and tolerates their absence' {
        $exec = $script:SiteRows | Where-Object { $_.Title -eq 'Executive Leadership' }
        $exec.RestrictContentOrgWideSearch | Should -BeTrue
        $exec.RestrictedAccessControl | Should -BeTrue
        $exec.RestrictedAccessControlGroups | Should -Be '7e57c0de-6a00-4000-8000-000000000004'
        $bare = @(ConvertTo-SpoSiteRow -Sites @(Get-TestSite -Values @{}) -Lookup $null -ReferenceDate $script:ReferenceDate)[0]
        $bare.RestrictContentOrgWideSearch | Should -BeFalse
        $bare.RestrictedAccessControlGroups | Should -BeExactly ''
    }

    It 'writes the fixed columns in order, sorted by URL' {
        @($script:SiteRows[0].PSObject.Properties.Name) | Should -Be (Get-SharePointColumn -File 'SPOSites.csv')
        @($script:SiteRows | ForEach-Object { $_.Url }) | Should -Be @($script:SiteRows | ForEach-Object { $_.Url } | Sort-Object)
    }

    It 'returns nothing for no sites' {
        @(ConvertTo-SpoSiteRow -Sites @() -Lookup $null -ReferenceDate $script:ReferenceDate).Count | Should -Be 0
    }
}

Describe 'Site summary' {
    BeforeAll {
        $script:Summary = @(ConvertTo-SpoSiteSummaryRow -SiteRows $script:SiteRows -ReferenceDate $script:ReferenceDate)
        function Get-SummaryCount {
            param([string]$Category, [string]$Name)
            (@($script:Summary | Where-Object { $_.Category -eq $Category -and $_.Name -eq $Name })[0]).Count
        }
    }

    It 'records the reference date first' {
        $script:Summary[0].Category | Should -Be 'Reference date'
        $script:Summary[0].Name | Should -Be '2026-12-01T00:00:00Z'
    }

    It 'counts the totals CLAUDE.md asks for' {
        Get-SummaryCount -Category 'Total' -Name 'Sites' | Should -Be 11
        Get-SummaryCount -Category 'Total' -Name 'Sites with no sensitivity label' | Should -Be 7
        Get-SummaryCount -Category 'Total' -Name 'Ownerless sites' | Should -Be 2
        Get-SummaryCount -Category 'Total' -Name 'Sites with no content change in 180 or more days' | Should -Be 3
    }

    It 'counts by template and by sharing capability, and the counts add up' {
        Get-SummaryCount -Category 'Template' -Name 'GROUP#0' | Should -Be 4
        Get-SummaryCount -Category 'SharingCapability' -Name 'Disabled' | Should -Be 2
        (@($script:Summary | Where-Object { $_.Category -eq 'Template' }) | Measure-Object -Property Count -Sum).Sum | Should -Be 11
        (@($script:Summary | Where-Object { $_.Category -eq 'SharingCapability' }) | Measure-Object -Property Count -Sum).Sum | Should -Be 11
    }

    It 'writes zero totals and no groups for no sites' {
        $empty = @(ConvertTo-SpoSiteSummaryRow -SiteRows @() -ReferenceDate $script:ReferenceDate)
        @($empty | Where-Object { $_.Category -eq 'Total' -and $_.Count -ne 0 }).Count | Should -Be 0
        @($empty | Where-Object { $_.Category -eq 'Template' }).Count | Should -Be 0
    }
}

Describe 'SharePoint collector against the fake SharePoint module' {
    BeforeAll {
        $script:Run = Get-SharePointRunResult -Name 'full' -IncludeOneDrive
        $script:NoOneDrive = Get-SharePointRunResult -Name 'no-onedrive'
    }

    It 'finishes with Success and every data point successful' {
        $script:Run.Status.Result | Should -Be 'Success'
        @($script:Run.Status.DataPoints | Where-Object { $_.Result -ne 'Success' }).Count | Should -Be 0
        @($script:Run.Status.DataPoints).Count | Should -Be 6
    }

    It 'writes exactly the committed contoso fixture files' {
        $actual = @(Get-ChildItem -LiteralPath $script:Run.Raw -File | Sort-Object -Property Name | ForEach-Object { $_.Name })
        $actual | Should -Be @(@('SPOSites.csv', 'SPOSites_Full.json', 'SPOSites_Summary.csv', 'SPOTenant.csv', 'SPOTenant_Full.json') | Sort-Object)
        $expected = @(Get-ChildItem -LiteralPath $script:ExpectedFolder -File | Sort-Object -Property Name | ForEach-Object { $_.Name })
        $actual | Should -Be $expected
    }

    It 'matches the committed fixture <File> with -IncludeOneDrive' -ForEach $script:ExpectedFileCases {
        Get-NormalizedText -Path (Join-Path -Path $script:Run.Raw -ChildPath $File) | Should -BeExactly (Get-NormalizedText -Path (Join-Path -Path $script:ExpectedFolder -ChildPath $File))
    }

    It 'matches the committed fixture <File> without -IncludeOneDrive' -ForEach $script:NoOneDriveCases {
        Get-NormalizedText -Path (Join-Path -Path $script:NoOneDrive.Raw -ChildPath $File) | Should -BeExactly (Get-NormalizedText -Path (Join-Path -Path $script:NoOneDriveFolder -ChildPath $File))
    }

    It 'starts <File> with its fixed columns' -ForEach $script:CsvCases {
        $header = @(Import-Csv -LiteralPath (Join-Path -Path $script:ExpectedFolder -ChildPath $File) | Select-Object -First 1)[0].PSObject.Properties.Name
        @($header) | Should -Be (Get-SharePointColumn -File $File)
    }

    It 'connects to the admin URL with the default sign-in, and asks for all sites with detail' {
        $connect = @($script:Run.Calls | Where-Object { $_.Command -eq 'Connect-SPOService' })
        $connect.Count | Should -Be 1
        $connect[0].Url | Should -BeExactly 'https://contoso-admin.sharepoint.com'
        $connect[0].UseSystemBrowserBound | Should -BeFalse
        $site = @($script:Run.Calls | Where-Object { $_.Command -eq 'Get-SPOSite' })[0]
        $site.Limit | Should -Be 'All'
        $site.Detailed | Should -BeTrue
    }

    It 'asks for personal sites only with -IncludeOneDrive' {
        (@($script:Run.Calls | Where-Object { $_.Command -eq 'Get-SPOSite' })[0]).IncludePersonalSite | Should -BeTrue
        (@($script:NoOneDrive.Calls | Where-Object { $_.Command -eq 'Get-SPOSite' })[0]).IncludePersonalSite | Should -BeFalse
        @(Import-Csv -LiteralPath (Join-Path -Path $script:NoOneDrive.Raw -ChildPath 'SPOSites.csv') | Where-Object { $_.IsPersonalSite -eq 'True' }).Count | Should -Be 0
    }

    It 'calls only Get, Connect, and Disconnect cmdlets, and disconnects once at the end' {
        @($script:Run.Calls | Where-Object { $_.Command -notmatch '^(Get|Connect|Disconnect)-' }).Count | Should -Be 0
        @($script:Run.Calls | Where-Object { $_.Command -eq 'Disconnect-SPOService' }).Count | Should -Be 1
        ($script:Run.Calls | Select-Object -Last 1).Command | Should -Be 'Disconnect-SPOService'
    }

    It 'passes -UseSystemBrowser $true with -BrowserAuth' {
        $run = Get-SharePointRunResult -Name 'browser' -BrowserAuth
        $connect = @($run.Calls | Where-Object { $_.Command -eq 'Connect-SPOService' })[0]
        $connect.UseSystemBrowserBound | Should -BeTrue
        $connect.UseSystemBrowser | Should -BeTrue
        $run.Status.Result | Should -Be 'Success'
    }

    It 'writes label GUIDs without paths, and warns, when the Purview labels are not in the run folder' {
        $run = Get-SharePointRunResult -Name 'no-labels' -NoLabels -IncludeOneDrive
        $run.Status.Result | Should -Be 'Success'
        $rows = @(Import-Csv -LiteralPath (Join-Path -Path $run.Raw -ChildPath 'SPOSites.csv'))
        ($rows | Where-Object { $_.Title -eq 'Finance Budget' }).SensitivityLabel | Should -Be '7e57c0de-1abe-4000-8000-000000000007'
        @($rows | Where-Object { $_.SensitivityLabelPath }).Count | Should -Be 0
        $run.Output | Should -BeLike '*Labels_Full.json was not found*'
    }
}

Describe 'SharePoint collector failures' {
    It 'marks the section Failed, records skipped points, prints the rerun hint, and skips Disconnect when sign-in fails' {
        $run = Get-SharePointRunResult -Name 'connect-fail' -Fail 'Connect'
        $run.Status.Result | Should -Be 'Failed'
        Get-DataPointResult -Status $run.Status -Name 'SharePoint admin sign-in' | Should -Be 'Failed'
        (@($run.Status.DataPoints | Where-Object { $_.Name -eq 'Sites' })[0]).Error | Should -BeLike 'Skipped*'
        @($run.Status.DataPoints).Count | Should -Be 6
        @($run.Calls | Where-Object { $_.Command -eq 'Disconnect-SPOService' }).Count | Should -Be 0
        $run.Output | Should -BeLike '*-Section SharePoint -ResumeFolder*'
        $run.Output | Should -BeLike '*-BrowserAuth*'
    }

    It 'still collects sites when Get-SPOTenant fails' {
        $run = Get-SharePointRunResult -Name 'tenant-fail' -Fail 'Get-SPOTenant'
        $run.Status.Result | Should -Be 'Partial'
        Get-DataPointResult -Status $run.Status -Name 'Tenant settings' | Should -Be 'Failed'
        Get-DataPointResult -Status $run.Status -Name 'Sites' | Should -Be 'Success'
        Get-DataPointResult -Status $run.Status -Name 'Site summary' | Should -Be 'Success'
        Test-Path -LiteralPath (Join-Path -Path $run.Raw -ChildPath 'SPOTenant.csv') | Should -BeFalse
        ($run.Calls | Select-Object -Last 1).Command | Should -Be 'Disconnect-SPOService'
    }

    It 'builds no site files when Get-SPOSite fails, and keeps the tenant settings' {
        $run = Get-SharePointRunResult -Name 'site-fail' -Fail 'Get-SPOSite'
        $run.Status.Result | Should -Be 'Partial'
        foreach ($name in @('Sites (raw)', 'Sites', 'Site summary')) {
            Get-DataPointResult -Status $run.Status -Name $name | Should -Be 'Failed'
        }
        Get-DataPointResult -Status $run.Status -Name 'Tenant settings' | Should -Be 'Success'
        Test-Path -LiteralPath (Join-Path -Path $run.Raw -ChildPath 'SPOSites_Summary.csv') | Should -BeFalse
    }
}

Describe 'Orchestrator with the real SharePoint collector' {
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
        $env:PURVIEW_DISCOVERY_FAKE_SPO_DATA = $script:SpoData
        $env:PURVIEW_DISCOVERY_FAKE_SPO_LOG = Join-Path -Path $TestDrive -ChildPath 'orchestrator.spo.log'
        $env:PURVIEW_DISCOVERY_FAKE_SPO_FAIL = ''
        # A resumed run folder that already holds the Purview labels, as after a Purview section.
        $script:ResumeFolder = Join-Path -Path $TestDrive -ChildPath 'orchestrator output/contoso_20261201-0900'
        $purview = Join-Path -Path $script:ResumeFolder -ChildPath 'raw/Purview'
        New-Item -ItemType Directory -Path $purview -Force | Out-Null
        Copy-Item -LiteralPath $script:LabelsJson -Destination $purview
        $script:OrchestratorOutput = & "$PSScriptRoot/../Invoke-PurviewDiscovery.ps1" -TenantName contoso -AdminUpn admin@contoso.com `
            -ResumeFolder $script:ResumeFolder -Section SharePoint -IncludeOneDrive -SkipPreflight *>&1 | Out-String
        $script:OrchestratorExit = $LASTEXITCODE
    }

    AfterAll {
        $env:PATH = $script:SavedPath
    }

    It 'runs the collector in a child process, passes -IncludeOneDrive, and resolves labels from the resumed folder' {
        $status = Get-Content -LiteralPath (Join-Path -Path $script:ResumeFolder -ChildPath 'status/SharePoint.json') -Raw | ConvertFrom-Json
        $status.Result | Should -Be 'Success'
        $rows = @(Import-Csv -LiteralPath (Join-Path -Path $script:ResumeFolder -ChildPath 'raw/SharePoint/SPOSites.csv'))
        @($rows | Where-Object { $_.IsPersonalSite -eq 'True' }).Count | Should -Be 2
        ($rows | Where-Object { $_.Title -eq 'Project Falcon' }).SensitivityLabelPath | Should -BeLike 'Highly Confidential/Project Falcon (*'
        $script:OrchestratorExit | Should -Be 0
        $script:OrchestratorOutput | Should -BeLike '*SharePoint*Success*'
    }
}
