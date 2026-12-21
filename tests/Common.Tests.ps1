#Requires -Version 5.1
<#
.SYNOPSIS
    Unit tests for lib\Common.psm1. No tenant connection.

.DESCRIPTION
    Covers the writers, data point capture, section status files, run folder layout,
    safe property access, and the label path map, including sub-labels with the same
    display name under different parents. All label data is fictional (contoso).
#>

BeforeAll {
    $script:repoRoot = Split-Path -Path $PSScriptRoot -Parent
    Import-Module -Name (Join-Path -Path $script:repoRoot -ChildPath 'lib/Common.psm1') -Force

    # Fictional label set. Two parents each have a sub-label called 'All Employees'.
    $script:sampleLabels = @(
        [pscustomobject]@{ Guid = '11111111-1111-1111-1111-000000000001'; ImmutableId = '11111111-1111-1111-1111-000000000001'; DisplayName = 'Public'; Name = 'Public'; ParentId = $null }
        [pscustomobject]@{ Guid = '11111111-1111-1111-1111-000000000002'; ImmutableId = '11111111-1111-1111-1111-000000000002'; DisplayName = 'Confidential'; Name = 'Confidential'; ParentId = $null }
        [pscustomobject]@{ Guid = '11111111-1111-1111-1111-000000000003'; ImmutableId = '11111111-1111-1111-1111-000000000003'; DisplayName = 'All Employees'; Name = 'Confidential-AllEmployees'; ParentId = '11111111-1111-1111-1111-000000000002' }
        [pscustomobject]@{ Guid = '11111111-1111-1111-1111-000000000004'; ImmutableId = '11111111-1111-1111-1111-000000000004'; DisplayName = 'Highly Confidential'; Name = 'HighlyConfidential'; ParentId = $null }
        [pscustomobject]@{ Guid = '11111111-1111-1111-1111-000000000005'; ImmutableId = '11111111-1111-1111-1111-000000000005'; DisplayName = 'All Employees'; Name = 'HighlyConfidential-AllEmployees'; ParentId = '{11111111-1111-1111-1111-000000000004}' }
    )
}

Describe 'Get-LabelPathMap' {

    BeforeAll {
        $script:map = Get-LabelPathMap -Labels $script:sampleLabels
    }

    It 'gives top-level labels their own name as the path' {
        $script:map['11111111-1111-1111-1111-000000000002'].Path | Should -BeExactly 'Confidential'
        $script:map['11111111-1111-1111-1111-000000000002'].IsSubLabel | Should -BeFalse
    }

    It 'keeps duplicate sub-label names apart by parent' {
        $first = $script:map['11111111-1111-1111-1111-000000000003']
        $second = $script:map['11111111-1111-1111-1111-000000000005']
        $first.DisplayName | Should -BeExactly $second.DisplayName
        $first.Path | Should -BeExactly 'Confidential/All Employees'
        $second.Path | Should -BeExactly 'Highly Confidential/All Employees'
        $first.IsSubLabel | Should -BeTrue
    }

    It 'includes the GUID in every reference' {
        $script:map['11111111-1111-1111-1111-000000000005'].Reference |
            Should -BeExactly 'Highly Confidential/All Employees (11111111-1111-1111-1111-000000000005)'
    }

    It 'resolves a ParentId written with braces and upper case' {
        $labels = @(
            [pscustomobject]@{ Guid = 'AAAAAAAA-0000-0000-0000-000000000001'; DisplayName = 'Parent'; ParentId = $null }
            [pscustomobject]@{ Guid = 'aaaaaaaa-0000-0000-0000-000000000002'; DisplayName = 'Child'; ParentId = '{AAAAAAAA-0000-0000-0000-000000000001}' }
        )
        $map = Get-LabelPathMap -Labels $labels
        $map['aaaaaaaa-0000-0000-0000-000000000002'].Path | Should -BeExactly 'Parent/Child'
    }

    It 'indexes by ImmutableId when it differs from Guid' {
        $labels = @([pscustomobject]@{ Guid = 'bbbbbbbb-0000-0000-0000-000000000001'; ImmutableId = 'cccccccc-0000-0000-0000-000000000001'; DisplayName = 'General'; ParentId = $null })
        $map = Get-LabelPathMap -Labels $labels
        $map['cccccccc-0000-0000-0000-000000000001'].Path | Should -BeExactly 'General'
    }

    It 'resolves a parent referenced by its ImmutableId' {
        $labels = @(
            [pscustomobject]@{ Guid = 'dddddddd-0000-0000-0000-000000000001'; ImmutableId = 'eeeeeeee-0000-0000-0000-000000000001'; DisplayName = 'Parent'; ParentId = $null }
            [pscustomobject]@{ Guid = 'dddddddd-0000-0000-0000-000000000002'; DisplayName = 'Child'; ParentId = 'eeeeeeee-0000-0000-0000-000000000001' }
        )
        (Get-LabelPathMap -Labels $labels)['dddddddd-0000-0000-0000-000000000002'].Path | Should -BeExactly 'Parent/Child'
    }

    It 'marks a sub-label whose parent is missing' {
        $labels = @([pscustomobject]@{ Guid = 'ffffffff-0000-0000-0000-000000000001'; DisplayName = 'Orphan'; ParentId = 'ffffffff-0000-0000-0000-000000000099' })
        (Get-LabelPathMap -Labels $labels)['ffffffff-0000-0000-0000-000000000001'].Path |
            Should -BeExactly '(missing parent ffffffff-0000-0000-0000-000000000099)/Orphan'
    }

    It 'stops on a parent loop instead of hanging' {
        $labels = @(
            [pscustomobject]@{ Guid = '99999999-0000-0000-0000-000000000001'; DisplayName = 'A'; ParentId = '99999999-0000-0000-0000-000000000002' }
            [pscustomobject]@{ Guid = '99999999-0000-0000-0000-000000000002'; DisplayName = 'B'; ParentId = '99999999-0000-0000-0000-000000000001' }
        )
        $map = Get-LabelPathMap -Labels $labels
        $map['99999999-0000-0000-0000-000000000001'].Path | Should -BeExactly 'B/A'
    }

    It 'falls back to Name when DisplayName is missing, and skips objects with no ID' {
        $labels = @(
            [pscustomobject]@{ Guid = '12121212-0000-0000-0000-000000000001'; Name = 'NameOnly' }
            [pscustomobject]@{ DisplayName = 'No ID' }
        )
        $map = Get-LabelPathMap -Labels $labels
        $map.Count | Should -Be 1
        $map['12121212-0000-0000-0000-000000000001'].Path | Should -BeExactly 'NameOnly'
    }

    It 'returns an empty map for no labels' {
        (Get-LabelPathMap -Labels @()).Count | Should -Be 0
    }
}

