#Requires -Version 5.1
<#
.SYNOPSIS
    Tests for lib\Imports.psm1: reading the SharePoint Advanced Management reports the
    operator saves in Imports\SharePointAdvancedManagement\. No tenant connection.

.DESCRIPTION
    The committed raw\Imports\ files in the contoso and remediated fixtures must be exactly
    what Export-ImportedData builds from the report files in tests\fixtures\imports\. Unit
    tests cover file classification, column mapping, lines above the header, counts, a
    report that cannot be read, a report from another tenant, and stale output. All data
    is fictional (contoso).
#>

BeforeAll {
    $script:RepoRoot = Split-Path -Path $PSScriptRoot -Parent
    Import-Module -Name (Join-Path -Path $script:RepoRoot -ChildPath 'lib/Common.psm1') -Force
    Import-Module -Name (Join-Path -Path $script:RepoRoot -ChildPath 'lib/Imports.psm1') -Force
    Import-Module -Name (Join-Path -Path $script:RepoRoot -ChildPath 'lib/Findings.psm1') -Force
    $script:Map = Get-ImportMap

    function Get-NormalizedText {
        param([string]$Path)
        ([System.IO.File]::ReadAllText($Path)).TrimStart([char]0xFEFF) -replace "`r`n", "`n"
    }

    # A run folder whose Imports folder holds the given report files.
    function Get-ImportRunFolder {
        param([string]$Name, [string]$FromFixture = '', [hashtable]$Files = @{})
        $run = Join-Path -Path $TestDrive -ChildPath ('{0}_{1}' -f $Name, [guid]::NewGuid().ToString('N'))
        $in = Join-Path -Path $run -ChildPath 'Imports/SharePointAdvancedManagement'
        New-Item -ItemType Directory -Path $in -Force | Out-Null
        if ($FromFixture) { Copy-Item -Path (Join-Path -Path $PSScriptRoot -ChildPath ('fixtures/imports/{0}/*' -f $FromFixture)) -Destination $in }
        foreach ($file in $Files.Keys) { [System.IO.File]::WriteAllText((Join-Path -Path $in -ChildPath $file), $Files[$file]) }
        return $run
    }

    function Get-Point {
        param($Status, [string]$Name)
        @($Status.DataPoints | Where-Object { $_.Name -eq $Name })[0]
    }

    $script:LinkHeader = 'Site name,Site URL,Site template,Primary admin email,Site sensitivity,Number of sharing links'
}

