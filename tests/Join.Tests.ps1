#Requires -Version 5.1
<#
.SYNOPSIS
    Tests for lib\Join.psm1: the post-collection join that writes raw\Joined\Sites.csv.
    No tenant connection.

.DESCRIPTION
    The committed raw\Joined\Sites.csv files in the contoso, remediated, and unconfigured
    fixtures must be exactly what Export-JoinedData builds from the fixture SPOSites.csv and
    GroupOwners.csv. Unit tests cover system sites, the root site, group owner fallback,
    groups with no owners, and missing inputs. All data is fictional (contoso).
#>

BeforeAll {
    $script:RepoRoot = Split-Path -Path $PSScriptRoot -Parent
    Import-Module -Name (Join-Path -Path $script:RepoRoot -ChildPath 'lib/Common.psm1') -Force
    Import-Module -Name (Join-Path -Path $script:RepoRoot -ChildPath 'lib/Join.psm1') -Force

    function Get-NormalizedText {
        param([string]$Path)
        ([System.IO.File]::ReadAllText($Path)).TrimStart([char]0xFEFF) -replace "`r`n", "`n"
    }

    function Get-TestSite {
        param([hashtable]$Values)
        $site = [ordered]@{ Url = 'https://contoso.sharepoint.com/sites/Test'; Title = 'Test'; Template = 'STS#3'; Owner = 'megan.bowen@contoso.com'; GroupId = '' }
        foreach ($key in $Values.Keys) { $site[$key] = $Values[$key] }
        [pscustomobject]$site
    }

    $script:Group = [pscustomobject]@{ GroupId = '7e57c0de-6a00-4000-8000-0000000000aa'; Visibility = 'Public'; OwnerCount = '2'; OwnerUPNs = 'lee.gu@contoso.com; megan.bowen@contoso.com'; MemberCount = '5'; GuestMemberCount = '1' }
    $script:Templates = Get-SystemSiteTemplate
}

Describe 'Committed joined fixtures' {
    It 'rebuilds raw/Joined/Sites.csv for the <Scenario> fixture exactly' -TestCases @(
        @{ Scenario = 'contoso'; Source = 'fixtures/contoso' }
        @{ Scenario = 'remediated'; Source = 'fixtures/findings/remediated' }
        @{ Scenario = 'unconfigured'; Source = 'fixtures/findings/unconfigured' }
    ) {
        param($Scenario, $Source)
        $sourceFolder = Join-Path -Path $PSScriptRoot -ChildPath $Source
        $runFolder = Join-Path -Path $TestDrive -ChildPath ('join-' + $Scenario)
        New-Item -Path (Join-Path -Path $runFolder -ChildPath 'raw') -ItemType Directory -Force | Out-Null
        foreach ($section in @('SharePoint', 'Licensing')) {
            $from = Join-Path -Path $sourceFolder -ChildPath ('raw/' + $section)
            if (Test-Path -LiteralPath $from) { Copy-Item -Path $from -Destination (Join-Path -Path $runFolder -ChildPath 'raw') -Recurse }
        }
        $status = Export-JoinedData -RunFolder $runFolder 6>$null 3>$null
        $status.Result | Should -Be 'Success'
        Get-NormalizedText -Path (Join-Path -Path $runFolder -ChildPath 'raw/Joined/Sites.csv') | Should -BeExactly (Get-NormalizedText -Path (Join-Path -Path $sourceFolder -ChildPath 'raw/Joined/Sites.csv'))
    }
}

