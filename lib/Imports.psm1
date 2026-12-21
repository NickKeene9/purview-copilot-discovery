#Requires -Version 5.1
<#
.SYNOPSIS
    Reads the SharePoint Advanced Management reports the operator saved in the run folder's
    Imports folder, and writes them in a fixed shape to raw\Imports\. Local files only.

.DESCRIPTION
    The data access governance reports (sharing links, content shared with Everyone except
    external users, and site permissions) have no read-only cmdlet, so ManualSteps.md asks
    the operator to download them into <run folder>\Imports\SharePointAdvancedManagement\.
    This step reads every CSV there, works out which report each one is from its file name
    (rules\imports-map.json), maps the report's columns to fixed names, and writes:

      raw\Imports\ReportFiles.csv        every file found, the report it was read as, and the
                                         columns used and not used
      raw\Imports\AnyoneLinks.csv        sites with Anyone links
      raw\Imports\OrganizationLinks.csv  sites with People in your organization links
      raw\Imports\ExternalLinks.csv      sites with Specific people links shared externally
      raw\Imports\SitePermissions.csv    the site permissions baseline, one row per site
      raw\Imports\EveryoneGrants.csv     sites with content shared with Everyone or Everyone
                                         except external users, from the EEEU report and the
                                         site permissions report

    A report file is written only when that report was imported. So a missing file means
    "not imported" (the rule is Not checked), and a file with no rows means "imported, and
    nothing found" (the rule passes). It never guesses: a report it cannot read fails its
    data point in status\Imports.json, with the file name and the columns it found.

    The orchestrator runs this after the join step, on every invocation and with
    -ReportOnly, so a report dropped in later is picked up by a rebuild.

    Requires lib\Common.psm1.
#>

Set-StrictMode -Version 2.0

$script:ImportMapPath = Join-Path -Path (Join-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -ChildPath 'rules') -ChildPath 'imports-map.json'
$script:HeaderSearchLines = 20

function Get-ImportMap {
    <#
    .SYNOPSIS
        Loads rules\imports-map.json.
    .PARAMETER Path
        Map file. Default: rules\imports-map.json in the repo.
    .EXAMPLE
        $map = Get-ImportMap
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [string]$Path = $script:ImportMapPath
    )
    $parsed = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
    if (-not $parsed.folder) { throw ('{0} has no folder.' -f $Path) }
    if (@($parsed.reports).Count -eq 0) { throw ('{0} has no reports.' -f $Path) }
    if ($null -eq $parsed.fields -or $null -eq $parsed.fields.SiteUrl) { throw ('{0} has no SiteUrl field.' -f $Path) }
    return $parsed
}

function ConvertTo-ImportKey {
    <#
    .SYNOPSIS
        Lowercases text and removes everything but letters and digits, for name matching.
    .PARAMETER Text
        A file name or a column header.
    .EXAMPLE
        ConvertTo-ImportKey -Text 'Site URL'
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowEmptyString()][AllowNull()][string]$Text
    )
    if ($null -eq $Text) { return '' }
    return (($Text.ToLowerInvariant()) -replace '[^a-z0-9]', '')
}

function Get-ImportReportType {
    <#
    .SYNOPSIS
        Returns the report entry from the import map that a file name belongs to, or nothing.
    .PARAMETER FileName
        File name, with or without the extension.
    .PARAMETER Map
        Output of Get-ImportMap.
    .EXAMPLE
        Get-ImportReportType -FileName 'AnyoneLinks_2026-12-01.csv' -Map (Get-ImportMap)
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][string]$FileName,
        [Parameter(Mandatory = $true)]$Map
    )
    $key = ConvertTo-ImportKey -Text ([System.IO.Path]::GetFileNameWithoutExtension($FileName))
    foreach ($report in @($Map.reports)) {
        foreach ($keyword in @($report.fileKeywords)) {
            $word = ConvertTo-ImportKey -Text ([string]$keyword)
            if ($word -and $key.Contains($word)) { return $report }
        }
    }
    return $null
}

