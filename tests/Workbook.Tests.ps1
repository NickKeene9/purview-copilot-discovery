#Requires -Version 5.1
<#
.SYNOPSIS
    Tests for lib\Workbook.psm1 (Findings.xlsx). No tenant connection.

.DESCRIPTION
    The sheet data tests need no module. The file tests use the ImportExcel module when it is
    installed and are skipped when it is not, since Findings.xlsx is optional for a run.
#>

BeforeDiscovery {
    $script:HaveImportExcel = @(Get-Module -ListAvailable -Name 'ImportExcel').Count -gt 0
}

BeforeAll {
    $script:RepoRoot = Split-Path -Path $PSScriptRoot -Parent
    Import-Module -Name (Join-Path -Path $script:RepoRoot -ChildPath 'lib/Common.psm1') -Force
    Import-Module -Name (Join-Path -Path $script:RepoRoot -ChildPath 'lib/Findings.psm1') -Force
    Import-Module -Name (Join-Path -Path $script:RepoRoot -ChildPath 'lib/Workbook.psm1') -Force
    Import-Module -Name (Join-Path -Path $PSScriptRoot -ChildPath 'helpers/Guardrails.psm1') -Force
    $script:Contoso = Join-Path -Path $PSScriptRoot -ChildPath 'fixtures/contoso'
    $script:Results = @(Get-FindingResult -RunFolder $script:Contoso)
    $script:Data = Get-FindingWorkbookData -Results $script:Results -TenantName 'contoso' -Version '0.0.0-test' -GeneratedUtc '2026-12-01T00:00:00Z'
}

Describe 'Workbook data' {
    It 'has the five sheets in order' {
        @($script:Data.Keys) | Should -Be @('Summary', 'Findings', 'Evidence', 'Passed', 'Not checked')
    }

    It 'has the Findings columns in order, with Command and Rule ID at the far right' {
        Get-WorkbookColumn -Sheet 'Findings' | Should -Be @('#', 'Severity', 'Area', 'Finding', 'What we found', 'Why it matters', 'Fix', 'Effort', 'Owner', 'Status', 'Notes', 'Command', 'Rule ID')
        @($script:Data['Findings'][0].Keys) | Should -Be @(Get-WorkbookColumn -Sheet 'Findings')
        Get-WorkbookColumn -Sheet 'Evidence' | Should -Be @('Rule ID', 'Finding', 'Item', 'Detail')
        Get-WorkbookColumn -Sheet 'Passed' | Should -Be @('Rule ID', 'Area', 'Check', 'Result')
    }

    It 'lists issues only, sorted by severity, then area, then rule ID, each Open with no owner' {
        $rows = @($script:Data['Findings'])
        $rows.Count | Should -Be @($script:Results | Where-Object { $_.Status -eq 'Fired' }).Count
        $keys = @($rows | ForEach-Object { '{0}|{1}|{2}' -f (Get-SeverityRank -Severity $_['Severity']), $_['Area'], $_['Rule ID'] })
        $sorted = New-Object System.Collections.Generic.List[string]
        foreach ($key in $keys) { $sorted.Add($key) }
        $sorted.Sort([System.StringComparer]::Ordinal)
        $keys | Should -Be @($sorted)
        @($rows | ForEach-Object { $_['#'] }) | Should -Be @(1..$rows.Count)
        @($rows | Where-Object { $_['Status'] -ne 'Open' -or $_['Owner'] -ne '' }).Count | Should -Be 0
        (@($rows | Where-Object { $_['Rule ID'] -eq 'SPO-001' })[0])['Command'] | Should -BeExactly (@($script:Results | Where-Object { $_.Id -eq 'SPO-001' })[0]).Command
        (@($rows | Where-Object { $_['Rule ID'] -eq 'SPO-001' })[0])['Command'] | Should -Not -BeNullOrEmpty
    }

    It 'puts every evidence item on the Evidence sheet, past the inline cap' {
        $lbl001 = @($script:Data['Evidence'] | Where-Object { $_['Rule ID'] -eq 'LBL-001' })
        $lbl001.Count | Should -Be 11
        $lbl001[0]['Finding'] | Should -Be 'Too many labels or sub-labels published'
    }

    It 'lists passed checks with their pass text, and not-checked ones with the reason' {
        $passed = @($script:Data['Passed'] | Where-Object { $_['Rule ID'] -eq 'AUD-001' })[0]
        $passed['Result'] | Should -Be 'Unified audit log ingestion is on.'
        $script:Data['Not checked'][0]['Check'] | Should -Be 'Every check ran.'
        $empty = Get-FindingWorkbookData -Results @(Get-FindingResult -RunFolder (Join-Path -Path $TestDrive -ChildPath 'missing')) -TenantName 'contoso' -GeneratedUtc 'now'
        @($empty['Findings']).Count | Should -Be 0
        $empty['Evidence'][0]['Finding'] | Should -Be 'No issues were found.'
        (@($empty['Not checked'] | Where-Object { $_['Rule ID'] -eq 'SPO-001' })[0])['Status'] | Should -Be 'Not checked'
    }

    It 'has the summary counts and the status legend in plain words' {
        $summary = @{}
        foreach ($row in $script:Data['Summary']) { if ($row['Item']) { $summary[$row['Item']] = $row['Value'] } }
        $summary['Tenant'] | Should -Be 'contoso'
        $summary['Issues'] | Should -Be ([string]@($script:Data['Findings']).Count)
        $summary['  High'] | Should -Be '11'
        $summary['  SharePoint'] | Should -Not -BeNullOrEmpty
        foreach ($status in @('Issue', 'Pass', 'Not licensed', 'Not checked')) { $summary.ContainsKey('  ' + $status) | Should -BeTrue -Because $status }
    }
}

