#Requires -Version 5.1
<#
.SYNOPSIS
    Builds Findings.xlsx from the findings results. Local files only.

.DESCRIPTION
    Findings.xlsx is the remediation tracker: one sheet each for the summary, the issues,
    the full evidence, the checks that passed, and the checks that did not run.

    It needs the ImportExcel module, and uses the EPPlus library that ships inside it. There
    is no Excel install and no COM. When ImportExcel is not installed the workbook is skipped
    with one plain message: Findings.csv, Findings.md, and findings\<RuleId>.csv still hold
    every result.

    Every cell is written as a plain value through EPPlus. Nothing is ever written as a
    formula or a hyperlink, so tenant text that starts with '=' (a site title, a label name)
    stays text when the workbook is opened.

    Requires lib\Common.psm1 and lib\Findings.psm1.

    Sheets, in order:
      Summary      tenant, date, version, issues by severity and by area, status legend
      Findings     issues only, sorted by severity, then area, then rule ID, with Owner,
                   Status (a dropdown), and Notes for tracking
      Evidence     every evidence item of every issue
      Passed       checks that ran and found no issue
      Not checked  checks that were not licensed or could not run, with the reason
#>

Set-StrictMode -Version 2.0

$script:SeverityFill = @{
    High   = 'FFF4CCCC'
    Medium = 'FFFCE4CC'
    Low    = 'FFFFF5CC'
    Info   = 'FFE7E6E6'
}
$script:HeaderFill = 'FF1F3864'
$script:HeaderFont = 'FFFFFFFF'
$script:TextColor = 'FF1A1A1A'
$script:TrackingStatus = @('Open', 'In progress', 'Done', 'Accepted risk')
$script:StatusLegend = [ordered]@{
    'Issue'        = 'The check ran and found something to fix. Listed on the Findings sheet.'
    'Pass'         = 'The check ran and found nothing to fix. Listed on the Passed sheet.'
    'Not licensed' = 'The tenant has no license for this feature, so there was nothing to check. The reason names the license.'
    'Not checked'  = 'The data could not be read, so the check did not run. Rerun the section named in the reason.'
}

# Sheet layouts: column name, width, and whether the column wraps.
$script:SheetLayout = [ordered]@{
    'Summary'     = @(
        @{ Name = 'Item'; Width = 28; Wrap = $false }
        @{ Name = 'Value'; Width = 90; Wrap = $true }
    )
    'Findings'    = @(
        @{ Name = '#'; Width = 5; Wrap = $false }
        @{ Name = 'Severity'; Width = 10; Wrap = $false }
        @{ Name = 'Area'; Width = 12; Wrap = $false }
        @{ Name = 'Finding'; Width = 32; Wrap = $true }
        @{ Name = 'What we found'; Width = 44; Wrap = $true }
        @{ Name = 'Why it matters'; Width = 44; Wrap = $true }
        @{ Name = 'Fix'; Width = 44; Wrap = $true }
        @{ Name = 'Effort'; Width = 10; Wrap = $false }
        @{ Name = 'Owner'; Width = 18; Wrap = $true }
        @{ Name = 'Status'; Width = 14; Wrap = $false }
        @{ Name = 'Notes'; Width = 36; Wrap = $true }
        @{ Name = 'Command'; Width = 40; Wrap = $true }
        @{ Name = 'Rule ID'; Width = 10; Wrap = $false }
    )
    'Evidence'    = @(
        @{ Name = 'Rule ID'; Width = 10; Wrap = $false }
        @{ Name = 'Finding'; Width = 32; Wrap = $true }
        @{ Name = 'Item'; Width = 50; Wrap = $true }
        @{ Name = 'Detail'; Width = 80; Wrap = $true }
    )
    'Passed'      = @(
        @{ Name = 'Rule ID'; Width = 10; Wrap = $false }
        @{ Name = 'Area'; Width = 12; Wrap = $false }
        @{ Name = 'Check'; Width = 44; Wrap = $true }
        @{ Name = 'Result'; Width = 80; Wrap = $true }
    )
    'Not checked' = @(
        @{ Name = 'Rule ID'; Width = 10; Wrap = $false }
        @{ Name = 'Area'; Width = 12; Wrap = $false }
        @{ Name = 'Check'; Width = 44; Wrap = $true }
        @{ Name = 'Status'; Width = 14; Wrap = $false }
        @{ Name = 'Reason'; Width = 90; Wrap = $true }
    )
}