Describe 'Get-LabelReference' {

    BeforeAll {
        $script:refMap = Get-LabelPathMap -Labels $script:sampleLabels
        $script:tenantId = '22222222-2222-2222-2222-222222222222'
    }

    It 'returns the path and GUID for a known label' {
        Get-LabelReference -Map $script:refMap -Id '11111111-1111-1111-1111-000000000003' |
            Should -BeExactly 'Confidential/All Employees (11111111-1111-1111-1111-000000000003)'
    }

    It 'reports direct encryption when the GUID is the tenant ID' {
        Get-LabelReference -Map $script:refMap -Id $script:tenantId -TenantId $script:tenantId |
            Should -BeExactly 'Direct encryption, no label (22222222-2222-2222-2222-222222222222)'
    }

    It 'reports an unknown label for any other GUID' {
        Get-LabelReference -Map $script:refMap -Id '33333333-3333-3333-3333-333333333333' -TenantId $script:tenantId |
            Should -BeExactly 'Unknown label (33333333-3333-3333-3333-333333333333)'
    }

    It 'returns an empty string for an empty ID' {
        Get-LabelReference -Map $script:refMap -Id '' | Should -BeExactly ''
    }
}

Describe 'Get-PropertyValue' {

    It 'reads a property that exists' {
        Get-PropertyValue -InputObject ([pscustomobject]@{ Mode = 'Enable' }) -Name 'Mode' | Should -BeExactly 'Enable'
    }

    It 'returns the default for a missing property under strict mode' {
        Set-StrictMode -Version 2.0
        Get-PropertyValue -InputObject ([pscustomobject]@{ Mode = 'Enable' }) -Name 'Missing' -Default 'none' | Should -BeExactly 'none'
    }

    It 'reads dictionaries and dotted paths' {
        $value = [pscustomobject]@{ Settings = @{ mandatory = 'true' } }
        Get-PropertyValue -InputObject $value -Name 'Settings.mandatory' | Should -BeExactly 'true'
        Get-PropertyValue -InputObject $value -Name 'Settings.missing' | Should -BeNullOrEmpty
    }

    It 'returns the default for a null object' {
        Get-PropertyValue -InputObject $null -Name 'Anything' -Default 0 | Should -Be 0
    }
}

