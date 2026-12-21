#Requires -Version 5.1
<#
.SYNOPSIS
    Tests for the central column registry (lib\OutputColumns.json), zero-row output, and
    the NotLicensed data point result. No tenant connection.

.DESCRIPTION
    A read that succeeds and returns nothing must leave a header-only CSV and a Success
    data point with 0 rows, so the findings engine can tell "nothing there" from "read
    failed". Every fixture CSV must start with the registry's columns. A licensing error
    is recorded as NotLicensed, with the raw message kept, and does not make the section
    Partial. All data is fictional (contoso).
#>

BeforeAll {
    $script:repoRoot = Split-Path -Path $PSScriptRoot -Parent
    Import-Module -Name (Join-Path -Path $script:repoRoot -ChildPath 'lib/Common.psm1') -Force
    $script:registry = Get-Content -LiteralPath (Join-Path -Path $script:repoRoot -ChildPath 'lib/OutputColumns.json') -Raw | ConvertFrom-Json

    function Get-CsvHeader {
        param([string]$Path)
        $line = @(Get-Content -LiteralPath $Path -TotalCount 1 -Encoding UTF8)[0]
        if ($null -eq $line) { return @() }
        @(($line.TrimStart([char]0xFEFF)) -split ',' | ForEach-Object { $_.Trim('"') })
    }
}

Describe 'lib\OutputColumns.json' {

    It 'lists every file with a non-empty, unique column list' {
        $names = @($script:registry.files.PSObject.Properties.Name)
        $names.Count | Should -BeGreaterThan 20
        foreach ($name in $names) {
            $name | Should -Match '^(Licensing|Purview|SharePoint|ContentExplorer|ActivityExplorer|Joined|Imports)/[A-Za-z0-9_]+\.csv$'
            $columns = @($script:registry.files.$name.columns)
            $columns.Count | Should -BeGreaterThan 0 -Because $name
            @($columns | Select-Object -Unique).Count | Should -Be $columns.Count -Because $name
        }
    }

    It 'returns the columns through Get-OutputColumn, and throws for a file it does not list' {
        $columns = @(Get-OutputColumn -Section 'Purview' -File 'CustomSITs.csv')
        $columns[0] | Should -BeExactly 'Name'
        { Get-OutputColumn -Section 'Purview' -File 'NotAFile.csv' } | Should -Throw
        Get-OutputColumnDefinition -Section 'Purview' -File 'NotAFile.csv' | Should -BeNullOrEmpty
    }

    It 'matches the header of every fixture CSV file' {
        $fixtureRoot = Join-Path -Path $script:repoRoot -ChildPath 'tests/fixtures'
        $files = @(Get-ChildItem -LiteralPath $fixtureRoot -Recurse -Filter '*.csv' | Where-Object {
                ($_.Directory.Parent.Name -eq 'raw') -or ($_.Directory.Name -eq 'expected-no-onedrive')
            })
        $files.Count | Should -BeGreaterThan 20
        foreach ($file in $files) {
            $section = $file.Directory.Name
            if ($section -eq 'expected-no-onedrive') { $section = 'SharePoint' }
            $key = '{0}/{1}' -f $section, $file.Name
            $definition = $script:registry.files.$key
            $definition | Should -Not -BeNullOrEmpty -Because ('{0} is not in lib\OutputColumns.json' -f $file.FullName)
            $header = @(Get-CsvHeader -Path $file.FullName)
            $expected = @($definition.columns)
            ($header[0..($expected.Count - 1)] -join ',') | Should -BeExactly ($expected -join ',') -Because $file.FullName
            if ($header.Count -gt $expected.Count) {
                $definition.PSObject.Properties.Name | Should -Contain 'extraColumns' -Because ('{0} has columns beyond the registry' -f $file.FullName)
            }
        }
    }
}