function Get-WorkbookColumn {
    <#
    .SYNOPSIS
        Returns the column names of one Findings.xlsx sheet, in order.
    .PARAMETER Sheet
        Sheet name: Summary, Findings, Evidence, Passed, or Not checked.
    .EXAMPLE
        Get-WorkbookColumn -Sheet 'Findings'
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory = $true)][string]$Sheet
    )
    if (-not $script:SheetLayout.Contains($Sheet)) { throw ('Unknown sheet: {0}' -f $Sheet) }
    [string[]]@($script:SheetLayout[$Sheet] | ForEach-Object { $_.Name })
}

function Get-FindingWorkbookData {
    <#
    .SYNOPSIS
        Builds the rows of every Findings.xlsx sheet from the findings results. No module needed.
    .DESCRIPTION
        Returns an ordered dictionary of sheet name to rows. Each row is an ordered
        dictionary keyed by the sheet's column names. A sheet with nothing to list gets one
        row that says so, so no sheet is ever blank.
    .PARAMETER Results
        Output of Get-FindingResult or Export-FindingReport (lib\Findings.psm1).
    .PARAMETER TenantName
        Tenant name.
    .PARAMETER Version
        Tool version.
    .PARAMETER GeneratedUtc
        Timestamp text.
    .EXAMPLE
        $data = Get-FindingWorkbookData -Results $results -TenantName contoso -Version 0.2.0 -GeneratedUtc (Get-UtcTimestamp)
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param(
        [AllowNull()][AllowEmptyCollection()][object[]]$Results,
        [Parameter(Mandatory = $true)][string]$TenantName,
        [AllowEmptyString()][string]$Version = '',
        [Parameter(Mandatory = $true)][string]$GeneratedUtc
    )
    $all = @($Results | Where-Object { $null -ne $_ })
    $counts = Get-FindingCount -Results $all
    $issues = @(Get-IssueOrder -Results $all)

    # Summary rows as (Item, Value) pairs; '' and '' is a blank spacer row.
    $pairs = New-Object System.Collections.Generic.List[object]
    $pairs.Add(@('Tenant', $TenantName))
    $pairs.Add(@('Generated (UTC)', $GeneratedUtc))
    $pairs.Add(@('Tool version', ('purview-copilot-discovery {0}' -f $Version)))
    $pairs.Add(@('Read-only', 'Nothing was changed in the tenant. This workbook contains client data.'))
    $pairs.Add(@('', ''))
    $pairs.Add(@('Issues', $counts.Issues))
    foreach ($severity in @($counts.BySeverity.Keys)) { $pairs.Add(@(('  {0}' -f $severity), $counts.BySeverity[$severity])) }
    $pairs.Add(@('Passed', $counts.Passed))
    $pairs.Add(@('Not licensed', $counts.NotLicensed))
    $pairs.Add(@('Not checked', $counts.NotChecked))
    $pairs.Add(@('', ''))
    $pairs.Add(@('Issues by area', ''))
    foreach ($area in @($counts.ByArea.Keys)) { $pairs.Add(@(('  {0}' -f $area), $counts.ByArea[$area])) }
    $pairs.Add(@('', ''))
    $pairs.Add(@('Status legend', ''))
    foreach ($status in @($script:StatusLegend.Keys)) { $pairs.Add(@(('  {0}' -f $status), $script:StatusLegend[$status])) }
    $summary = New-Object System.Collections.Generic.List[object]
    foreach ($pair in $pairs) { $summary.Add([ordered]@{ 'Item' = [string]$pair[0]; 'Value' = [string]$pair[1] }) }

    $findings = New-Object System.Collections.Generic.List[object]
    $number = 0
    foreach ($issue in $issues) {
        $number++
        $findings.Add([ordered]@{
                '#'              = $number
                'Severity'       = [string]$issue.Severity
                'Area'           = [string]$issue.Area
                'Finding'        = [string]$issue.Title
                'What we found'  = [string]$issue.Found
                'Why it matters' = [string]$issue.Impact
                'Fix'            = [string]$issue.Fix
                'Effort'         = [string]$issue.Effort
                'Owner'          = ''
                'Status'         = 'Open'
                'Notes'          = ''
                'Command'        = [string]$issue.Command
                'Rule ID'        = [string]$issue.Id
            })
    }

    $evidence = New-Object System.Collections.Generic.List[object]
    foreach ($row in @(ConvertTo-FindingEvidenceRow -Results $all)) {
        $evidence.Add([ordered]@{ 'Rule ID' = [string]$row.RuleId; 'Finding' = [string]$row.Finding; 'Item' = [string]$row.Item; 'Detail' = [string]$row.Detail })
    }
    if ($evidence.Count -eq 0) { $evidence.Add([ordered]@{ 'Rule ID' = ''; 'Finding' = 'No issues were found.'; 'Item' = ''; 'Detail' = '' }) }

    $passed = New-Object System.Collections.Generic.List[object]
    foreach ($item in @($all | Where-Object { $_.Status -eq 'NotFired' } | Sort-Object -Property Id)) {
        $text = [string]$item.Pass
        if (-not $text) { $text = [string]$item.Detail }
        $passed.Add([ordered]@{ 'Rule ID' = [string]$item.Id; 'Area' = [string]$item.Area; 'Check' = [string]$item.Title; 'Result' = $text })
    }
    if ($passed.Count -eq 0) { $passed.Add([ordered]@{ 'Rule ID' = ''; 'Area' = ''; 'Check' = 'No check passed.'; 'Result' = '' }) }

    $skipped = New-Object System.Collections.Generic.List[object]
    foreach ($item in @($all | Where-Object { @('NotLicensed', 'NotEvaluated', 'Error') -contains $_.Status } | Sort-Object -Property Id)) {
        $skipped.Add([ordered]@{ 'Rule ID' = [string]$item.Id; 'Area' = [string]$item.Area; 'Check' = [string]$item.Title; 'Status' = [string]$item.DisplayStatus; 'Reason' = [string]$item.Detail })
    }
    if ($skipped.Count -eq 0) { $skipped.Add([ordered]@{ 'Rule ID' = ''; 'Area' = ''; 'Check' = 'Every check ran.'; 'Status' = ''; 'Reason' = '' }) }

    $data = [ordered]@{}
    $data['Summary'] = $summary.ToArray()
    $data['Findings'] = $findings.ToArray()
    $data['Evidence'] = $evidence.ToArray()
    $data['Passed'] = $passed.ToArray()
    $data['Not checked'] = $skipped.ToArray()
    return $data
}