function ConvertTo-ImportCount {
    <#
    .SYNOPSIS
        Parses a count cell ("1,204", " 7 ") to a whole number as text, or '' when it is not one.
    .PARAMETER Value
        Cell text.
    .EXAMPLE
        ConvertTo-ImportCount -Value '1,204'
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowEmptyString()][AllowNull()][string]$Value
    )
    if ($null -eq $Value) { return '' }
    $text = $Value.Trim() -replace '[,\s]', ''
    $number = [long]0
    if ([long]::TryParse($text, [System.Globalization.NumberStyles]::Integer, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$number)) {
        return [string]$number
    }
    return ''
}

function Get-ImportFieldMap {
    <#
    .SYNOPSIS
        Maps each normalized field to the first matching header of a report.
    .DESCRIPTION
        Returns an ordered dictionary of field name to the header as written in the file.
        A field with no matching header is left out.
    .PARAMETER Headers
        The report's column headers.
    .PARAMETER Map
        Output of Get-ImportMap.
    .EXAMPLE
        Get-ImportFieldMap -Headers @('Site name', 'Site URL') -Map (Get-ImportMap)
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param(
        [AllowEmptyCollection()][string[]]$Headers,
        [Parameter(Mandatory = $true)]$Map
    )
    $byKey = @{}
    foreach ($header in @($Headers)) {
        $key = ConvertTo-ImportKey -Text $header
        if ($key -and -not $byKey.ContainsKey($key)) { $byKey[$key] = $header }
    }
    $result = [ordered]@{}
    $used = @{}
    foreach ($field in @($Map.fields.PSObject.Properties)) {
        foreach ($alias in @($field.Value)) {
            $key = ConvertTo-ImportKey -Text ([string]$alias)
            # One header feeds one field only, so a generic alias never takes a column twice.
            if ($byKey.ContainsKey($key) -and -not $used.ContainsKey($key)) {
                $result[$field.Name] = $byKey[$key]
                $used[$key] = $true
                break
            }
        }
    }
    return $result
}

function Get-ImportFileContent {
    <#
    .SYNOPSIS
        Reads one report CSV: finds its header line, parses the rows, and maps the columns.
    .DESCRIPTION
        The header line is the first of the first 20 lines that has a site URL column, so a
        report title or date above the table is skipped. The file's own byte order mark sets
        the encoding (UTF-8 when there is none). Throws when no site URL column is found.
        Returns Headers, FieldMap, Unmatched, and Rows.
    .PARAMETER Path
        CSV file.
    .PARAMETER Map
        Output of Get-ImportMap.
    .EXAMPLE
        Get-ImportFileContent -Path '.\Imports\SharePointAdvancedManagement\AnyoneLinks.csv' -Map (Get-ImportMap)
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)]$Map
    )
    # VERIFY: whether a downloaded report has lines above the column headers.
    $text = [System.IO.File]::ReadAllText($Path).TrimStart([char]0xFEFF)
    $lines = @($text -split "`r?`n")
    $urlKeys = @($Map.fields.SiteUrl | ForEach-Object { ConvertTo-ImportKey -Text ([string]$_) })
    $start = -1
    $headers = @()
    $limit = [Math]::Min($lines.Count, $script:HeaderSearchLines)
    for ($i = 0; $i -lt $limit; $i++) {
        if (-not $lines[$i].Trim()) { continue }
        $candidate = @(ConvertFrom-CsvLine -Line $lines[$i])
        $keys = @($candidate | ForEach-Object { ConvertTo-ImportKey -Text $_ })
        if (@($keys | Where-Object { $urlKeys -contains $_ }).Count -gt 0) {
            $start = $i
            $headers = $candidate
            break
        }
    }
    if ($start -lt 0) {
        $first = ''
        if ($lines.Count -gt 0) { $first = $lines[0] }
        throw ('No site URL column was found in the first {0} lines of {1}. First line: {2}. Add the report''s URL column name to SiteUrl in rules\imports-map.json.' -f $script:HeaderSearchLines, [System.IO.Path]::GetFileName($Path), $first)
    }
    $body = ($lines[$start..($lines.Count - 1)] | Where-Object { $_.Trim() }) -join "`n"
    $rows = @($body | ConvertFrom-Csv)
    $fieldMap = Get-ImportFieldMap -Headers $headers -Map $Map
    $usedHeaders = @($fieldMap.Values)
    $unmatched = @($headers | Where-Object { $usedHeaders -notcontains $_ })
    [pscustomobject]@{
        Headers   = [string[]]$headers
        FieldMap  = $fieldMap
        Unmatched = [string[]]$unmatched
        Rows      = $rows
    }
}