Describe 'ConvertTo-FlatObject' {

    It 'joins lists of simple values' {
        $flat = ConvertTo-FlatObject -InputObject ([pscustomobject]@{ Locations = @('All', 'contoso.sharepoint.com') })
        $flat.Locations | Should -BeExactly 'All; contoso.sharepoint.com'
    }

    It 'turns nested objects into compact JSON' {
        $flat = ConvertTo-FlatObject -InputObject ([pscustomobject]@{ Rights = @([pscustomobject]@{ Identity = 'hr@contoso.com'; Rights = 'VIEW' }) })
        $flat.Rights | Should -Match '"Identity":"hr@contoso.com"'
    }

    It 'writes dates as ISO 8601' {
        $flat = ConvertTo-FlatObject -InputObject ([pscustomobject]@{ When = [DateTime]::new(2026, 1, 2, 3, 4, 5, [DateTimeKind]::Utc) })
        $flat.When | Should -BeExactly '2026-01-02T03:04:05.0000000Z'
    }

    It 'flattens a dictionary' {
        $flat = ConvertTo-FlatObject -InputObject @{ Name = 'Policy'; Labels = @('a', 'b') }
        $flat.Labels | Should -BeExactly 'a; b'
    }
}

Describe 'Save-Csv, Save-Json, Save-Text' {

    It 'writes a CSV with the union of all columns and returns the row count' {
        $path = Join-Path -Path $TestDrive -ChildPath 'nested/rows.csv'
        $rows = @([pscustomobject]@{ A = 1 }, [pscustomobject]@{ A = 2; B = 'x' })
        Save-Csv -InputObject $rows -Path $path | Should -Be 2
        $back = @(Import-Csv -LiteralPath $path)
        $back.Count | Should -Be 2
        ($back[0].PSObject.Properties.Name -join ',') | Should -BeExactly 'A,B'
        $back[1].B | Should -BeExactly 'x'
    }

    It 'writes a header-only CSV when there are no rows and columns are given' {
        $path = Join-Path -Path $TestDrive -ChildPath 'empty.csv'
        Save-Csv -InputObject @() -Path $path -Columns 'Name', 'Mode' | Should -Be 0
        ([System.IO.File]::ReadAllText($path)).Trim() | Should -BeExactly '"Name","Mode"'
    }

    It 'puts -Columns first and keeps columns that are not in the list' {
        $path = Join-Path -Path $TestDrive -ChildPath 'ordered.csv'
        Save-Csv -InputObject @([pscustomobject]@{ B = 2; Extra = 'e'; A = 1 }) -Path $path -Columns 'A', 'B' | Should -Be 1
        (@(Import-Csv -LiteralPath $path)[0].PSObject.Properties.Name -join ',') | Should -BeExactly 'A,B,Extra'
    }

    It 'writes an empty file when there are no rows and no columns' {
        $path = Join-Path -Path $TestDrive -ChildPath 'empty2.csv'
        Save-Csv -InputObject @() -Path $path | Should -Be 0
        Test-Path -LiteralPath $path | Should -BeTrue
    }

    It 'writes a one-item list as a JSON array' {
        $path = Join-Path -Path $TestDrive -ChildPath 'one.json'
        Save-Json -InputObject @([pscustomobject]@{ Name = 'Only' }) -Path $path
        $text = [System.IO.File]::ReadAllText($path).Trim()
        $text.StartsWith('[') | Should -BeTrue
        @($text | ConvertFrom-Json).Count | Should -Be 1
    }

    It 'writes an empty list as []' {
        $path = Join-Path -Path $TestDrive -ChildPath 'none.json'
        Save-Json -InputObject @() -Path $path
        [System.IO.File]::ReadAllText($path).Trim() | Should -BeExactly '[]'
    }

    It 'keeps nesting to depth 20' {
        $deep = [pscustomobject]@{ Level = 0 }
        for ($i = 1; $i -le 15; $i++) { $deep = [pscustomobject]@{ Level = $i; Child = $deep } }
        $path = Join-Path -Path $TestDrive -ChildPath 'deep.json'
        Save-Json -InputObject $deep -Path $path
        $back = [System.IO.File]::ReadAllText($path) | ConvertFrom-Json
        $node = $back
        for ($i = 15; $i -ge 1; $i--) { $node = $node.Child }
        $node.Level | Should -Be 0
    }

    It 'writes text lines' {
        $path = Join-Path -Path $TestDrive -ChildPath 'rule.txt'
        Save-Text -InputObject @('line one', 'line two') -Path $path | Should -Be 2
        @(Get-Content -LiteralPath $path).Count | Should -Be 2
    }
}