function Test-ImportExcelAvailable {
    <#
    .SYNOPSIS
        True when the ImportExcel module is installed (it is never required for the run).
    .EXAMPLE
        Test-ImportExcelAvailable
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()
    return (@(Get-Module -ListAvailable -Name 'ImportExcel').Count -gt 0)
}

function Get-ExcelColor {
    <#
    .SYNOPSIS
        Converts 'AARRGGBB' hex text to a System.Drawing.Color.
    .PARAMETER Argb
        Hex text, for example FFF4CCCC.
    .EXAMPLE
        Get-ExcelColor -Argb 'FFF4CCCC'
    #>
    [CmdletBinding()]
    [OutputType([System.Drawing.Color])]
    param(
        [Parameter(Mandatory = $true)][string]$Argb
    )
    [System.Drawing.Color]::FromArgb([Convert]::ToInt32($Argb, 16))
}

function Write-WorkbookSheet {
    <#
    .SYNOPSIS
        Adds one formatted sheet to an EPPlus package and writes its rows as plain values.
    .DESCRIPTION
        Header bold, filled, and frozen, with an AutoFilter. Fixed widths, wrap on wide
        columns, top alignment, dark text. Landscape, one page wide, header repeated on
        every printed page. Writes to the package in memory only.
    .PARAMETER Package
        OfficeOpenXml.ExcelPackage.
    .PARAMETER Name
        Sheet name.
    .PARAMETER Rows
        Rows from Get-FindingWorkbookData.
    .EXAMPLE
        Write-WorkbookSheet -Package $package -Name 'Findings' -Rows $data['Findings']
    #>
    [CmdletBinding()]
    [OutputType([object])]
    param(
        [Parameter(Mandatory = $true)]$Package,
        [Parameter(Mandatory = $true)][string]$Name,
        [AllowEmptyCollection()][object[]]$Rows = @()
    )
    $layout = @($script:SheetLayout[$Name])
    $sheet = $Package.Workbook.Worksheets.Add($Name)
    $lastColumn = $layout.Count
    $lastRow = @($Rows).Count + 1

    for ($c = 0; $c -lt $layout.Count; $c++) {
        $sheet.Cells[1, ($c + 1)].Value = [string]$layout[$c].Name
        $sheet.Column($c + 1).Width = [double]$layout[$c].Width
    }
    $r = 2
    foreach ($row in @($Rows)) {
        for ($c = 0; $c -lt $layout.Count; $c++) {
            $value = $row[$layout[$c].Name]
            # Plain values only: EPPlus never turns .Value text into a formula or a link.
            if ($value -is [int]) { $sheet.Cells[$r, ($c + 1)].Value = $value }
            else { $sheet.Cells[$r, ($c + 1)].Value = [string]$value }
        }
        $r++
    }

    $all = $sheet.Cells[1, 1, $lastRow, $lastColumn]
    $all.Style.VerticalAlignment = [OfficeOpenXml.Style.ExcelVerticalAlignment]::Top
    $all.Style.Font.Color.SetColor((Get-ExcelColor -Argb $script:TextColor))
    for ($c = 0; $c -lt $layout.Count; $c++) {
        if ($layout[$c].Wrap) { $sheet.Cells[1, ($c + 1), $lastRow, ($c + 1)].Style.WrapText = $true }
    }

    $header = $sheet.Cells[1, 1, 1, $lastColumn]
    $header.Style.Font.Bold = $true
    $header.Style.Font.Color.SetColor((Get-ExcelColor -Argb $script:HeaderFont))
    $header.Style.Fill.PatternType = [OfficeOpenXml.Style.ExcelFillStyle]::Solid
    $header.Style.Fill.BackgroundColor.SetColor((Get-ExcelColor -Argb $script:HeaderFill))
    $sheet.View.FreezePanes(2, 1)
    $sheet.Cells[1, 1, $lastRow, $lastColumn].AutoFilter = $true

    $severityColumn = [array]::IndexOf([string[]]@($layout | ForEach-Object { $_.Name }), 'Severity') + 1
    if ($severityColumn -gt 0) {
        for ($r = 2; $r -le $lastRow; $r++) {
            $text = [string]$sheet.Cells[$r, $severityColumn].Value
            if ($script:SeverityFill.ContainsKey($text)) {
                $cell = $sheet.Cells[$r, $severityColumn]
                $cell.Style.Fill.PatternType = [OfficeOpenXml.Style.ExcelFillStyle]::Solid
                $cell.Style.Fill.BackgroundColor.SetColor((Get-ExcelColor -Argb $script:SeverityFill[$text]))
            }
        }
    }

    $print = $sheet.PrinterSettings
    $print.Orientation = [OfficeOpenXml.eOrientation]::Landscape
    $print.FitToPage = $true
    $print.FitToWidth = 1
    $print.FitToHeight = 0
    $print.RepeatRows = $sheet.Cells['1:1']
    return $sheet
}