function ConvertFrom-CsvLine {
    <#
    .SYNOPSIS
        Splits one CSV line into its fields, honoring double quotes.
    .PARAMETER Line
        One line of CSV text.
    .EXAMPLE
        ConvertFrom-CsvLine -Line '"Site name","Site URL"'
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [AllowEmptyString()][string]$Line
    )
    $fields = New-Object System.Collections.Generic.List[string]
    $current = New-Object System.Text.StringBuilder
    $quoted = $false
    for ($i = 0; $i -lt $Line.Length; $i++) {
        $ch = $Line[$i]
        if ($quoted) {
            if ($ch -eq '"') {
                if (($i + 1) -lt $Line.Length -and $Line[$i + 1] -eq '"') { [void]$current.Append('"'); $i++ }
                else { $quoted = $false }
            }
            else { [void]$current.Append($ch) }
        }
        elseif ($ch -eq '"') { $quoted = $true }
        elseif ($ch -eq ',') { $fields.Add($current.ToString().Trim()); [void]$current.Clear() }
        else { [void]$current.Append($ch) }
    }
    $fields.Add($current.ToString().Trim())
    return [string[]]$fields.ToArray()
}

function Get-ImportCell {
    <#
    .SYNOPSIS
        Returns a report row's value for a normalized field, or '' when the report has no such column.
    .PARAMETER Row
        A parsed report row.
    .PARAMETER FieldMap
        Output of Get-ImportFieldMap.
    .PARAMETER Field
        Normalized field name.
    .EXAMPLE
        Get-ImportCell -Row $row -FieldMap $fieldMap -Field 'SiteUrl'
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)]$Row,
        [Parameter(Mandatory = $true)]$FieldMap,
        [Parameter(Mandatory = $true)][string]$Field
    )
    if (-not $FieldMap.Contains($Field)) { return '' }
    $property = $Row.PSObject.Properties[[string]$FieldMap[$Field]]
    if ($null -eq $property -or $null -eq $property.Value) { return '' }
    return ([string]$property.Value).Trim()
}

function Get-SiteKey {
    <#
    .SYNOPSIS
        Normalizes a site URL for matching: trimmed, lowercased, no trailing slash.
    .PARAMETER Url
        Site URL.
    .EXAMPLE
        Get-SiteKey -Url 'https://contoso.sharepoint.com/sites/HR/'
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowEmptyString()][string]$Url
    )
    return $Url.Trim().TrimEnd('/').ToLowerInvariant()
}

function Test-PositiveCount {
    <#
    .SYNOPSIS
        Returns $true when count text is above zero, $false when it is zero, and $null when blank.
    .PARAMETER Count
        Output of ConvertTo-ImportCount.
    .EXAMPLE
        Test-PositiveCount -Count '3'
    #>
    [CmdletBinding()]
    [OutputType([object])]
    param(
        [AllowEmptyString()][string]$Count
    )
    if (-not $Count) { return $null }
    return ([long]$Count -gt 0)
}

function Test-TenantSiteUrl {
    <#
    .SYNOPSIS
        True when a site URL is on the tenant's own SharePoint host (<tenant>.sharepoint.* or
        <tenant>-my.sharepoint.*).
    .PARAMETER Url
        Site URL.
    .PARAMETER TenantName
        Tenant prefix, for example contoso.
    .EXAMPLE
        Test-TenantSiteUrl -Url 'https://contoso.sharepoint.com/sites/HR' -TenantName contoso
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [AllowEmptyString()][string]$Url,
        [Parameter(Mandatory = $true)][string]$TenantName
    )
    $pattern = '^https?://{0}(-my)?\.sharepoint(-mil)?\.[a-z.]+(/|$)' -f [regex]::Escape($TenantName.ToLowerInvariant())
    return ($Url.Trim().ToLowerInvariant() -match $pattern)
}