Describe 'Zero rows and NotLicensed data points' {

    BeforeEach {
        $script:runFolder = Join-Path -Path $TestDrive -ChildPath ('cols_' + [guid]::NewGuid().ToString('N'))
        New-RunFolder -ExistingPath $script:runFolder | Out-Null
        $script:status = New-SectionStatus -Section 'Purview' -OutputPath $script:runFolder
        $script:raw = Join-Path -Path $script:runFolder -ChildPath 'raw/Purview'
    }

    It 'writes a header-only CSV from the registry when the read returns nothing, and records Success with 0 rows' {
        $out = Join-Path -Path $script:raw -ChildPath 'CustomSITs.csv'
        Invoke-DataPoint -Name 'Custom sensitive information types' -OutFile $out -Status $script:status -ScriptBlock { }
        Test-Path -LiteralPath $out | Should -BeTrue
        @(Get-Content -LiteralPath $out).Count | Should -Be 1
        (@(Get-CsvHeader -Path $out) -join ',') | Should -BeExactly ((Get-OutputColumn -Section 'Purview' -File 'CustomSITs.csv') -join ',')
        $point = $script:status.DataPoints[0]
        $point.Result | Should -BeExactly 'Success'
        $point.RowCount | Should -Be 0
        ($point.OutputFile -replace '\\', '/') | Should -BeExactly 'raw/Purview/CustomSITs.csv'
    }

    It 'records a licensing error as NotLicensed, keeps the raw error, writes no file, and leaves the section Success' {
        $out = Join-Path -Path $script:raw -ChildPath 'AutoLabelPolicies.csv'
        Invoke-DataPoint -Name 'Auto-labeling policies' -OutFile $out -Status $script:status -WarningAction SilentlyContinue -ScriptBlock {
            throw 'This feature is not licensed for your organization.'
        }
        Invoke-DataPoint -Name 'Custom sensitive information types' -OutFile (Join-Path -Path $script:raw -ChildPath 'CustomSITs.csv') -Status $script:status -ScriptBlock { }
        $point = $script:status.DataPoints[0]
        $point.Result | Should -BeExactly 'NotLicensed'
        $point.Error | Should -BeLike '*not licensed*'
        ($point.OutputFile -replace '\\', '/') | Should -BeExactly 'raw/Purview/AutoLabelPolicies.csv'
        Test-Path -LiteralPath $out | Should -BeFalse
        Get-SectionResult -DataPoints $script:status.DataPoints | Should -BeExactly 'Success'
    }

    It 'still records any other error as Failed, which makes the section Partial' {
        Invoke-DataPoint -Name 'Broken' -OutFile (Join-Path -Path $script:raw -ChildPath 'CustomSITs.csv') -Status $script:status -WarningAction SilentlyContinue -ScriptBlock { throw 'The operation timed out.' }
        Invoke-DataPoint -Name 'Fine' -OutFile (Join-Path -Path $script:raw -ChildPath 'AuditConfig.csv') -Status $script:status -ScriptBlock { [pscustomobject]@{ UnifiedAuditLogIngestionEnabled = $true } }
        $script:status.DataPoints[0].Result | Should -BeExactly 'Failed'
        Get-SectionResult -DataPoints $script:status.DataPoints | Should -BeExactly 'Partial'
    }

    It 'finds the data point for a file by its output path, even when it failed' {
        Invoke-DataPoint -Name 'Broken' -OutFile (Join-Path -Path $script:raw -ChildPath 'CustomSITs.csv') -Status $script:status -WarningAction SilentlyContinue -ScriptBlock { throw 'boom' }
        $point = Get-DataPointForFile -Status $script:status -Section 'Purview' -File 'CustomSITs.csv'
        $point.Name | Should -BeExactly 'Broken'
        Get-DataPointForFile -Status $script:status -Section 'Purview' -File 'Labels.csv' | Should -BeNullOrEmpty
    }
}

Describe 'Test-NotLicensedError' {

    It 'matches the license error texts in the list' {
        foreach ($message in @(
                'The tenant is not licensed for this feature.',
                'Your organization does not have a license for this.',
                'An E5 license is required to use this cmdlet.',
                "The term 'Get-DlpCompliancePolicy' is not recognized as the name of a cmdlet, function, script file, or operable program."
            )) {
            Test-NotLicensedError -Message $message | Should -BeTrue -Because $message
        }
    }

    It 'does not match an ordinary failure' {
        foreach ($message in @('Access is denied.', 'The operation timed out.', '', 'Unable to connect to the remote server.')) {
            Test-NotLicensedError -Message $message | Should -BeFalse -Because $message
        }
    }

    It 'keeps the patterns in an easy-to-extend list' {
        @(Get-NotLicensedPattern).Count | Should -BeGreaterThan 5
    }
}