Describe 'Imports against the fixtures' {
    It 'builds the committed raw\Imports files from the <Scenario> report files' -ForEach @(
        @{ Scenario = 'contoso'; Expected = 'fixtures/contoso/raw/Imports' }
        @{ Scenario = 'remediated'; Expected = 'fixtures/findings/remediated/raw/Imports' }
    ) {
        $run = Get-ImportRunFolder -Name $Scenario -FromFixture $Scenario
        $status = Export-ImportedData -RunFolder $run -TenantName 'contoso' 6>$null 3>$null
        $status.Result | Should -Be 'Success'
        $expectedFolder = Join-Path -Path $PSScriptRoot -ChildPath $Expected
        $expectedFiles = @(Get-ChildItem -LiteralPath $expectedFolder -Filter '*.csv' | ForEach-Object { $_.Name } | Sort-Object)
        $actualFiles = @(Get-ChildItem -LiteralPath (Join-Path -Path $run -ChildPath 'raw/Imports') -Filter '*.csv' | ForEach-Object { $_.Name } | Sort-Object)
        $actualFiles | Should -Be $expectedFiles
        foreach ($file in $expectedFiles) {
            Get-NormalizedText -Path (Join-Path -Path $run -ChildPath ('raw/Imports/' + $file)) | Should -BeExactly (Get-NormalizedText -Path (Join-Path -Path $expectedFolder -ChildPath $file)) -Because $file
        }
    }

    It 'skips lines above the header and the totals row, and reads counts written with commas' {
        $run = Get-ImportRunFolder -Name 'anyone' -FromFixture 'contoso'
        $null = Export-ImportedData -RunFolder $run -TenantName 'contoso' 6>$null 3>$null
        $rows = @(Import-Csv -LiteralPath (Join-Path -Path $run -ChildPath 'raw/Imports/AnyoneLinks.csv'))
        @($rows | ForEach-Object { $_.SiteUrl }) | Should -Be @('https://contoso.sharepoint.com/', 'https://contoso.sharepoint.com/sites/Marketing')
        $rows[1].LinkCount | Should -Be '1204'
    }

    It 'joins the Everyone grants from the EEEU report and the site permissions report' {
        $run = Get-ImportRunFolder -Name 'everyone' -FromFixture 'contoso'
        $null = Export-ImportedData -RunFolder $run -TenantName 'contoso' 6>$null 3>$null
        $rows = @(Import-Csv -LiteralPath (Join-Path -Path $run -ChildPath 'raw/Imports/EveryoneGrants.csv'))
        @($rows | Where-Object { $_.HasEveryoneGrant -eq 'True' } | ForEach-Object { $_.SiteUrl }) | Should -Be @(
            'https://contoso.sharepoint.com/sites/ExecLeadership', 'https://contoso.sharepoint.com/sites/Finance-Budget', 'https://contoso.sharepoint.com/sites/HR')
        (@($rows | Where-Object { $_.SiteUrl -like '*/HR' })[0]).Report | Should -Be 'EveryoneGrants'
        @($rows | Where-Object { $_.SiteUrl -like '*/' -and $_.SiteUrl -notmatch '^https://[^/]+/$' }).Count | Should -Be 0
    }
}

