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

    -Audience Client writes Findings-Client.xlsx, the copy to hand to the client's IT
    contact: a short Cover sheet in place of Summary, no Command or Rule ID columns, the
    Evidence sheet keyed by the issue number on the Findings sheet, and Not checked reasons
    with no file paths or rerun commands.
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
$script:ClientStatusLegend = [ordered]@{
    'Issue'        = 'The check found something to fix. Listed on the Findings sheet.'
    'Pass'         = 'The check found nothing to fix. Listed on the Passed sheet.'
    'Not licensed' = 'The tenant has no license for this feature, so there was nothing to check.'
    'Not checked'  = 'The data for this check was not collected, so it did not run.'
}
$script:WorkbookFile = @{ Internal = 'Findings.xlsx'; Client = 'Findings-Client.xlsx' }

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

# The client copy: Cover in place of Summary, and no Command or Rule ID columns.
$script:ClientSheetLayout = [ordered]@{
    'Cover'       = @(
        @{ Name = 'Item'; Width = 28; Wrap = $false }
        @{ Name = 'Value'; Width = 90; Wrap = $true }
    )
    'Findings'    = @($script:SheetLayout['Findings'] | Where-Object { @('Command', 'Rule ID') -notcontains $_.Name })
    'Evidence'    = @(
        @{ Name = '#'; Width = 5; Wrap = $false }
        @{ Name = 'Finding'; Width = 32; Wrap = $true }
        @{ Name = 'Item'; Width = 50; Wrap = $true }
        @{ Name = 'Detail'; Width = 80; Wrap = $true }
    )
    'Passed'      = @($script:SheetLayout['Passed'] | Where-Object { $_.Name -ne 'Rule ID' })
    'Not checked' = @($script:SheetLayout['Not checked'] | Where-Object { $_.Name -ne 'Rule ID' })
}

function Get-WorkbookLayout {
    <#
    .SYNOPSIS
        Returns the sheet layouts (sheet name to column definitions) for one audience.
    .PARAMETER Audience
        Internal (Findings.xlsx) or Client (Findings-Client.xlsx).
    .EXAMPLE
        Get-WorkbookLayout -Audience Client
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param(
        [ValidateSet('Internal', 'Client')][string]$Audience = 'Internal'
    )
    if ($Audience -eq 'Client') { return $script:ClientSheetLayout }
    return $script:SheetLayout
}

function Get-WorkbookColumn {
    <#
    .SYNOPSIS
        Returns the column names of one workbook sheet, in order.
    .PARAMETER Sheet
        Sheet name: Summary (Cover for the client copy), Findings, Evidence, Passed, or Not checked.
    .PARAMETER Audience
        Internal (Findings.xlsx, the default) or Client (Findings-Client.xlsx).
    .EXAMPLE
        Get-WorkbookColumn -Sheet 'Findings' -Audience Client
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory = $true)][string]$Sheet,
        [ValidateSet('Internal', 'Client')][string]$Audience = 'Internal'
    )
    $layout = Get-WorkbookLayout -Audience $Audience
    if (-not $layout.Contains($Sheet)) { throw ('Unknown sheet: {0}' -f $Sheet) }
    [string[]]@($layout[$Sheet] | ForEach-Object { $_.Name })
}

function Get-ClientNotCheckedReason {
    <#
    .SYNOPSIS
        Returns a Not checked reason for the client copy: plain words, no file paths or commands.
    .PARAMETER Result
        One findings result.
    .EXAMPLE
        Get-ClientNotCheckedReason -Result $result
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)]$Result
    )
    if ([string]$Result.Status -eq 'NotLicensed') {
        $entry = $null
        if ($Result.Capability) { $entry = @(Get-LicenseMap | Where-Object { $_.Name -eq [string]$Result.Capability }) | Select-Object -First 1 }
        if ($null -ne $entry -and $entry.Description) { return ('Not licensed in this tenant. A license that includes it would add: {0}' -f $entry.Description) }
        return 'Not licensed in this tenant.'
    }
    if ([string]$Result.Source -like 'raw/Imports/*') { return 'The SharePoint Advanced Management report this check reads was not provided.' }
    return 'The data for this check was not collected in this run.'
}