Describe 'Section status' {

    BeforeEach {
        $script:runFolder = Join-Path -Path $TestDrive -ChildPath ('run_' + [guid]::NewGuid().ToString('N'))
        New-RunFolder -ExistingPath $script:runFolder | Out-Null
    }

    It 'works out Success, Partial, and Failed from the data points' {
        Get-SectionResult -DataPoints @([pscustomobject]@{ Result = 'Success' }) | Should -BeExactly 'Success'
        Get-SectionResult -DataPoints @([pscustomobject]@{ Result = 'Success' }, [pscustomobject]@{ Result = 'Failed' }) | Should -BeExactly 'Partial'
        Get-SectionResult -DataPoints @([pscustomobject]@{ Result = 'Failed' }) | Should -BeExactly 'Failed'
        Get-SectionResult -DataPoints @() | Should -BeExactly 'Failed'
    }

    It 'writes the contract fields with UTC ISO 8601 times and reads them back' {
        $status = New-SectionStatus -Section 'Purview' -OutputPath $script:runFolder
        Invoke-DataPoint -Name 'One' -OutFile (Join-Path -Path $script:runFolder -ChildPath 'raw/Purview/One.csv') -Status $status -ScriptBlock { [pscustomobject]@{ A = 1 } }
        Write-SectionStatus -Status $status -Final

        $back = Read-SectionStatus -OutputPath $script:runFolder -Section 'Purview'
        $back.Section | Should -BeExactly 'Purview'
        $back.Result | Should -BeExactly 'Success'
        (Get-UtcTimestamp -Value $back.StartTimeUtc) | Should -Match '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d+Z$'
        (Get-UtcTimestamp -Value $back.EndTimeUtc) | Should -Match 'Z$'
        @($back.DataPoints).Count | Should -Be 1
        $point = @($back.DataPoints)[0]
        $point.Name | Should -BeExactly 'One'
        $point.Result | Should -BeExactly 'Success'
        $point.RowCount | Should -Be 1
        $point.OutputFile | Should -Match 'raw[\\/]Purview[\\/]One\.csv$'
        $point.PSObject.Properties.Name | Should -Contain 'Error'
    }

    It 'saves progress as Running after each data point' {
        $status = New-SectionStatus -Section 'Licensing' -OutputPath $script:runFolder
        Invoke-DataPoint -Name 'One' -OutFile (Join-Path -Path $script:runFolder -ChildPath 'raw/Licensing/One.csv') -Status $status -ScriptBlock { 1 }
        (Read-SectionStatus -OutputPath $script:runFolder -Section 'Licensing').Result | Should -BeExactly 'Running'
    }

    It 'lets an override set TimedOut on a status read back from disk' {
        $status = New-SectionStatus -Section 'SharePoint' -OutputPath $script:runFolder
        Write-SectionStatus -Status $status
        $back = Read-SectionStatus -OutputPath $script:runFolder -Section 'SharePoint'
        Write-SectionStatus -Status $back -OutputPath $script:runFolder -Final -Result TimedOut -ErrorMessage 'Stopped'
        $again = Read-SectionStatus -OutputPath $script:runFolder -Section 'SharePoint'
        $again.Result | Should -BeExactly 'TimedOut'
        $again.Error | Should -BeExactly 'Stopped'
    }

    It 'records an error when a section has no data points' {
        $status = New-SectionStatus -Section 'Purview' -OutputPath $script:runFolder
        Write-SectionStatus -Status $status -Final
        $back = Read-SectionStatus -OutputPath $script:runFolder -Section 'Purview'
        $back.Result | Should -BeExactly 'Failed'
        $back.Error | Should -Not -BeNullOrEmpty
    }

    It 'ignores a status file older than -NotBeforeUtc' {
        $status = New-SectionStatus -Section 'Purview' -OutputPath $script:runFolder
        Write-SectionStatus -Status $status -Final -Result Success
        Read-SectionStatus -OutputPath $script:runFolder -Section 'Purview' -NotBeforeUtc ([DateTime]::UtcNow.AddMinutes(5)) | Should -BeNullOrEmpty
        Read-SectionStatus -OutputPath $script:runFolder -Section 'Purview' -NotBeforeUtc ([DateTime]::UtcNow.AddMinutes(-5)) | Should -Not -BeNullOrEmpty
    }

    It 'returns null for a missing or unreadable status file' {
        Read-SectionStatus -OutputPath $script:runFolder -Section 'ActivityExplorer' | Should -BeNullOrEmpty
        [System.IO.File]::WriteAllText((Get-SectionStatusPath -OutputPath $script:runFolder -Section 'ContentExplorer'), '{ not json')
        Read-SectionStatus -OutputPath $script:runFolder -Section 'ContentExplorer' -WarningAction SilentlyContinue | Should -BeNullOrEmpty
    }
}