Describe 'Imports with no reports, or reports it cannot use' {
    It 'records only the empty file list when there is no Imports folder' {
        $run = Join-Path -Path $TestDrive -ChildPath ('none_' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $run -Force | Out-Null
        $status = Export-ImportedData -RunFolder $run -TenantName 'contoso' 6>$null
        $status.Result | Should -Be 'Success'
        @($status.DataPoints | ForEach-Object { $_.Name }) | Should -Be @('Report files')
        @(Get-ChildItem -LiteralPath (Join-Path -Path $run -ChildPath 'raw/Imports') | ForEach-Object { $_.Name }) | Should -Be @('ReportFiles.csv')
        (Get-NormalizedText -Path (Join-Path -Path $run -ChildPath 'raw/Imports/ReportFiles.csv')).Trim() | Should -BeExactly '"File","Report","Rows","MatchedColumns","UnmatchedColumns","Note"'
    }

    It 'lists a file it cannot classify and a file that is not CSV, and reads neither' {
        $run = Get-ImportRunFolder -Name 'odd' -Files @{ 'report (1).csv' = ($script:LinkHeader + "`n"); 'notes.txt' = 'n/a' }
        $status = Export-ImportedData -RunFolder $run -TenantName 'contoso' 6>$null 3>$null
        $status.Result | Should -Be 'Success'
        $files = @(Import-Csv -LiteralPath (Join-Path -Path $run -ChildPath 'raw/Imports/ReportFiles.csv'))
        (@($files | Where-Object { $_.File -eq 'report (1).csv' })[0]).Report | Should -Be 'Unrecognized'
        (@($files | Where-Object { $_.File -eq 'report (1).csv' })[0]).Note | Should -BeLike '*Rename it to start with one of: EveryoneGrants*AnyoneLinks*'
        (@($files | Where-Object { $_.File -eq 'notes.txt' })[0]).Report | Should -Be 'Unsupported'
        @($status.DataPoints).Count | Should -Be 1
    }

    It 'fails only the report it cannot read, names the file, and still writes the others' {
        $run = Get-ImportRunFolder -Name 'broken' -Files @{
            'AnyoneLinks.csv'       = "Site name,Address of the site`nMarketing,https://contoso.sharepoint.com/sites/Marketing`n"
            'OrganizationLinks.csv' = ($script:LinkHeader + "`nHR,https://contoso.sharepoint.com/sites/HR,GROUP#0,megan.bowen@contoso.com,,4`n")
        }
        $status = Export-ImportedData -RunFolder $run -TenantName 'contoso' 6>$null 3>$null
        $status.Result | Should -Be 'Partial'
        $anyone = Get-Point -Status $status -Name 'Sharing links: Anyone links'
        $anyone.Result | Should -Be 'Failed'
        $anyone.Error | Should -BeLike '*AnyoneLinks.csv*No site URL column*rules\imports-map.json*'
        Test-Path -LiteralPath (Join-Path -Path $run -ChildPath 'raw/Imports/AnyoneLinks.csv') | Should -BeFalse
        (Get-Point -Status $status -Name 'Sharing links: People in your organization links').Result | Should -Be 'Success'

        $context = Get-FindingContext -RunFolder $run
        $source = Get-FindingSource -Context $context -Source 'Imports/AnyoneLinks.csv'
        $source.State | Should -Be 'Failed'
        $source.Reason | Should -BeLike '*ReportFiles.csv*-ReportOnly*'
    }

    It 'refuses a report whose sites are all on another tenant, and warns on a multi-geo site' {
        $run = Get-ImportRunFolder -Name 'foreign' -Files @{
            'AnyoneLinks.csv'       = ($script:LinkHeader + "`nSales,https://fabrikam.sharepoint.com/sites/Sales,STS#3,a@fabrikam.com,,2`n")
            'OrganizationLinks.csv' = ($script:LinkHeader + "`nHR,https://contoso.sharepoint.com/sites/HR,GROUP#0,m@contoso.com,,4`nEU,https://contosoeur.sharepoint.com/sites/EU,STS#3,m@contoso.com,,1`n")
        }
        $status = Export-ImportedData -RunFolder $run -TenantName 'contoso' 6>$null 3>$null
        $anyone = Get-Point -Status $status -Name 'Sharing links: Anyone links'
        $anyone.Result | Should -Be 'Failed'
        $anyone.Error | Should -BeLike '*outside contoso.sharepoint.com*another tenant*'
        $org = Get-Point -Status $status -Name 'Sharing links: People in your organization links'
        $org.Result | Should -Be 'Success'
        $org.RowCount | Should -Be 2
    }

    It 'removes output from an earlier run when the report is taken out of the Imports folder' {
        $run = Get-ImportRunFolder -Name 'stale' -FromFixture 'contoso'
        $null = Export-ImportedData -RunFolder $run -TenantName 'contoso' 6>$null 3>$null
        Test-Path -LiteralPath (Join-Path -Path $run -ChildPath 'raw/Imports/AnyoneLinks.csv') | Should -BeTrue
        $in = Join-Path -Path $run -ChildPath 'Imports/SharePointAdvancedManagement'
        Get-ChildItem -LiteralPath $in -Filter 'AnyoneLinks*' | ForEach-Object { [System.IO.File]::Delete($_.FullName) }
        $null = Export-ImportedData -RunFolder $run -TenantName 'contoso' 6>$null 3>$null
        Test-Path -LiteralPath (Join-Path -Path $run -ChildPath 'raw/Imports/AnyoneLinks.csv') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path -Path $run -ChildPath 'raw/Imports/OrganizationLinks.csv') | Should -BeTrue
    }

    It 'keeps the newest file when a site is in two files of the same report' {
        $run = Get-ImportRunFolder -Name 'dupes' -Files @{
            'AnyoneLinks_old.csv' = ($script:LinkHeader + "`nMarketing,https://contoso.sharepoint.com/sites/Marketing,STS#3,a@contoso.com,,9`n")
            'AnyoneLinks_new.csv' = ($script:LinkHeader + "`nMarketing,https://contoso.sharepoint.com/sites/Marketing,STS#3,a@contoso.com,,2`n")
        }
        $in = Join-Path -Path $run -ChildPath 'Imports/SharePointAdvancedManagement'
        [System.IO.File]::SetLastWriteTimeUtc((Join-Path -Path $in -ChildPath 'AnyoneLinks_old.csv'), [datetime]'2026-11-01')
        [System.IO.File]::SetLastWriteTimeUtc((Join-Path -Path $in -ChildPath 'AnyoneLinks_new.csv'), [datetime]'2026-12-01')
        $null = Export-ImportedData -RunFolder $run -TenantName 'contoso' 6>$null 3>$null
        $rows = @(Import-Csv -LiteralPath (Join-Path -Path $run -ChildPath 'raw/Imports/AnyoneLinks.csv'))
        $rows.Count | Should -Be 1
        $rows[0].LinkCount | Should -Be '2'
        $rows[0].SourceFile | Should -Be 'AnyoneLinks_new.csv'
    }
}