function ConvertTo-ImportRow {
    <#
    .SYNOPSIS
        Builds the fixed-shape rows of one report type from parsed report files.
    .DESCRIPTION
        Rows with no site URL (totals, notes) are dropped. When a site appears in more than
        one file of the same report, the newest file wins (files are passed newest first).
        For EveryoneGrants, a site with a grant in any source wins over one without.
        Output is sorted by site URL.
    .PARAMETER Report
        Report name: AnyoneLinks, OrganizationLinks, ExternalLinks, SitePermissions, or EveryoneGrants.
    .PARAMETER Files
        Parsed files, newest first: objects with Name, Report, and Parsed (from Get-ImportFileContent).
    .PARAMETER Columns
        Output columns. Default: Imports/<Report>.csv in lib\OutputColumns.json.
    .EXAMPLE
        ConvertTo-ImportRow -Report 'AnyoneLinks' -Files $files
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][ValidateSet('AnyoneLinks', 'OrganizationLinks', 'ExternalLinks', 'SitePermissions', 'EveryoneGrants')][string]$Report,
        [AllowEmptyCollection()][object[]]$Files,
        [string[]]$Columns = (Get-OutputColumn -Section 'Imports' -File ('{0}.csv' -f $Report))
    )
    $index = [ordered]@{}
    foreach ($file in @($Files | Where-Object { $null -ne $_ })) {
        $fieldMap = $file.Parsed.FieldMap
        foreach ($source in @($file.Parsed.Rows)) {
            $url = Get-ImportCell -Row $source -FieldMap $fieldMap -Field 'SiteUrl'
            if ($url -notmatch '^https?://') { continue }
            # Same form as SPOSites.csv: no trailing slash, except on the root site.
            if ($url -notmatch '^https?://[^/]+/?$') { $url = $url.TrimEnd('/') }
            $row = [ordered]@{}
            foreach ($column in $Columns) { $row[$column] = '' }
            $row['SiteUrl'] = $url
            foreach ($field in @('SiteName', 'SiteTemplate', 'PrimaryAdmin', 'SiteLabel')) {
                $row[$field] = Get-ImportCell -Row $source -FieldMap $fieldMap -Field $field
            }
            $row['SourceFile'] = [string]$file.Name

            if (@('AnyoneLinks', 'OrganizationLinks', 'ExternalLinks') -contains $Report) {
                $count = ConvertTo-ImportCount -Value (Get-ImportCell -Row $source -FieldMap $fieldMap -Field 'LinkCount')
                $row['LinkCount'] = $count
                # A site listed in a sharing links report has links of that type, unless the
                # report gives a count of 0.
                $positive = Test-PositiveCount -Count $count
                $row['HasLinks'] = ($null -eq $positive) -or $positive
            }
            else {
                $eeeu = ConvertTo-ImportCount -Value (Get-ImportCell -Row $source -FieldMap $fieldMap -Field 'EveryoneExceptExternalCount')
                $everyone = ConvertTo-ImportCount -Value (Get-ImportCell -Row $source -FieldMap $fieldMap -Field 'EveryoneCount')
                $row['EveryoneExceptExternalCount'] = $eeeu
                $row['EveryoneCount'] = $everyone
                $flags = @((Test-PositiveCount -Count $eeeu), (Test-PositiveCount -Count $everyone))
                $known = @($flags | Where-Object { $null -ne $_ })
                $grant = ''
                if (@($known | Where-Object { $_ }).Count -gt 0) { $grant = $true }
                elseif ($known.Count -gt 0) { $grant = $false }
                elseif ($file.Report -eq 'EveryoneGrants') { $grant = $true }
                $row['HasEveryoneGrant'] = $grant
                if ($Report -eq 'SitePermissions') {
                    $row['UserCount'] = ConvertTo-ImportCount -Value (Get-ImportCell -Row $source -FieldMap $fieldMap -Field 'UserCount')
                    $row['GuestCount'] = ConvertTo-ImportCount -Value (Get-ImportCell -Row $source -FieldMap $fieldMap -Field 'GuestCount')
                    $row['UniquePermissionCount'] = ConvertTo-ImportCount -Value (Get-ImportCell -Row $source -FieldMap $fieldMap -Field 'UniquePermissionCount')
                }
                else {
                    $row['Report'] = [string]$file.Report
                }
            }

            $key = Get-SiteKey -Url $url
            if (-not $index.Contains($key)) { $index[$key] = $row }
            elseif ($Report -eq 'EveryoneGrants' -and ($index[$key]['HasEveryoneGrant'] -ne $true) -and ($row['HasEveryoneGrant'] -eq $true)) { $index[$key] = $row }
        }
    }
    foreach ($key in @($index.Keys | Sort-Object)) { [pscustomobject]$index[$key] }
}