Describe 'Invoke-DataPoint' {

    BeforeEach {
        $script:dpFolder = Join-Path -Path $TestDrive -ChildPath ('dp_' + [guid]::NewGuid().ToString('N'))
        New-RunFolder -ExistingPath $script:dpFolder | Out-Null
        $script:dpStatus = New-SectionStatus -Section 'Purview' -OutputPath $script:dpFolder
        $script:dpRaw = Join-Path -Path $script:dpFolder -ChildPath 'raw/Purview'
    }

    It 'never throws when the read fails, and records the cmdlet and the error' {
        {
            Invoke-DataPoint -Name 'Broken' -OutFile (Join-Path -Path $script:dpRaw -ChildPath 'Broken.csv') -Status $script:dpStatus -WarningAction SilentlyContinue -ScriptBlock {
                Get-Item -LiteralPath (Join-Path -Path $TestDrive -ChildPath 'does-not-exist') -ErrorAction Stop
            }
        } | Should -Not -Throw
        $point = $script:dpStatus.DataPoints[0]
        $point.Result | Should -BeExactly 'Failed'
        $point.Cmdlet | Should -BeExactly 'Get-Item'
        $point.Error | Should -Not -BeNullOrEmpty
    }

    It 'warns with the data point name, cmdlet, and message' {
        $warnings = $null
        Invoke-DataPoint -Name 'Broken' -OutFile (Join-Path -Path $script:dpRaw -ChildPath 'Broken.csv') -Status $script:dpStatus -WarningVariable warnings -WarningAction SilentlyContinue -ScriptBlock {
            Get-Item -LiteralPath (Join-Path -Path $TestDrive -ChildPath 'does-not-exist') -ErrorAction Stop
        }
        ($warnings | Out-String) | Should -Match 'Broken failed\. Get-Item:'
    }

    It 'keeps going after a failure' {
        Invoke-DataPoint -Name 'First' -OutFile (Join-Path -Path $script:dpRaw -ChildPath 'First.csv') -Status $script:dpStatus -WarningAction SilentlyContinue -ScriptBlock { throw 'boom' }
        Invoke-DataPoint -Name 'Second' -OutFile (Join-Path -Path $script:dpRaw -ChildPath 'Second.csv') -Status $script:dpStatus -ScriptBlock { [pscustomobject]@{ A = 1 } }
        @($script:dpStatus.DataPoints | ForEach-Object { $_.Result }) -join ',' | Should -BeExactly 'Failed,Success'
        Get-SectionResult -DataPoints $script:dpStatus.DataPoints | Should -BeExactly 'Partial'
    }

    It 'saves raw JSON next to the CSV with -Raw' {
        Invoke-DataPoint -Name 'Labels' -OutFile (Join-Path -Path $script:dpRaw -ChildPath 'Labels.csv') -Status $script:dpStatus -Raw -ScriptBlock {
            [pscustomobject]@{ Name = 'Confidential'; Settings = @([pscustomobject]@{ Key = 'color'; Value = '#FF0000' }) }
        }
        Test-Path -LiteralPath (Join-Path -Path $script:dpRaw -ChildPath 'Labels_Full.json') | Should -BeTrue
        $raw = [System.IO.File]::ReadAllText((Join-Path -Path $script:dpRaw -ChildPath 'Labels_Full.json')) | ConvertFrom-Json
        @($raw)[0].Settings[0].Key | Should -BeExactly 'color'
        $script:dpStatus.DataPoints[0].RawOutputFile | Should -Match 'Labels_Full\.json$'
    }

    It 'saves JSON and text by extension' {
        Invoke-DataPoint -Name 'Raw' -OutFile (Join-Path -Path $script:dpRaw -ChildPath 'X.json') -Status $script:dpStatus -ScriptBlock { [pscustomobject]@{ A = 1 } }
        Invoke-DataPoint -Name 'Text' -OutFile (Join-Path -Path $script:dpRaw -ChildPath 'X.txt') -Status $script:dpStatus -ScriptBlock { 'line one'; 'line two' }
        ([System.IO.File]::ReadAllText((Join-Path -Path $script:dpRaw -ChildPath 'X.json'))).Trim().StartsWith('[') | Should -BeTrue
        $script:dpStatus.DataPoints[1].RowCount | Should -Be 2
    }

    It 'returns the data with -PassThru and nothing without it' {
        $out = Invoke-DataPoint -Name 'Pass' -OutFile (Join-Path -Path $script:dpRaw -ChildPath 'Pass.csv') -Status $script:dpStatus -PassThru -ScriptBlock { 1; 2; 3 }
        @($out).Count | Should -Be 3
        $none = Invoke-DataPoint -Name 'Quiet' -OutFile (Join-Path -Path $script:dpRaw -ChildPath 'Quiet.csv') -Status $script:dpStatus -ScriptBlock { 1 }
        $none | Should -BeNullOrEmpty
    }

    It 'counts zero rows for an empty result and drops nulls' {
        Invoke-DataPoint -Name 'Empty' -OutFile (Join-Path -Path $script:dpRaw -ChildPath 'Empty.csv') -Status $script:dpStatus -Columns 'Name' -ScriptBlock { $null }
        $script:dpStatus.DataPoints[0].Result | Should -BeExactly 'Success'
        $script:dpStatus.DataPoints[0].RowCount | Should -Be 0
    }

    It 'runs without a status record' {
        { Invoke-DataPoint -Name 'NoStatus' -OutFile (Join-Path -Path $script:dpRaw -ChildPath 'NoStatus.csv') -ScriptBlock { 1 } } | Should -Not -Throw
    }
}