Describe 'Import helpers' {
    It 'classifies <File> as <Report>' -ForEach @(
        @{ File = 'AnyoneLinks_2026-12-01.csv'; Report = 'AnyoneLinks' }
        @{ File = 'Sharing links - Anyone.csv'; Report = 'AnyoneLinks' }
        @{ File = 'People in your organization links.csv'; Report = 'OrganizationLinks' }
        @{ File = 'Specific people links shared externally.csv'; Report = 'ExternalLinks' }
        @{ File = 'Content shared with Everyone except external users.csv'; Report = 'EveryoneGrants' }
        @{ File = 'EEEU report.csv'; Report = 'EveryoneGrants' }
        @{ File = 'Site permissions.csv'; Report = 'SitePermissions' }
        @{ File = 'Oversharing baseline.csv'; Report = 'SitePermissions' }
    ) {
        (Get-ImportReportType -FileName $File -Map $script:Map).name | Should -Be $Report
    }

    It 'returns nothing for a file name that names no report' {
        Get-ImportReportType -FileName 'download (3).csv' -Map $script:Map | Should -BeNullOrEmpty
    }

    It 'maps each field to the most specific header, and uses a header once' {
        $fields = Get-ImportFieldMap -Headers @('Site name', 'Site URL', 'Primary admin', 'Primary admin email', 'Everyone', 'EEEU') -Map $script:Map
        $fields['SiteUrl'] | Should -Be 'Site URL'
        $fields['PrimaryAdmin'] | Should -Be 'Primary admin email'
        $fields['EveryoneExceptExternalCount'] | Should -Be 'EEEU'
        $fields['EveryoneCount'] | Should -Be 'Everyone'
        @($fields.Values | Select-Object -Unique).Count | Should -Be @($fields.Values).Count
    }

    It 'parses counts and splits quoted CSV lines' {
        ConvertTo-ImportCount -Value ' 1,204 ' | Should -Be '1204'
        ConvertTo-ImportCount -Value 'n/a' | Should -Be ''
        ConvertTo-ImportCount -Value '' | Should -Be ''
        ConvertFrom-CsvLine -Line '"Site name","Site, URL",x' | Should -Be @('Site name', 'Site, URL', 'x')
        ConvertFrom-CsvLine -Line '"a ""quoted"" b",c' | Should -Be @('a "quoted" b', 'c')
    }

    It 'matches site URLs to the tenant, including OneDrive, and not a lookalike' {
        Test-TenantSiteUrl -Url 'https://contoso.sharepoint.com/sites/HR' -TenantName 'contoso' | Should -BeTrue
        Test-TenantSiteUrl -Url 'https://contoso-my.sharepoint.com/personal/a' -TenantName 'contoso' | Should -BeTrue
        Test-TenantSiteUrl -Url 'https://contoso.sharepoint.com/' -TenantName 'Contoso' | Should -BeTrue
        Test-TenantSiteUrl -Url 'https://contosoltd.sharepoint.com/sites/HR' -TenantName 'contoso' | Should -BeFalse
        Test-TenantSiteUrl -Url 'https://fabrikam.sharepoint.com/sites/contoso' -TenantName 'contoso' | Should -BeFalse
    }
}