function Export-ImportedData {
    <#
    .SYNOPSIS
        Reads the run folder's SharePoint Advanced Management imports into raw\Imports\, and
        writes status\Imports.json. Never throws for a bad file.
    .DESCRIPTION
        Earlier output is removed first, so a report taken out of the Imports folder is also
        taken out of the findings. One file that cannot be read fails only its report's data
        point; the other reports are still written.
    .PARAMETER RunFolder
        Run folder.
    .PARAMETER TenantName
        Tenant prefix. When given, a report whose sites are all on another tenant's
        SharePoint fails its data point, so data from two tenants is never mixed. Some sites
        on another host (multi-geo) only warn.
    .PARAMETER MapPath
        Import map. Default: rules\imports-map.json.
    .EXAMPLE
        Export-ImportedData -RunFolder 'C:\Output\contoso_20261201-0900' -TenantName contoso
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][string]$RunFolder,
        [AllowEmptyString()][string]$TenantName = '',
        [string]$MapPath = $script:ImportMapPath
    )
    $full = Get-FullPath -Path $RunFolder
    $tenant = [string]$TenantName
    $map = Get-ImportMap -Path $MapPath
    $inFolder = Join-Path -Path (Join-Path -Path $full -ChildPath 'Imports') -ChildPath ([string]$map.folder)
    $outFolder = Join-Path -Path (Join-Path -Path $full -ChildPath 'raw') -ChildPath 'Imports'
    if (-not (Test-Path -LiteralPath $outFolder)) { New-Item -Path $outFolder -ItemType Directory -Force | Out-Null }

    Write-Section -Title 'Reading imported reports'
    $status = New-SectionStatus -Section 'Imports' -OutputPath $full

    # A stale file from an earlier run must not survive: it would still be read as imported.
    $outputs = @('ReportFiles.csv') + @($map.reports | ForEach-Object { [string]$_.output })
    foreach ($name in $outputs) {
        $stale = Join-Path -Path $outFolder -ChildPath $name
        if (Test-Path -LiteralPath $stale -PathType Leaf) { [System.IO.File]::Delete($stale) }
    }

    $files = @()
    if (Test-Path -LiteralPath $inFolder -PathType Container) {
        $files = @(Get-ChildItem -LiteralPath $inFolder -File | Sort-Object -Property @{ Expression = { $_.LastWriteTimeUtc }; Descending = $true }, Name)
    }
    $parsedFiles = New-Object System.Collections.Generic.List[object]
    $fileRows = New-Object System.Collections.Generic.List[object]
    foreach ($file in $files) {
        $entry = [pscustomobject]@{ Name = $file.Name; Report = ''; Parsed = $null; Error = '' }
        $note = ''
        if ($file.Extension -ne '.csv') {
            $entry.Report = 'Unsupported'
            $note = 'Not a CSV file. Download the report as CSV, or save it as CSV, then rebuild with -ReportOnly.'
        }
        else {
            $report = Get-ImportReportType -FileName $file.Name -Map $map
            if ($null -eq $report) {
                $entry.Report = 'Unrecognized'
                $names = (@($map.reports | ForEach-Object { [string]$_.name }) -join ', ')
                $note = ('The file name does not say which report this is. Rename it to start with one of: {0}, then rebuild with -ReportOnly.' -f $names)
            }
            else {
                $entry.Report = [string]$report.name
                try { $entry.Parsed = Get-ImportFileContent -Path $file.FullName -Map $map }
                catch {
                    $entry.Error = $_.Exception.Message
                    $note = $entry.Error
                }
            }
        }
        $matched = ''
        $unmatched = ''
        $rowCount = ''
        if ($null -ne $entry.Parsed) {
            $matched = (@($entry.Parsed.FieldMap.Keys | ForEach-Object { '{0} = {1}' -f $_, $entry.Parsed.FieldMap[$_] }) -join '; ')
            $unmatched = ($entry.Parsed.Unmatched -join '; ')
            $rowCount = [string]@($entry.Parsed.Rows).Count
        }
        $fileRows.Add([pscustomobject]@{ File = $file.Name; Report = $entry.Report; Rows = $rowCount; MatchedColumns = $matched; UnmatchedColumns = $unmatched; Note = $note })
        $parsedFiles.Add($entry)
        if ($entry.Report -eq 'Unrecognized' -or $entry.Report -eq 'Unsupported' -or $entry.Error) {
            Write-Warn -Message ('Imports\{0}\{1}: {2}' -f $map.folder, $file.Name, $note)
        }
    }

    Invoke-DataPoint -Name 'Report files' -OutFile (Join-Path -Path $outFolder -ChildPath 'ReportFiles.csv') -Status $status -Columns (Get-OutputColumn -Section 'Imports' -File 'ReportFiles.csv') -ScriptBlock {
        @($fileRows.ToArray() | Sort-Object -Property File)
    }
    if ($files.Count -eq 0) {
        Write-Step -Message ('No reports in Imports\{0}\. The SharePoint Advanced Management checks are shown as Not checked (see ManualSteps.md).' -f $map.folder) -Level Detail
    }

    foreach ($report in @($map.reports)) {
        $name = [string]$report.name
        $mine = @($parsedFiles | Where-Object { $_.Report -eq $name })
        $sources = $mine
        if ($name -eq 'EveryoneGrants') {
            # The site permissions report also counts Everyone grants, when it has those columns.
            $withCounts = @($parsedFiles | Where-Object {
                    $_.Report -eq 'SitePermissions' -and $null -ne $_.Parsed -and ($_.Parsed.FieldMap.Contains('EveryoneExceptExternalCount') -or $_.Parsed.FieldMap.Contains('EveryoneCount'))
                })
            $sources = @($mine) + @($withCounts)
        }
        if ($sources.Count -eq 0) { continue }
        Invoke-DataPoint -Name ([string]$report.description) -OutFile (Join-Path -Path $outFolder -ChildPath ([string]$report.output)) -Status $status -Columns (Get-OutputColumn -Section 'Imports' -File ([string]$report.output)) -ScriptBlock {
            $broken = @($sources | Where-Object { $_.Error })
            if ($broken.Count -gt 0) {
                throw (@($broken | ForEach-Object { '{0}: {1}' -f $_.Name, $_.Error }) -join ' ')
            }
            $rows = @(ConvertTo-ImportRow -Report $name -Files $sources)
            if ($tenant -and $rows.Count -gt 0) {
                $foreign = @($rows | Where-Object { -not (Test-TenantSiteUrl -Url $_.SiteUrl -TenantName $tenant) })
                if ($foreign.Count -eq $rows.Count) {
                    throw ('Every site in this report is outside {0}.sharepoint.com (first: {1}). It looks like another tenant''s report, so it was not used. Files: {2}' -f $tenant, $foreign[0].SiteUrl, (@($sources | ForEach-Object { $_.Name }) -join ', '))
                }
                if ($foreign.Count -gt 0) {
                    Write-Warn -Message ('{0}: {1} of {2} sites are outside {3}.sharepoint.com (first: {4}). Expected only for multi-geo tenants.' -f $report.description, $foreign.Count, $rows.Count, $tenant, $foreign[0].SiteUrl)
                }
            }
            $rows
        }
    }
    Write-SectionStatus -Status $status -Final
    return (Read-SectionStatus -OutputPath $full -Section 'Imports')
}

Export-ModuleMember -Function @(
    'Get-ImportMap',
    'ConvertTo-ImportKey',
    'Get-ImportReportType',
    'ConvertTo-ImportCount',
    'Get-ImportFieldMap',
    'Get-ImportFileContent',
    'ConvertFrom-CsvLine',
    'Get-ImportCell',
    'Get-SiteKey',
    'Test-PositiveCount',
    'Test-TenantSiteUrl',
    'ConvertTo-ImportRow',
    'Export-ImportedData'
)