Describe 'ConvertTo-JoinedSiteRow' {
    It 'marks system templates, but never the root site' {
        $rows = @(ConvertTo-JoinedSiteRow -SystemTemplates $script:Templates -Sites @(
                (Get-TestSite -Values @{ Url = 'https://contoso.sharepoint.com/search'; Template = 'SRCHCEN#0'; Owner = '' })
                (Get-TestSite -Values @{ Url = 'https://contoso.sharepoint.com/'; Template = 'SRCHCEN#0'; Owner = '' })
                (Get-TestSite -Values @{ Url = 'https://contoso.sharepoint.com/sites/HR-Legal'; Template = 'TEAMCHANNEL#0'; Owner = '' })
            ))
        $rows[0].IsSystemSite | Should -BeTrue
        $rows[0].NoEffectiveOwner | Should -BeFalse
        $rows[1].IsSystemSite | Should -BeFalse
        $rows[1].NoEffectiveOwner | Should -BeTrue
        $rows[2].IsSystemSite | Should -BeTrue
    }

    It 'lists every system template from the brief' {
        foreach ($template in @('SRCHCEN#0', 'SPSMSITEHOST#0', 'APPCATALOG#0', 'RedirectSite#0', 'POINTPUBLISHINGHUB#0', 'POINTPUBLISHINGTOPIC#0', 'TEAMCHANNEL#0', 'TEAMCHANNEL#1')) {
            $script:Templates | Should -Contain $template
        }
    }

    It 'uses the group owners when the site owner is a group ID claim' {
        $site = Get-TestSite -Values @{ Template = 'GROUP#0'; Owner = '7e57c0de-6a00-4000-8000-0000000000aa_o'; GroupId = '{7E57C0DE-6A00-4000-8000-0000000000AA}' }
        $row = @(ConvertTo-JoinedSiteRow -Sites @($site) -Groups @($script:Group) -SystemTemplates $script:Templates)[0]
        $row.IsGroupSite | Should -BeTrue
        $row.GroupFound | Should -BeTrue
        $row.GroupVisibility | Should -Be 'Public'
        $row.GroupGuestCount | Should -Be '1'
        $row.EffectiveOwner | Should -Be 'lee.gu@contoso.com; megan.bowen@contoso.com'
        $row.NoEffectiveOwner | Should -BeFalse
    }

    It 'flags a group site whose group has no owners, even when the site owner is set' {
        $group = $script:Group.PSObject.Copy()
        $group.OwnerCount = '0'
        $group.OwnerUPNs = ''
        $site = Get-TestSite -Values @{ Template = 'GROUP#0'; Owner = 'finance-team@contoso.com'; GroupId = '7e57c0de-6a00-4000-8000-0000000000aa' }
        $row = @(ConvertTo-JoinedSiteRow -Sites @($site) -Groups @($group) -SystemTemplates $script:Templates)[0]
        $row.EffectiveOwner | Should -Be 'finance-team@contoso.com'
        $row.NoEffectiveOwner | Should -BeTrue
    }

    It 'treats an all-zero GroupId as no group, and keeps the group columns blank when the group is unknown' {
        $rows = @(ConvertTo-JoinedSiteRow -Groups @() -SystemTemplates $script:Templates -Sites @(
                (Get-TestSite -Values @{ GroupId = '00000000-0000-0000-0000-000000000000' })
                (Get-TestSite -Values @{ Template = 'GROUP#0'; Owner = ''; GroupId = '7e57c0de-6a00-4000-8000-0000000000bb' })
            ))
        $rows[0].IsGroupSite | Should -BeFalse
        $rows[1].IsGroupSite | Should -BeTrue
        $rows[1].GroupFound | Should -BeFalse
        $rows[1].GroupOwnerCount | Should -BeExactly ''
        $rows[1].NoEffectiveOwner | Should -BeTrue
    }

    It 'writes the registry columns in order' {
        $row = @(ConvertTo-JoinedSiteRow -Sites @(Get-TestSite -Values @{}) -SystemTemplates $script:Templates)[0]
        @($row.PSObject.Properties.Name) | Should -Be @(Get-OutputColumn -Section 'Joined' -File 'Sites.csv')
    }
}

Describe 'Export-JoinedData with missing inputs' {
    It 'fails the data point, writes no file, and removes a stale file when SPOSites.csv is missing' {
        $runFolder = Join-Path -Path $TestDrive -ChildPath 'no-sites'
        $joined = Join-Path -Path $runFolder -ChildPath 'raw/Joined'
        New-Item -Path $joined -ItemType Directory -Force | Out-Null
        Set-Content -LiteralPath (Join-Path -Path $joined -ChildPath 'Sites.csv') -Value 'stale'
        $status = Export-JoinedData -RunFolder $runFolder 6>$null 3>$null
        $status.Result | Should -Be 'Failed'
        @($status.DataPoints)[0].Error | Should -BeLike '*SPOSites.csv was not found*'
        Test-Path -LiteralPath (Join-Path -Path $joined -ChildPath 'Sites.csv') | Should -BeFalse
    }

    It 'still joins, with blank group columns and a warning, when GroupOwners.csv is missing' {
        $runFolder = Join-Path -Path $TestDrive -ChildPath 'no-groups'
        $sharePoint = Join-Path -Path $runFolder -ChildPath 'raw/SharePoint'
        New-Item -Path $sharePoint -ItemType Directory -Force | Out-Null
        Copy-Item -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath 'fixtures/contoso/raw/SharePoint/SPOSites.csv') -Destination $sharePoint
        $status = Export-JoinedData -RunFolder $runFolder -WarningVariable warnings -WarningAction SilentlyContinue 6>$null
        $status.Result | Should -Be 'Success'
        ($warnings -join ' ') | Should -BeLike '*GroupOwners.csv was not found*'
        $rows = @(Import-Csv -LiteralPath (Join-Path -Path $runFolder -ChildPath 'raw/Joined/Sites.csv'))
        @($rows | Where-Object { $_.GroupFound -eq 'True' }).Count | Should -Be 0
    }
}