function Export-FindingWorkbook {
    <#
    .SYNOPSIS
        Writes Findings.xlsx to the run folder from the findings results. Never throws.
    .DESCRIPTION
        Skipped, with a plain message, when ImportExcel is not installed. A Findings.xlsx
        left by an earlier run is replaced; if it cannot be written (for example it is open
        in Excel) the result is Failed and says so. Writes local files only.
    .PARAMETER RunFolder
        Run folder.
    .PARAMETER Results
        Output of Export-FindingReport.
    .PARAMETER TenantName
        Tenant name.
    .PARAMETER Version
        Tool version.
    .PARAMETER GeneratedUtc
        Timestamp for the Summary sheet. Default: now.
    .OUTPUTS
        PSCustomObject with Result (Success, Skipped, Failed), Path, and Detail.
    .EXAMPLE
        Export-FindingWorkbook -RunFolder $runFolder -Results $results -TenantName contoso -Version 0.2.0
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][string]$RunFolder,
        [AllowNull()][AllowEmptyCollection()][object[]]$Results,
        [Parameter(Mandatory = $true)][string]$TenantName,
        [AllowEmptyString()][string]$Version = '',
        [string]$GeneratedUtc = (Get-UtcTimestamp)
    )
    $path = Join-Path -Path (Get-FullPath -Path $RunFolder) -ChildPath 'Findings.xlsx'
    if (-not (Test-ImportExcelAvailable)) {
        $detail = ('The ImportExcel module is not installed, so Findings.xlsx was not written. Findings.csv and Findings.md are complete. ' +
            'To add the workbook, run: Install-Module ImportExcel -Scope CurrentUser, then: .\Invoke-PurviewDiscovery.ps1 -ReportOnly -ResumeFolder "{0}"') -f (Get-FullPath -Path $RunFolder)
        return [pscustomobject]@{ Result = 'Skipped'; Path = $path; Detail = $detail }
    }
    $package = $null
    try {
        # ImportExcel warns at load time when it cannot autosize columns (no GDI+ on the
        # machine). Widths here are fixed, so that warning does not apply.
        $savedWarning = $WarningPreference
        try {
            $WarningPreference = 'SilentlyContinue'
            Import-Module -Name 'ImportExcel' -ErrorAction Stop -WarningAction SilentlyContinue
        }
        finally {
            $WarningPreference = $savedWarning
        }
        $data = Get-FindingWorkbookData -Results $Results -TenantName $TenantName -Version $Version -GeneratedUtc $GeneratedUtc
        if (Test-Path -LiteralPath $path -PathType Leaf) { [System.IO.File]::Delete($path) }
        $package = New-Object -TypeName OfficeOpenXml.ExcelPackage
        foreach ($name in @($data.Keys)) {
            $null = Write-WorkbookSheet -Package $package -Name $name -Rows $data[$name]
        }
        $findings = $package.Workbook.Worksheets['Findings']
        $statusColumn = [array]::IndexOf((Get-WorkbookColumn -Sheet 'Findings'), 'Status') + 1
        $lastRow = [Math]::Max(2, @($data['Findings']).Count + 1)
        $validation = $findings.DataValidations.AddListValidation($findings.Cells[2, $statusColumn, $lastRow, $statusColumn].Address)
        foreach ($status in $script:TrackingStatus) { $validation.Formula.Values.Add($status) }
        $validation.ShowErrorMessage = $true
        $validation.ErrorTitle = 'Status'
        $validation.Error = ('Pick one of: {0}.' -f ($script:TrackingStatus -join ', '))
        $package.Workbook.Properties.Title = ('Findings: {0}' -f $TenantName)
        $package.SaveAs((New-Object -TypeName System.IO.FileInfo -ArgumentList $path))
        return [pscustomobject]@{ Result = 'Success'; Path = $path; Detail = '' }
    }
    catch {
        return [pscustomobject]@{
            Result = 'Failed'; Path = $path
            Detail = ('Findings.xlsx could not be written: {0}. If it is open in Excel, close it and rebuild with -ReportOnly. Findings.csv and Findings.md are complete.' -f $_.Exception.Message)
        }
    }
    finally {
        if ($null -ne $package) { $package.Dispose() }
    }
}

Export-ModuleMember -Function @(
    'Get-WorkbookColumn',
    'Get-FindingWorkbookData',
    'Test-ImportExcelAvailable',
    'Get-ExcelColor',
    'Write-WorkbookSheet',
    'Export-FindingWorkbook'
)