Describe 'New-RunFolder' {

    It 'creates tenant_yyyyMMdd-HHmm with the standard layout' {
        $root = Join-Path -Path $TestDrive -ChildPath 'out'
        $when = [DateTime]::new(2026, 3, 4, 5, 6, 0)
        $folder = New-RunFolder -OutputRoot $root -TenantName 'contoso' -Now $when
        Split-Path -Path $folder -Leaf | Should -BeExactly 'contoso_20260304-0506'
        foreach ($name in @('status', 'logs', 'Imports', 'raw/Licensing', 'raw/Purview', 'raw/SharePoint', 'raw/ContentExplorer', 'raw/ActivityExplorer')) {
            Test-Path -LiteralPath (Join-Path -Path $folder -ChildPath $name) -PathType Container | Should -BeTrue
        }
    }

    It 'adds a suffix when the folder already exists' {
        $root = Join-Path -Path $TestDrive -ChildPath 'out2'
        $when = [DateTime]::new(2026, 3, 4, 5, 6, 0)
        $first = New-RunFolder -OutputRoot $root -TenantName 'contoso' -Now $when
        $second = New-RunFolder -OutputRoot $root -TenantName 'contoso' -Now $when
        $second | Should -Not -Be $first
        Split-Path -Path $second -Leaf | Should -BeExactly 'contoso_20260304-0506_2'
    }
}

Describe 'Write-RerunHint' {

    It 'tells the operator to close windows, open a fresh one, and rerun the section with -ResumeFolder and -BrowserAuth' {
        $output = Write-RerunHint -Section 'Purview' -RunFolder 'C:\Output\contoso_20260101-0900' -Reason 'Sign-in failed' -TenantName 'contoso' -AdminUpn 'admin@contoso.com' -WarningAction SilentlyContinue 6>&1 | Out-String
        $output | Should -Match 'Close all PowerShell windows and any browser sign-in tabs'
        $output | Should -Match 'Open a new Windows PowerShell 5\.1 window'
        $output | Should -Match '-Section Purview -ResumeFolder "C:\\Output\\contoso_20260101-0900"'
        $output | Should -Match '-BrowserAuth'
    }
}

Describe 'Timestamps' {

    It 'formats now as UTC ISO 8601' {
        Get-UtcTimestamp | Should -Match '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{7}Z$'
    }

    It 'accepts both strings and DateTime values' {
        $text = '2026-01-02T03:04:05.0000000Z'
        Get-UtcTimestamp -Value $text | Should -BeExactly $text
        Get-UtcTimestamp -Value ([DateTime]::new(2026, 1, 2, 3, 4, 5, [DateTimeKind]::Utc)) | Should -BeExactly $text
    }
}