function ConvertTo-ClientWorkbookData {
    <#
    .SYNOPSIS
        Turns the Findings.xlsx sheet rows into the client copy's sheet rows.
    .PARAMETER Data
        Output of Get-FindingWorkbookData for the internal workbook.
    .PARAMETER Results
        The findings results the data was built from.
    .PARAMETER TenantName
        Tenant name.
    .PARAMETER Version
        Tool version.
    .PARAMETER GeneratedUtc
        Timestamp text.
    .EXAMPLE
        ConvertTo-ClientWorkbookData -Data $data -Results $results -TenantName contoso -Version 0.3.0 -GeneratedUtc $now
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param(
        [Parameter(Mandatory = $true)]$Data,
        [AllowNull()][AllowEmptyCollection()][object[]]$Results,
        [Parameter(Mandatory = $true)][string]$TenantName,
        [AllowEmptyString()][string]$Version = '',
        [Parameter(Mandatory = $true)][string]$GeneratedUtc
    )
    $all = @($Results | Where-Object { $null -ne $_ })
    $counts = Get-FindingCount -Results $all
    $date = $GeneratedUtc
    if ($GeneratedUtc -match '^([0-9]{4}-[0-9]{2}-[0-9]{2})') { $date = $Matches[1] }

    $pairs = New-Object System.Collections.Generic.List[object]
    $pairs.Add(@('Report', 'Microsoft 365 data protection and Copilot readiness: findings'))
    $pairs.Add(@('Tenant', $TenantName))
    $pairs.Add(@('Date', $date))
    $pairs.Add(@('Method', ('A read-only review with purview-copilot-discovery {0}. Nothing was changed in the tenant.' -f $Version)))
    $pairs.Add(@('Confidential', 'This workbook describes the tenant''s configuration and names sites, users, and policies. Share it only with the people fixing these issues.'))
    $pairs.Add(@('', ''))
    $pairs.Add(@('How to use it', ''))
    $pairs.Add(@('  Findings', 'Each issue to fix, most severe first, with why it matters and the fix. Fill in Owner, Status, and Notes to track the work.'))
    $pairs.Add(@('  Evidence', 'The sites, users, labels, or policies behind each issue. The # matches the Findings sheet.'))
    $pairs.Add(@('  Passed', 'Checks that found nothing to fix.'))
    $pairs.Add(@('  Not checked', 'Checks that could not run, and why.'))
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
    foreach ($status in @($script:ClientStatusLegend.Keys)) { $pairs.Add(@(('  {0}' -f $status), $script:ClientStatusLegend[$status])) }
    $cover = New-Object System.Collections.Generic.List[object]
    foreach ($pair in $pairs) { $cover.Add([ordered]@{ 'Item' = [string]$pair[0]; 'Value' = [string]$pair[1] }) }

    $layout = Get-WorkbookLayout -Audience Client
    $findings = New-Object System.Collections.Generic.List[object]
    $numberById = @{}
    foreach ($row in @($Data['Findings'])) {
        $numberById[[string]$row['Rule ID']] = $row['#']
        $copy = [ordered]@{}
        foreach ($column in @($layout['Findings'] | ForEach-Object { $_.Name })) { $copy[$column] = $row[$column] }
        $findings.Add($copy)
    }

    $evidence = New-Object System.Collections.Generic.List[object]
    foreach ($row in @($Data['Evidence'])) {
        $number = ''
        if ($numberById.ContainsKey([string]$row['Rule ID'])) { $number = $numberById[[string]$row['Rule ID']] }
        $evidence.Add([ordered]@{ '#' = $number; 'Finding' = $row['Finding']; 'Item' = $row['Item']; 'Detail' = $row['Detail'] })
    }

    $passed = New-Object System.Collections.Generic.List[object]
    foreach ($row in @($Data['Passed'])) { $passed.Add([ordered]@{ 'Area' = $row['Area']; 'Check' = $row['Check']; 'Result' = $row['Result'] }) }

    $skipped = New-Object System.Collections.Generic.List[object]
    $notRun = @($all | Where-Object { @('NotLicensed', 'NotEvaluated', 'Error') -contains $_.Status } | Sort-Object -Property Id)
    foreach ($item in $notRun) {
        $skipped.Add([ordered]@{ 'Area' = [string]$item.Area; 'Check' = [string]$item.Title; 'Status' = [string]$item.DisplayStatus; 'Reason' = (Get-ClientNotCheckedReason -Result $item) })
    }
    if ($skipped.Count -eq 0) { $skipped.Add([ordered]@{ 'Area' = ''; 'Check' = 'Every check ran.'; 'Status' = ''; 'Reason' = '' }) }

    $client = [ordered]@{}
    $client['Cover'] = $cover.ToArray()
    $client['Findings'] = $findings.ToArray()
    $client['Evidence'] = $evidence.ToArray()
    $client['Passed'] = $passed.ToArray()
    $client['Not checked'] = $skipped.ToArray()
    return $client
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
    .PARAMETER Audience
        Internal (Findings.xlsx, the default) or Client (Findings-Client.xlsx).
    .EXAMPLE
        $data = Get-FindingWorkbookData -Results $results -TenantName contoso -Version 0.2.0 -GeneratedUtc (Get-UtcTimestamp)
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param(
        [AllowNull()][AllowEmptyCollection()][object[]]$Results,
        [Parameter(Mandatory = $true)][string]$TenantName,
        [AllowEmptyString()][string]$Version = '',
        [Parameter(Mandatory = $true)][string]$GeneratedUtc,
        [ValidateSet('Internal', 'Client')][string]$Audience = 'Internal'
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
    if ($Audience -eq 'Client') {
        return (ConvertTo-ClientWorkbookData -Data $data -Results $all -TenantName $TenantName -Version $Version -GeneratedUtc $GeneratedUtc)
    }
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
    .PARAMETER Audience
        Internal (the default) or Client: picks the sheet's column layout.
    .EXAMPLE
        Write-WorkbookSheet -Package $package -Name 'Findings' -Rows $data['Findings']
    #>
    [CmdletBinding()]
    [OutputType([object])]
    param(
        [Parameter(Mandatory = $true)]$Package,
        [Parameter(Mandatory = $true)][string]$Name,
        [AllowEmptyCollection()][object[]]$Rows = @(),
        [ValidateSet('Internal', 'Client')][string]$Audience = 'Internal'
    )
    $layout = @((Get-WorkbookLayout -Audience $Audience)[$Name])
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
        Writes Findings.xlsx (or the client copy, Findings-Client.xlsx) to the run folder from
        the findings results. Never throws.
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
    .PARAMETER Audience
        Internal (Findings.xlsx, the default) or Client (Findings-Client.xlsx: Cover sheet, no
        Command or Rule ID columns).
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
        [string]$GeneratedUtc = (Get-UtcTimestamp),
        [ValidateSet('Internal', 'Client')][string]$Audience = 'Internal'
    )
    $fileName = $script:WorkbookFile[$Audience]
    $path = Join-Path -Path (Get-FullPath -Path $RunFolder) -ChildPath $fileName
    if (-not (Test-ImportExcelAvailable)) {
        $detail = ('The ImportExcel module is not installed, so ' + $fileName + ' was not written. Findings.csv and Findings.md are complete. ' +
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
        $data = Get-FindingWorkbookData -Results $Results -TenantName $TenantName -Version $Version -GeneratedUtc $GeneratedUtc -Audience $Audience
        if (Test-Path -LiteralPath $path -PathType Leaf) { [System.IO.File]::Delete($path) }
        $package = New-Object -TypeName OfficeOpenXml.ExcelPackage
        foreach ($name in @($data.Keys)) {
            $null = Write-WorkbookSheet -Package $package -Name $name -Rows $data[$name] -Audience $Audience
        }
        $findings = $package.Workbook.Worksheets['Findings']
        $statusColumn = [array]::IndexOf((Get-WorkbookColumn -Sheet 'Findings' -Audience $Audience), 'Status') + 1
        $lastRow = [Math]::Max(2, @($data['Findings']).Count + 1)
        $validation = $findings.DataValidations.AddListValidation($findings.Cells[2, $statusColumn, $lastRow, $statusColumn].Address)
        foreach ($status in $script:TrackingStatus) { $validation.Formula.Values.Add($status) }
        $validation.ShowErrorMessage = $true
        $validation.ErrorTitle = 'Status'
        $validation.Error = ('Pick one of: {0}.' -f ($script:TrackingStatus -join ', '))
        $package.Workbook.Properties.Title = ('Findings: {0}' -f $TenantName)
        if ($Audience -eq 'Client') { $package.Workbook.Properties.Title = ('Findings (client copy): {0}' -f $TenantName) }
        $package.SaveAs((New-Object -TypeName System.IO.FileInfo -ArgumentList $path))
        return [pscustomobject]@{ Result = 'Success'; Path = $path; Detail = '' }
    }
    catch {
        return [pscustomobject]@{
            Result = 'Failed'; Path = $path
            Detail = ('{0} could not be written: {1}. If it is open in Excel, close it and rebuild with -ReportOnly. Findings.csv and Findings.md are complete.' -f $fileName, $_.Exception.Message)
        }
    }
    finally {
        if ($null -ne $package) { $package.Dispose() }
    }
}

Export-ModuleMember -Function @(
    'Get-WorkbookLayout',
    'Get-WorkbookColumn',
    'Get-ClientNotCheckedReason',
    'ConvertTo-ClientWorkbookData',
    'Get-FindingWorkbookData',
    'Test-ImportExcelAvailable',
    'Get-ExcelColor',
    'Write-WorkbookSheet',
    'Export-FindingWorkbook'
)