Describe 'Workbook without ImportExcel' {
    It 'skips the workbook with the install command, and writes nothing' {
        Mock -ModuleName 'Workbook' -CommandName 'Test-ImportExcelAvailable' -MockWith { $false }
        $run = Join-Path -Path $TestDrive -ChildPath 'no-module'
        New-Item -ItemType Directory -Path $run -Force | Out-Null
        $result = Export-FindingWorkbook -RunFolder $run -Results $script:Results -TenantName 'contoso' -Version '0.0.0-test'
        $result.Result | Should -Be 'Skipped'
        $result.Detail | Should -BeLike '*Install-Module ImportExcel -Scope CurrentUser*-ReportOnly*'
        Test-Path -LiteralPath (Join-Path -Path $run -ChildPath 'Findings.xlsx') | Should -BeFalse
    }
}

Describe 'Findings.xlsx file' -Skip:(-not $script:HaveImportExcel) {
    BeforeAll {
        $script:Run = Join-Path -Path $TestDrive -ChildPath 'xlsx-run'
        New-Item -ItemType Directory -Path $script:Run -Force | Out-Null
        # A tenant value that starts with '=' must stay text, never a formula.
        $hostile = @($script:Results | ForEach-Object { $_ })
        $copy = $hostile[0].PSObject.Copy()
        $copy.Status = 'Fired'
        $copy.Found = '=HYPERLINK("https://example.invalid","x")'
        $hostile[0] = $copy
        $script:Written = Export-FindingWorkbook -RunFolder $script:Run -Results $hostile -TenantName 'contoso' -Version '0.0.0-test' -GeneratedUtc '2026-12-01T00:00:00Z'
        $script:Path = Join-Path -Path $script:Run -ChildPath 'Findings.xlsx'
        $saved = $WarningPreference
        $WarningPreference = 'SilentlyContinue'
        Import-Module -Name 'ImportExcel' -WarningAction SilentlyContinue
        $WarningPreference = $saved
        $script:Package = New-Object -TypeName OfficeOpenXml.ExcelPackage -ArgumentList (New-Object -TypeName System.IO.FileInfo -ArgumentList $script:Path)
        $script:Sheet = $script:Package.Workbook.Worksheets['Findings']
    }

    AfterAll {
        if ($null -ne $script:Package) { $script:Package.Dispose() }
    }

    It 'writes Findings.xlsx with the five sheets in order' {
        $script:Written.Result | Should -Be 'Success'
        @($script:Package.Workbook.Worksheets | ForEach-Object { $_.Name }) | Should -Be @('Summary', 'Findings', 'Evidence', 'Passed', 'Not checked')
    }

    It 'formats the header: bold, filled, frozen, with an AutoFilter' {
        $script:Sheet.Cells[1, 1].Style.Font.Bold | Should -BeTrue
        $script:Sheet.Cells[1, 1].Style.Fill.PatternType | Should -Be ([OfficeOpenXml.Style.ExcelFillStyle]::Solid)
        $script:Sheet.WorksheetXml.OuterXml | Should -BeLike '*state="frozen"*'
        $script:Sheet.AutoFilterAddress | Should -Not -BeNullOrEmpty
        $script:Sheet.Cells[1, 13].Value | Should -Be 'Rule ID'
        $script:Sheet.Column(5).Width | Should -Be 44
        $script:Sheet.Cells[2, 5].Style.WrapText | Should -BeTrue
    }

    It 'colors severity cells and offers the tracking status as a dropdown' {
        $high = @(2..($script:Sheet.Dimension.End.Row) | Where-Object { $script:Sheet.Cells[$_, 2].Value -eq 'High' })[0]
        $script:Sheet.Cells[$high, 2].Style.Fill.BackgroundColor.Rgb | Should -Be 'FFF4CCCC'
        $validation = @($script:Sheet.DataValidations)[0]
        @($validation.Formula.Values) | Should -Be @('Open', 'In progress', 'Done', 'Accepted risk')
    }

    It 'prints landscape, one page wide, with the header on every page' {
        $print = $script:Sheet.PrinterSettings
        $print.Orientation | Should -Be ([OfficeOpenXml.eOrientation]::Landscape)
        $print.FitToPage | Should -BeTrue
        $print.FitToWidth | Should -Be 1
        $print.RepeatRows.Address | Should -BeLike '*1:*1'
    }

    It 'writes tenant text that starts with = as text, never a formula' {
        $cell = @(2..($script:Sheet.Dimension.End.Row) | Where-Object { [string]$script:Sheet.Cells[$_, 5].Value -like '=HYPERLINK*' })
        $cell.Count | Should -Be 1
        $script:Sheet.Cells[$cell[0], 5].Formula | Should -BeNullOrEmpty
        $script:Sheet.Cells[$cell[0], 5].Hyperlink | Should -BeNullOrEmpty
    }
}
