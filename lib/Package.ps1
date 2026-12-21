#Requires -Version 5.1
<#
.SYNOPSIS
    Packaging: builds Summary.md, Summary.csv, ManualSteps.md, RunManifest.json, Hashes.csv,
    and the optional zip for a run folder.

.DESCRIPTION
    Dot-sourced by Invoke-PurviewDiscovery.ps1. Defines functions only. Reads and writes
    local files in the run folder and changes nothing in the tenant.

    Everything is rebuilt from what is on disk (status\<Section>.json, status\Run.json,
    raw\<Section>\*.csv, and Findings.csv), so a -Section rerun into a -ResumeFolder
    updates every packaged file with the merged state of the folder.

    Order used by the orchestrator:
      1. Export-RunPackage writes ManualSteps.md, Summary.md, Summary.csv, and
         RunManifest.json. Each one is built in its own try/catch.
      2. The orchestrator saves status\Run.json and stops its transcript.
      3. Export-FileHashList writes Hashes.csv over every file, transcripts included.
      4. Export-RunArchive zips the folder when -Zip is set. The zip is written next to
         the run folder, never inside it.

    Requires lib\Common.psm1 to be imported first.
#>

#region Shared

function Get-PackageTemplatePath {
    <#
    .SYNOPSIS
        Returns the path of a file in the repo's templates folder.
    .PARAMETER Name
        Template file name, for example Summary.md.template.
    .EXAMPLE
        Get-PackageTemplatePath -Name ManualSteps.md
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][string]$Name
    )
    $templates = Join-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -ChildPath 'templates'
    Join-Path -Path $templates -ChildPath $Name
}

function ConvertTo-DisplayUtc {
    <#
    .SYNOPSIS
        Formats a timestamp as yyyy-MM-dd HH:mm:ss for reports. Returns '' for no value.
    .PARAMETER Value
        DateTime or ISO 8601 text.
    .EXAMPLE
        ConvertTo-DisplayUtc -Value '2026-12-01T09:00:00Z'
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowNull()][object]$Value
    )
    $date = ConvertTo-UtcDateTime -Value $Value
    if ($null -eq $date) { return [string]$Value }
    $date.ToString('yyyy-MM-dd HH:mm:ss', [System.Globalization.CultureInfo]::InvariantCulture)
}

function ConvertTo-ShortText {
    <#
    .SYNOPSIS
        Collapses line breaks and cuts text to a maximum length for a report cell.
    .PARAMETER Text
        Text to shorten.
    .PARAMETER MaxLength
        Maximum length. Default 300.
    .EXAMPLE
        ConvertTo-ShortText -Text $status.Error
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowNull()][AllowEmptyString()][string]$Text,
        [int]$MaxLength = 300
    )
    if (-not $Text) { return '' }
    $flat = ($Text -replace '\s*[\r\n]+\s*', ' ').Trim()
    if ($flat.Length -le $MaxLength) { return $flat }
    return $flat.Substring(0, $MaxLength - 3) + '...'
}

function ConvertTo-MarkdownTable {
    <#
    .SYNOPSIS
        Builds a Markdown table. Every cell is escaped with ConvertTo-MarkdownText.
    .PARAMETER Header
        Column headings.
    .PARAMETER Rows
        One string array per row, in column order.
    .EXAMPLE
        ConvertTo-MarkdownTable -Header 'Item', 'Value' -Rows @(, @('Tenant', 'contoso'))
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][string[]]$Header,
        [AllowEmptyCollection()][object[]]$Rows
    )
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add('| ' + (($Header | ForEach-Object { ConvertTo-MarkdownText -Text $_ }) -join ' | ') + ' |')
    $lines.Add('|' + ((@($Header) | ForEach-Object { '---' }) -join '|') + '|')
    foreach ($row in @($Rows)) {
        $cells = @($row | ForEach-Object { ConvertTo-MarkdownText -Text ([string]$_) })
        $lines.Add('| ' + ($cells -join ' | ') + ' |')
    }
    $lines -join "`n"
}

#endregion

#region Run information

function ConvertTo-RunInvocation {
    <#
    .SYNOPSIS
        Normalizes one invocation record from status\Run.json.
    .DESCRIPTION
        Windows PowerShell 5.1 reads timestamps from JSON as text and PowerShell 7 reads
        them as DateTime, so every timestamp is rewritten as ISO 8601 UTC text. Missing
        fields (from an older record) are added as null.
    .PARAMETER InputObject
        Invocation record.
    .EXAMPLE
        ConvertTo-RunInvocation -InputObject $runInfo.Invocations[0]
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][object]$InputObject
    )
    $sections = foreach ($item in @(Get-PropertyValue -InputObject $InputObject -Name 'Sections' -Default @())) {
        if ($null -eq $item) { continue }
        [pscustomobject][ordered]@{
            Section         = [string](Get-PropertyValue -InputObject $item -Name 'Section')
            Result          = [string](Get-PropertyValue -InputObject $item -Name 'Result')
            Error           = Get-PropertyValue -InputObject $item -Name 'Error'
            DurationSeconds = Get-PropertyValue -InputObject $item -Name 'DurationSeconds'
        }
    }
    $modules = foreach ($item in @(Get-PropertyValue -InputObject $InputObject -Name 'Modules' -Default @())) {
        if ($null -eq $item) { continue }
        [pscustomobject][ordered]@{
            Name    = [string](Get-PropertyValue -InputObject $item -Name 'Name')
            Version = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $item -Name 'Version')
            Status  = [string](Get-PropertyValue -InputObject $item -Name 'Status')
        }
    }
    [pscustomobject][ordered]@{
        StartUtc    = Get-UtcTimestamp -Value (Get-PropertyValue -InputObject $InputObject -Name 'StartUtc')
        EndUtc      = Get-UtcTimestamp -Value (Get-PropertyValue -InputObject $InputObject -Name 'EndUtc')
        ToolVersion = Get-PropertyValue -InputObject $InputObject -Name 'ToolVersion'
        Operator    = Get-PropertyValue -InputObject $InputObject -Name 'Operator'
        MachineName = Get-PropertyValue -InputObject $InputObject -Name 'MachineName'
        PSVersion   = Get-PropertyValue -InputObject $InputObject -Name 'PSVersion'
        PSEdition   = Get-PropertyValue -InputObject $InputObject -Name 'PSEdition'
        Parameters  = Get-PropertyValue -InputObject $InputObject -Name 'Parameters'
        Modules     = [object[]]@($modules)
        Sections    = [object[]]@($sections)
        Findings    = Get-PropertyValue -InputObject $InputObject -Name 'Findings'
        Packaging   = Get-PropertyValue -InputObject $InputObject -Name 'Packaging'
    }
}

function Get-RunInfo {
    <#
    .SYNOPSIS
        Reads status\Run.json from a run folder. Returns null when it is missing.
    .DESCRIPTION
        Throws when the file exists but cannot be read, so a damaged record is never
        silently replaced. Timestamps are normalized with ConvertTo-RunInvocation.
    .PARAMETER RunFolder
        Run folder.
    .EXAMPLE
        $runInfo = Get-RunInfo -RunFolder $runFolder
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][string]$RunFolder
    )
    $path = Join-Path -Path (Join-Path -Path $RunFolder -ChildPath 'status') -ChildPath 'Run.json'
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
    $raw = [System.IO.File]::ReadAllText($path) | ConvertFrom-Json
    $invocations = foreach ($item in @(Get-PropertyValue -InputObject $raw -Name 'Invocations' -Default @())) {
        if ($null -ne $item) { ConvertTo-RunInvocation -InputObject $item }
    }
    [pscustomobject][ordered]@{
        TenantName  = [string](Get-PropertyValue -InputObject $raw -Name 'TenantName')
        RunId       = [string](Get-PropertyValue -InputObject $raw -Name 'RunId')
        CreatedUtc  = Get-UtcTimestamp -Value (Get-PropertyValue -InputObject $raw -Name 'CreatedUtc')
        ToolVersion = Get-PropertyValue -InputObject $raw -Name 'ToolVersion'
        Invocations = [object[]]@($invocations)
    }
}

function Get-LastInvocation {
    <#
    .SYNOPSIS
        Returns the newest invocation record of a run, or null.
    .PARAMETER RunInfo
        Output of Get-RunInfo.
    .EXAMPLE
        Get-LastInvocation -RunInfo $runInfo
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()][object]$RunInfo
    )
    if ($null -eq $RunInfo) { return $null }
    $all = @(Get-PropertyValue -InputObject $RunInfo -Name 'Invocations' -Default @() | Where-Object { $null -ne $_ })
    if ($all.Count -eq 0) { return $null }
    return $all[$all.Count - 1]
}

function Get-SectionSummary {
    <#
    .SYNOPSIS
        Returns one row per section with its latest result in the run folder.
    .DESCRIPTION
        Reads status\<Section>.json for every section, so a section run in an earlier
        invocation of a resumed folder keeps its result. A section with no status file is
        'Not run'.
    .PARAMETER RunFolder
        Run folder.
    .EXAMPLE
        Get-SectionSummary -RunFolder $runFolder
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][string]$RunFolder
    )
    $optional = @('ContentExplorer', 'ActivityExplorer')
    foreach ($name in @(Get-SectionName)) {
        $status = Read-SectionStatus -OutputPath $RunFolder -Section $name
        $isOptional = $optional -contains $name
        if ($null -eq $status) {
            $note = 'Not run yet.'
            if ($isOptional) { $note = 'Optional. Not requested.' }
            [pscustomobject][ordered]@{
                Section          = $name
                Optional         = $isOptional
                Result           = 'Not run'
                StartTimeUtc     = $null
                EndTimeUtc       = $null
                DataPoints       = 0
                FailedDataPoints = 0
                FailedNames      = [object[]]@()
                Error            = $null
                Note             = $note
            }
            continue
        }
        $points = @(Get-PropertyValue -InputObject $status -Name 'DataPoints' -Default @() | Where-Object { $null -ne $_ })
        $failed = @($points | Where-Object { [string](Get-PropertyValue -InputObject $_ -Name 'Result') -ne 'Success' })
        $failedNames = @($failed | ForEach-Object { [string](Get-PropertyValue -InputObject $_ -Name 'Name') })
        $errorText = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $status -Name 'Error')
        $noteParts = New-Object System.Collections.Generic.List[string]
        if ($errorText) { $noteParts.Add((ConvertTo-ShortText -Text $errorText)) }
        if ($failedNames.Count -gt 0) { $noteParts.Add(('Failed data points: {0}.' -f ($failedNames -join ', '))) }
        [pscustomobject][ordered]@{
            Section          = $name
            Optional         = $isOptional
            Result           = [string](Get-PropertyValue -InputObject $status -Name 'Result' -Default 'Unknown')
            StartTimeUtc     = Get-UtcTimestamp -Value (Get-PropertyValue -InputObject $status -Name 'StartTimeUtc')
            EndTimeUtc       = Get-UtcTimestamp -Value (Get-PropertyValue -InputObject $status -Name 'EndTimeUtc')
            DataPoints       = $points.Count
            FailedDataPoints = $failed.Count
            FailedNames      = [object[]]$failedNames
            Error            = $errorText
            Note             = ($noteParts -join ' ')
        }
    }
}

function Get-PackageKeyCountDefinition {
    <#
    .SYNOPSIS
        Lists the key counts shown in Summary.md and Summary.csv, and the raw file behind each.
    .EXAMPLE
        Get-PackageKeyCountDefinition
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param()
    [pscustomobject]@{ Name = 'Labels'; Section = 'Purview'; File = 'Labels.csv' }
    [pscustomobject]@{ Name = 'Label policies'; Section = 'Purview'; File = 'LabelPolicies.csv' }
    [pscustomobject]@{ Name = 'DLP policies'; Section = 'Purview'; File = 'DlpPolicies.csv' }
    [pscustomobject]@{ Name = 'DLP rules'; Section = 'Purview'; File = 'DlpRules.csv' }
    [pscustomobject]@{ Name = 'Sites'; Section = 'SharePoint'; File = 'SPOSites.csv' }
    [pscustomobject]@{ Name = 'Copilot users'; Section = 'Licensing'; File = 'CopilotUsers.csv' }
    [pscustomobject]@{ Name = 'Purview Suite users'; Section = 'Licensing'; File = 'PurviewSuiteUsers.csv' }
}

function Get-RunKeyCount {
    <#
    .SYNOPSIS
        Returns the key counts for a run folder: labels, policies, DLP rules, sites, and users.
    .DESCRIPTION
        The section status is trusted first: a data point that succeeded gives its row
        count, and one that failed is reported as failed even if an older file is still on
        disk. Without a status entry, the rows of the file are counted. State is Collected,
        Failed, or NotCollected.
    .PARAMETER RunFolder
        Run folder.
    .EXAMPLE
        Get-RunKeyCount -RunFolder $runFolder
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][string]$RunFolder
    )
    $statusCache = @{}
    foreach ($definition in @(Get-PackageKeyCountDefinition)) {
        if (-not $statusCache.ContainsKey($definition.Section)) {
            $statusCache[$definition.Section] = Read-SectionStatus -OutputPath $RunFolder -Section $definition.Section
        }
        $status = $statusCache[$definition.Section]
        $relative = 'raw/{0}/{1}' -f $definition.Section, $definition.File
        $display = 'raw\{0}\{1}' -f $definition.Section, $definition.File
        $filePath = Join-Path -Path (Join-Path -Path (Join-Path -Path $RunFolder -ChildPath 'raw') -ChildPath $definition.Section) -ChildPath $definition.File

        $point = $null
        if ($null -ne $status) {
            foreach ($candidate in @(Get-PropertyValue -InputObject $status -Name 'DataPoints' -Default @() | Where-Object { $null -ne $_ })) {
                $outFile = ([string](Get-PropertyValue -InputObject $candidate -Name 'OutputFile')) -replace '\\', '/'
                $pointName = [string](Get-PropertyValue -InputObject $candidate -Name 'Name')
                $matchesFile = $outFile -and (($outFile -eq $relative) -or $outFile.EndsWith('/' + $relative, [System.StringComparison]::OrdinalIgnoreCase))
                $matchesName = (-not $outFile) -and ($pointName -eq [System.IO.Path]::GetFileNameWithoutExtension($definition.File))
                if ($matchesFile -or $matchesName) { $point = $candidate }
            }
        }

        $state = 'NotCollected'
        $count = $null
        $detail = ''
        if ($null -ne $point) {
            if ([string](Get-PropertyValue -InputObject $point -Name 'Result') -eq 'Success') {
                $state = 'Collected'
                $count = [int](Get-PropertyValue -InputObject $point -Name 'RowCount' -Default 0)
            }
            else {
                $state = 'Failed'
                $detail = 'Data point failed: {0}' -f (ConvertTo-ShortText -Text ([string](Get-PropertyValue -InputObject $point -Name 'Error')) -MaxLength 200)
            }
        }
        elseif (Test-Path -LiteralPath $filePath -PathType Leaf) {
            try {
                $count = @(Import-Csv -LiteralPath $filePath).Count
                $state = 'Collected'
                $detail = 'Counted from the file. The section status has no entry for it.'
            }
            catch {
                $state = 'Failed'
                $detail = 'The file could not be read: {0}' -f $_.Exception.Message
            }
        }
        elseif ($null -ne $status) {
            $detail = 'No data point for this file. {0} result: {1}.' -f $definition.Section, (Get-PropertyValue -InputObject $status -Name 'Result')
        }
        else {
            $detail = 'The {0} section was not run.' -f $definition.Section
        }

        [pscustomobject][ordered]@{
            Name    = $definition.Name
            Section = $definition.Section
            File    = $display
            State   = $state
            Count   = $count
            Detail  = $detail
        }
    }
}

function Get-FindingSeverityCount {
    <#
    .SYNOPSIS
        Counts the findings in Findings.csv: fired by severity, not evaluated, rule errors, and did not fire.
    .PARAMETER RunFolder
        Run folder.
    .OUTPUTS
        PSCustomObject with Available, Detail, and Rows (Name, Count).
    .EXAMPLE
        (Get-FindingSeverityCount -RunFolder $runFolder).Rows
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][string]$RunFolder
    )
    $path = Join-Path -Path $RunFolder -ChildPath 'Findings.csv'
    $available = $false
    $detail = ''
    $all = @()
    if (Test-Path -LiteralPath $path -PathType Leaf) {
        try {
            $all = @(Import-Csv -LiteralPath $path)
            $available = $true
        }
        catch {
            $detail = 'Findings.csv could not be read: {0}' -f $_.Exception.Message
        }
    }
    else {
        $detail = 'Findings.csv was not found. The findings engine did not finish.'
    }
    $rows = New-Object System.Collections.Generic.List[object]
    foreach ($severity in @('High', 'Medium', 'Low', 'Info')) {
        $rows.Add([pscustomobject]@{ Name = $severity; Count = @($all | Where-Object { $_.Status -eq 'Fired' -and $_.Severity -eq $severity }).Count })
    }
    $rows.Add([pscustomobject]@{ Name = 'Not evaluated'; Count = @($all | Where-Object { $_.Status -eq 'NotEvaluated' }).Count })
    $rows.Add([pscustomobject]@{ Name = 'Rule errors'; Count = @($all | Where-Object { $_.Status -eq 'Error' }).Count })
    $rows.Add([pscustomobject]@{ Name = 'Did not fire'; Count = @($all | Where-Object { $_.Status -eq 'NotFired' }).Count })
    [pscustomobject]@{
        Available = $available
        Detail    = $detail
        Rows      = [object[]]$rows.ToArray()
    }
}

#endregion

#region Summary

function Get-RunSummary {
    <#
    .SYNOPSIS
        Gathers everything Summary.md and Summary.csv show for a run folder.
    .PARAMETER RunFolder
        Run folder.
    .PARAMETER RunInfo
        Output of Get-RunInfo, including the current invocation.
    .PARAMETER TenantName
        Used when RunInfo has no tenant name.
    .PARAMETER GeneratedUtc
        Timestamp for the report. Default: now.
    .EXAMPLE
        Get-RunSummary -RunFolder $runFolder -RunInfo $runInfo
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][string]$RunFolder,
        [AllowNull()][object]$RunInfo,
        [string]$TenantName,
        [string]$GeneratedUtc
    )
    if (-not $GeneratedUtc) { $GeneratedUtc = Get-UtcTimestamp }
    $folder = (Get-FullPath -Path $RunFolder).TrimEnd('\', '/')
    $last = Get-LastInvocation -RunInfo $RunInfo
    $invocations = @()
    if ($null -ne $RunInfo) { $invocations = @(Get-PropertyValue -InputObject $RunInfo -Name 'Invocations' -Default @() | Where-Object { $null -ne $_ }) }

    $tenant = $TenantName
    $runTenant = [string](Get-PropertyValue -InputObject $RunInfo -Name 'TenantName')
    if ($runTenant) { $tenant = $runTenant }

    $operators = @($invocations | ForEach-Object { [string](Get-PropertyValue -InputObject $_ -Name 'Operator') } | Where-Object { $_ } | Select-Object -Unique)
    $toolVersion = Get-PropertyValue -InputObject $last -Name 'ToolVersion'
    if (-not $toolVersion) { $toolVersion = Get-PropertyValue -InputObject $RunInfo -Name 'ToolVersion' }
    $psText = [string](Get-PropertyValue -InputObject $last -Name 'PSVersion')
    $edition = [string](Get-PropertyValue -InputObject $last -Name 'PSEdition')
    if ($psText -and $edition) { $psText = '{0} ({1})' -f $psText, $edition }

    $run = @(
        [pscustomobject]@{ Name = 'TenantName'; Label = 'Tenant'; Value = $tenant }
        [pscustomobject]@{ Name = 'RunId'; Label = 'Run ID'; Value = [string](Get-PropertyValue -InputObject $RunInfo -Name 'RunId') }
        [pscustomobject]@{ Name = 'RunFolder'; Label = 'Run folder'; Value = (Split-Path -Path $folder -Leaf) }
        [pscustomobject]@{ Name = 'FirstStartedUtc'; Label = 'First started (UTC)'; Value = (ConvertTo-DisplayUtc -Value (Get-PropertyValue -InputObject $RunInfo -Name 'CreatedUtc')) }
        [pscustomobject]@{ Name = 'LastFinishedUtc'; Label = 'Last finished (UTC)'; Value = (ConvertTo-DisplayUtc -Value (Get-PropertyValue -InputObject $last -Name 'EndUtc')) }
        [pscustomobject]@{ Name = 'Invocations'; Label = 'Invocations'; Value = [string]$invocations.Count }
        [pscustomobject]@{ Name = 'Operator'; Label = 'Operator'; Value = ($operators -join ', ') }
        [pscustomobject]@{ Name = 'MachineName'; Label = 'Machine'; Value = [string](Get-PropertyValue -InputObject $last -Name 'MachineName') }
        [pscustomobject]@{ Name = 'PSVersion'; Label = 'PowerShell'; Value = $psText }
        [pscustomobject]@{ Name = 'ToolVersion'; Label = 'Tool version'; Value = [string]$toolVersion }
        [pscustomobject]@{ Name = 'GeneratedUtc'; Label = 'Summary generated (UTC)'; Value = (ConvertTo-DisplayUtc -Value $GeneratedUtc) }
    )

    [pscustomobject]@{
        TenantName   = $tenant
        RunFolder    = $folder
        GeneratedUtc = $GeneratedUtc
        Operator     = [string](Get-PropertyValue -InputObject $last -Name 'Operator')
        Run          = [object[]]$run
        Sections     = [object[]]@(Get-SectionSummary -RunFolder $folder)
        Counts       = [object[]]@(Get-RunKeyCount -RunFolder $folder)
        Findings     = Get-FindingSeverityCount -RunFolder $folder
    }
}

function Get-RerunSectionName {
    <#
    .SYNOPSIS
        Returns the sections a summary should suggest rerunning: core sections that did not
        succeed, and optional sections that ran and did not succeed.
    .PARAMETER Sections
        Output of Get-SectionSummary.
    .EXAMPLE
        Get-RerunSectionName -Sections $summary.Sections
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowEmptyCollection()][object[]]$Sections
    )
    foreach ($item in @($Sections)) {
        if ($item.Result -eq 'Success') { continue }
        if ($item.Optional -and ($item.Result -eq 'Not run')) { continue }
        $item.Section
    }
}

function ConvertTo-SummaryMarkdown {
    <#
    .SYNOPSIS
        Builds the Summary.md text from the template and the output of Get-RunSummary.
    .DESCRIPTION
        Placeholders: {{TenantName}}, {{GeneratedUtc}}, {{RunTable}}, {{SectionTable}},
        {{RerunNote}}, {{KeyCountTable}}, and {{FindingTable}}. They are replaced as plain
        text, and every value from the tenant is escaped.
    .PARAMETER Summary
        Output of Get-RunSummary.
    .PARAMETER TemplatePath
        templates\Summary.md.template.
    .EXAMPLE
        ConvertTo-SummaryMarkdown -Summary $summary -TemplatePath (Get-PackageTemplatePath -Name Summary.md.template)
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][object]$Summary,
        [Parameter(Mandatory = $true)][string]$TemplatePath
    )
    $template = [System.IO.File]::ReadAllText($TemplatePath) -replace "`r`n", "`n"

    $runTable = ConvertTo-MarkdownTable -Header 'Item', 'Value' -Rows @($Summary.Run | ForEach-Object { , @($_.Label, $_.Value) })

    $sectionRows = foreach ($item in @($Summary.Sections)) {
        $failedText = ''
        $pointText = ''
        if ($item.Result -ne 'Not run') {
            $pointText = [string]$item.DataPoints
            $failedText = [string]$item.FailedDataPoints
        }
        , @($item.Section, $item.Result, (ConvertTo-DisplayUtc -Value $item.EndTimeUtc), $pointText, $failedText, $item.Note)
    }
    $sectionTable = ConvertTo-MarkdownTable -Header 'Section', 'Result', 'Finished (UTC)', 'Data points', 'Failed', 'Note' -Rows @($sectionRows)

    $rerun = @(Get-RerunSectionName -Sections $Summary.Sections)
    if ($rerun.Count -eq 0) {
        $rerunNote = 'Every section that was run succeeded.'
    }
    else {
        $operator = $Summary.Operator
        if (-not $operator) { $operator = '<admin UPN>' }
        $rerunNote = (
            'These sections did not succeed or were not run: {0}. Close all PowerShell windows and sign-in tabs, open a fresh Windows PowerShell 5.1 window, and rerun only those sections into this folder (add -BrowserAuth if WAM sign-in keeps failing). Findings and packaging are rebuilt afterward.' -f (ConvertTo-MarkdownText -Text ($rerun -join ', '))
        ) + "`n`n" + '```powershell' + "`n" + (
            '.\Invoke-PurviewDiscovery.ps1 -TenantName {0} -AdminUpn {1} -Section {2} -ResumeFolder "{3}"' -f $Summary.TenantName, $operator, ($rerun -join ','), $Summary.RunFolder
        ) + "`n" + '```'
    }

    $countRows = foreach ($item in @($Summary.Counts)) {
        $value = 'Not collected'
        if ($item.State -eq 'Collected') { $value = [string]$item.Count }
        elseif ($item.State -eq 'Failed') { $value = 'Failed' }
        , @($item.Name, $value, $item.File, $item.Detail)
    }
    $countTable = ConvertTo-MarkdownTable -Header 'Item', 'Count', 'Source', 'Note' -Rows @($countRows)

    $findingTable = ConvertTo-MarkdownTable -Header 'Status', 'Count' -Rows @($Summary.Findings.Rows | ForEach-Object { , @($_.Name, [string]$_.Count) })
    if (-not $Summary.Findings.Available) {
        $findingTable = (ConvertTo-MarkdownText -Text $Summary.Findings.Detail) + ' Rerun one section with -Section and -ResumeFolder to rebuild the findings.'
    }

    $text = $template.Replace('{{TenantName}}', (ConvertTo-MarkdownText -Text $Summary.TenantName))
    $text = $text.Replace('{{GeneratedUtc}}', (ConvertTo-DisplayUtc -Value $Summary.GeneratedUtc))
    $text = $text.Replace('{{RunTable}}', $runTable)
    $text = $text.Replace('{{SectionTable}}', $sectionTable)
    $text = $text.Replace('{{RerunNote}}', $rerunNote)
    $text = $text.Replace('{{KeyCountTable}}', $countTable)
    $text = $text.Replace('{{FindingTable}}', $findingTable)
    return $text
}

function ConvertTo-SummaryCsvRow {
    <#
    .SYNOPSIS
        Turns the output of Get-RunSummary into Summary.csv rows: Category, Name, Value, Detail.
    .PARAMETER Summary
        Output of Get-RunSummary.
    .EXAMPLE
        ConvertTo-SummaryCsvRow -Summary $summary
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][object]$Summary
    )
    foreach ($item in @($Summary.Run)) {
        [pscustomobject][ordered]@{ Category = 'Run'; Name = $item.Name; Value = [string]$item.Value; Detail = '' }
    }
    foreach ($item in @($Summary.Sections)) {
        $detail = ''
        if ($item.Result -ne 'Not run') {
            $detail = 'Finished {0}. Data points {1}, failed {2}.' -f (ConvertTo-DisplayUtc -Value $item.EndTimeUtc), $item.DataPoints, $item.FailedDataPoints
        }
        if ($item.Note) { $detail = ('{0} {1}' -f $detail, $item.Note).Trim() }
        [pscustomobject][ordered]@{ Category = 'Section'; Name = $item.Section; Value = $item.Result; Detail = $detail }
    }
    foreach ($item in @($Summary.Counts)) {
        $value = ''
        if ($item.State -eq 'Collected') { $value = [string]$item.Count }
        $detail = ('{0}. {1}' -f $item.State, $item.Detail).Trim()
        [pscustomobject][ordered]@{ Category = 'Count'; Name = $item.Name; Value = $value; Detail = $detail }
    }
    foreach ($item in @($Summary.Findings.Rows)) {
        $value = ''
        if ($Summary.Findings.Available) { $value = [string]$item.Count }
        [pscustomobject][ordered]@{ Category = 'Findings'; Name = $item.Name; Value = $value; Detail = $Summary.Findings.Detail }
    }
}

function Export-RunSummary {
    <#
    .SYNOPSIS
        Writes Summary.md and Summary.csv into a run folder.
    .PARAMETER RunFolder
        Run folder.
    .PARAMETER RunInfo
        Output of Get-RunInfo, including the current invocation.
    .PARAMETER TenantName
        Used when RunInfo has no tenant name.
    .PARAMETER GeneratedUtc
        Timestamp for the report. Default: now.
    .EXAMPLE
        Export-RunSummary -RunFolder $runFolder -RunInfo $runInfo
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$RunFolder,
        [AllowNull()][object]$RunInfo,
        [string]$TenantName,
        [string]$GeneratedUtc
    )
    $summary = Get-RunSummary -RunFolder $RunFolder -RunInfo $RunInfo -TenantName $TenantName -GeneratedUtc $GeneratedUtc
    $markdown = ConvertTo-SummaryMarkdown -Summary $summary -TemplatePath (Get-PackageTemplatePath -Name 'Summary.md.template')
    Save-Text -InputObject ($markdown -split "`n") -Path (Join-Path -Path $RunFolder -ChildPath 'Summary.md') | Out-Null
    $rows = @(ConvertTo-SummaryCsvRow -Summary $summary)
    Save-Csv -InputObject $rows -Path (Join-Path -Path $RunFolder -ChildPath 'Summary.csv') -Columns 'Category', 'Name', 'Value', 'Detail' | Out-Null
}

#endregion

#region Manual steps

function Get-ManualStepCondition {
    <#
    .SYNOPSIS
        Works out the conditions ManualSteps.md uses, from the optional collectors' status.
    .DESCRIPTION
        An optional collector counts as collected only when its section result is Success.
        Partial, Failed, TimedOut, or not run keep the portal steps in the list.
    .PARAMETER RunFolder
        Run folder.
    .EXAMPLE
        Get-ManualStepCondition -RunFolder $runFolder
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory = $true)][string]$RunFolder
    )
    $conditions = @{}
    foreach ($name in @('ContentExplorer', 'ActivityExplorer')) {
        $status = Read-SectionStatus -OutputPath $RunFolder -Section $name
        $collected = ($null -ne $status) -and ([string](Get-PropertyValue -InputObject $status -Name 'Result') -eq 'Success')
        $conditions[$name + 'Collected'] = $collected
        $conditions[$name + 'NotCollected'] = -not $collected
    }
    $conditions
}

function ConvertFrom-ManualStepTemplate {
    <#
    .SYNOPSIS
        Fills the ManualSteps.md template: conditional blocks, placeholders, and comment lines.
    .DESCRIPTION
        A block between a line '<!-- if NAME -->' and a line '<!-- endif -->' is kept only
        when Condition[NAME] is true. Blocks do not nest. Any other line that is only an
        HTML comment is a note for maintainers and is removed. {{TenantName}} and
        {{RunFolderName}} are replaced as plain text. An unknown condition name or an
        unbalanced block throws, so a broken template is never shipped half-filled.
    .PARAMETER Text
        Template text.
    .PARAMETER TenantName
        Tenant name.
    .PARAMETER RunFolderName
        Run folder name.
    .PARAMETER Condition
        Hashtable of condition name to bool, from Get-ManualStepCondition.
    .EXAMPLE
        ConvertFrom-ManualStepTemplate -Text $template -TenantName contoso -RunFolderName contoso_20261201-0900 -Condition $conditions
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][string]$Text,
        [Parameter(Mandatory = $true)][string]$TenantName,
        [Parameter(Mandatory = $true)][string]$RunFolderName,
        [Parameter(Mandatory = $true)][hashtable]$Condition
    )
    $output = New-Object System.Collections.Generic.List[string]
    $inBlock = $false
    $keep = $true
    $lineNumber = 0
    foreach ($line in ($Text -replace "`r`n", "`n") -split "`n") {
        $lineNumber++
        $ifMatch = [regex]::Match($line, '^\s*<!--\s*if\s+([A-Za-z]+)\s*-->\s*$')
        if ($ifMatch.Success) {
            if ($inBlock) { throw ('ManualSteps template line {0}: blocks cannot nest.' -f $lineNumber) }
            $name = $ifMatch.Groups[1].Value
            if (-not $Condition.ContainsKey($name)) { throw ('ManualSteps template line {0}: unknown condition "{1}".' -f $lineNumber, $name) }
            $inBlock = $true
            $keep = [bool]$Condition[$name]
            continue
        }
        if ($line -match '^\s*<!--\s*endif\s*-->\s*$') {
            if (-not $inBlock) { throw ('ManualSteps template line {0}: endif without if.' -f $lineNumber) }
            $inBlock = $false
            $keep = $true
            continue
        }
        if ($line -match '^\s*<!--.*-->\s*$') { continue }
        if ($keep) { $output.Add($line) }
    }
    if ($inBlock) { throw 'ManualSteps template: a block is not closed with endif.' }

    $joined = ($output -join "`n").Replace('{{TenantName}}', $TenantName).Replace('{{RunFolderName}}', $RunFolderName)
    # Dropped blocks can leave runs of blank lines.
    $joined = [regex]::Replace($joined, "\n{3,}", "`n`n")
    return ($joined.Trim("`n") + "`n")
}

function Get-ImportFolderName {
    <#
    .SYNOPSIS
        Lists the Imports subfolders that ManualSteps.md tells the operator to use.
    .EXAMPLE
        Get-ImportFolderName
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    'ContentExplorer'
    'ActivityExplorer'
    'SharePointAdvancedManagement'
    'DSPMforAI'
    'Screenshots'
    'RightsManagement'
}

function Export-ManualStepFile {
    <#
    .SYNOPSIS
        Writes ManualSteps.md into a run folder and creates the Imports subfolders it names.
    .PARAMETER RunFolder
        Run folder.
    .PARAMETER TenantName
        Tenant name.
    .EXAMPLE
        Export-ManualStepFile -RunFolder $runFolder -TenantName contoso
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$RunFolder,
        [Parameter(Mandatory = $true)][string]$TenantName
    )
    $folder = (Get-FullPath -Path $RunFolder).TrimEnd('\', '/')
    $template = [System.IO.File]::ReadAllText((Get-PackageTemplatePath -Name 'ManualSteps.md'))
    $text = ConvertFrom-ManualStepTemplate -Text $template -TenantName $TenantName -RunFolderName (Split-Path -Path $folder -Leaf) -Condition (Get-ManualStepCondition -RunFolder $folder)

    $imports = Join-Path -Path $folder -ChildPath 'Imports'
    foreach ($name in @(Get-ImportFolderName)) {
        $path = Join-Path -Path $imports -ChildPath $name
        if (-not (Test-Path -LiteralPath $path -PathType Container)) { New-Item -ItemType Directory -Path $path -Force | Out-Null }
    }
    Save-Text -InputObject ($text.TrimEnd("`n") -split "`n") -Path (Join-Path -Path $folder -ChildPath 'ManualSteps.md') | Out-Null
}

#endregion

#region Manifest

function Get-RunManifest {
    <#
    .SYNOPSIS
        Builds the RunManifest.json content for a run folder.
    .DESCRIPTION
        Tool, run, operator, machine, and PowerShell details come from the newest invocation
        in RunInfo. Modules lists each module once, at the version the newest invocation
        that checked it found. Section results come from the status files, so they show the
        merged state of a resumed folder. Every invocation is listed in Invocations.
    .PARAMETER RunFolder
        Run folder.
    .PARAMETER RunInfo
        Output of Get-RunInfo, including the current invocation.
    .PARAMETER TenantName
        Used when RunInfo has no tenant name.
    .PARAMETER GeneratedUtc
        Timestamp for the manifest. Default: now.
    .EXAMPLE
        Get-RunManifest -RunFolder $runFolder -RunInfo $runInfo
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][string]$RunFolder,
        [AllowNull()][object]$RunInfo,
        [string]$TenantName,
        [string]$GeneratedUtc
    )
    if (-not $GeneratedUtc) { $GeneratedUtc = Get-UtcTimestamp }
    $folder = (Get-FullPath -Path $RunFolder).TrimEnd('\', '/')
    $last = Get-LastInvocation -RunInfo $RunInfo
    $invocations = @()
    if ($null -ne $RunInfo) { $invocations = @(Get-PropertyValue -InputObject $RunInfo -Name 'Invocations' -Default @() | Where-Object { $null -ne $_ }) }

    $tenant = $TenantName
    $runTenant = [string](Get-PropertyValue -InputObject $RunInfo -Name 'TenantName')
    if ($runTenant) { $tenant = $runTenant }
    $toolVersion = Get-PropertyValue -InputObject $last -Name 'ToolVersion'
    if (-not $toolVersion) { $toolVersion = Get-PropertyValue -InputObject $RunInfo -Name 'ToolVersion' }

    # One entry per module across every invocation, the newest record winning, so a resumed
    # folder still lists the modules that earlier sections used.
    $moduleMap = [ordered]@{}
    foreach ($item in $invocations) {
        foreach ($module in @(Get-PropertyValue -InputObject $item -Name 'Modules' -Default @() | Where-Object { $null -ne $_ })) {
            $moduleName = [string](Get-PropertyValue -InputObject $module -Name 'Name')
            if (-not $moduleName) { continue }
            if ($moduleMap.Contains($moduleName)) { $moduleMap.Remove($moduleName) }
            $moduleMap[$moduleName] = [pscustomobject][ordered]@{
                Name        = $moduleName
                Version     = Get-PropertyValue -InputObject $module -Name 'Version'
                Status      = Get-PropertyValue -InputObject $module -Name 'Status'
                RecordedUtc = Get-PropertyValue -InputObject $item -Name 'StartUtc'
            }
        }
    }
    $modules = @($moduleMap.Values)
    $modulesNote = $null
    if ($modules.Count -eq 0) { $modulesNote = 'No module versions were recorded (preflight was skipped).' }

    $sections = foreach ($item in @(Get-SectionSummary -RunFolder $folder)) {
        [pscustomobject][ordered]@{
            Section          = $item.Section
            Result           = $item.Result
            StartTimeUtc     = $item.StartTimeUtc
            EndTimeUtc       = $item.EndTimeUtc
            DataPoints       = $item.DataPoints
            FailedDataPoints = $item.FailedDataPoints
            FailedNames      = $item.FailedNames
            Error            = $item.Error
        }
    }
    $findingCounts = Get-FindingSeverityCount -RunFolder $folder
    $countMap = [ordered]@{}
    foreach ($row in @($findingCounts.Rows)) { $countMap[$row.Name] = $row.Count }

    [pscustomobject][ordered]@{
        ManifestVersion = 1
        Tool            = 'purview-copilot-discovery'
        ToolVersion     = $toolVersion
        RunId           = [string](Get-PropertyValue -InputObject $RunInfo -Name 'RunId')
        TenantName      = $tenant
        RunFolder       = (Split-Path -Path $folder -Leaf)
        StartUtc        = Get-PropertyValue -InputObject $RunInfo -Name 'CreatedUtc'
        EndUtc          = Get-PropertyValue -InputObject $last -Name 'EndUtc'
        GeneratedUtc    = Get-UtcTimestamp -Value $GeneratedUtc
        Operator        = Get-PropertyValue -InputObject $last -Name 'Operator'
        MachineName     = Get-PropertyValue -InputObject $last -Name 'MachineName'
        PSVersion       = Get-PropertyValue -InputObject $last -Name 'PSVersion'
        PSEdition       = Get-PropertyValue -InputObject $last -Name 'PSEdition'
        Modules         = [object[]]$modules
        ModulesNote     = $modulesNote
        Parameters      = Get-PropertyValue -InputObject $last -Name 'Parameters'
        Sections        = [object[]]@($sections)
        Findings        = [pscustomobject][ordered]@{
            Result    = Get-PropertyValue -InputObject $last -Name 'Findings'
            Available = $findingCounts.Available
            Detail    = $findingCounts.Detail
            Counts    = [pscustomobject]$countMap
        }
        Invocations     = [object[]]$invocations
        DataHandling    = 'This folder contains client data. Store it per the engagement retention rules and delete it at close-out.'
    }
}

function Export-RunManifest {
    <#
    .SYNOPSIS
        Writes RunManifest.json into a run folder.
    .PARAMETER RunFolder
        Run folder.
    .PARAMETER RunInfo
        Output of Get-RunInfo, including the current invocation.
    .PARAMETER TenantName
        Used when RunInfo has no tenant name.
    .PARAMETER GeneratedUtc
        Timestamp for the manifest. Default: now.
    .EXAMPLE
        Export-RunManifest -RunFolder $runFolder -RunInfo $runInfo
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$RunFolder,
        [AllowNull()][object]$RunInfo,
        [string]$TenantName,
        [string]$GeneratedUtc
    )
    $manifest = Get-RunManifest -RunFolder $RunFolder -RunInfo $RunInfo -TenantName $TenantName -GeneratedUtc $GeneratedUtc
    Save-Json -InputObject $manifest -Path (Join-Path -Path $RunFolder -ChildPath 'RunManifest.json') -Depth 10
}

#endregion

#region Package, hashes, and zip

function Export-RunPackage {
    <#
    .SYNOPSIS
        Writes ManualSteps.md, Summary.md, Summary.csv, and RunManifest.json. Never throws.
    .DESCRIPTION
        Each output is built in its own try/catch, so one failure does not stop the others.
        Before the manifest is written, the newest invocation in RunInfo gets a Packaging
        property with the result so far; it is updated if the manifest then fails. The
        caller saves RunInfo to status\Run.json afterward.
    .PARAMETER RunFolder
        Run folder.
    .PARAMETER RunInfo
        Output of Get-RunInfo, including the current invocation.
    .PARAMETER TenantName
        Tenant name.
    .PARAMETER GeneratedUtc
        Timestamp for the reports. Default: now.
    .OUTPUTS
        PSCustomObject with Result (Success, Partial, Failed) and Steps (Name, Result, Error).
    .EXAMPLE
        $package = Export-RunPackage -RunFolder $runFolder -RunInfo $runInfo -TenantName contoso
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][string]$RunFolder,
        [AllowNull()][object]$RunInfo,
        [Parameter(Mandatory = $true)][string]$TenantName,
        [string]$GeneratedUtc
    )
    if (-not $GeneratedUtc) { $GeneratedUtc = Get-UtcTimestamp }
    $steps = New-Object System.Collections.Generic.List[object]

    foreach ($name in @('ManualSteps.md', 'Summary.md and Summary.csv')) {
        $errorText = $null
        try {
            if ($name -eq 'ManualSteps.md') {
                Export-ManualStepFile -RunFolder $RunFolder -TenantName $TenantName
            }
            else {
                Export-RunSummary -RunFolder $RunFolder -RunInfo $RunInfo -TenantName $TenantName -GeneratedUtc $GeneratedUtc
            }
        }
        catch {
            $errorText = $_.Exception.Message
            Write-Warn -Message ('{0} could not be written: {1}' -f $name, $errorText)
        }
        $stepResult = 'Success'
        if ($errorText) { $stepResult = 'Failed' }
        $steps.Add([pscustomobject]@{ Name = $name; Result = $stepResult; Error = $errorText })
    }

    $last = Get-LastInvocation -RunInfo $RunInfo
    if (($null -ne $last) -and -not $last.PSObject.Properties['Packaging']) {
        $last | Add-Member -NotePropertyName 'Packaging' -NotePropertyValue $null
    }
    $soFar = 'Success'
    if (@($steps | Where-Object { $_.Result -ne 'Success' }).Count -gt 0) { $soFar = 'Partial' }
    if ($null -ne $last) { $last.Packaging = $soFar }

    $errorText = $null
    try {
        Export-RunManifest -RunFolder $RunFolder -RunInfo $RunInfo -TenantName $TenantName -GeneratedUtc $GeneratedUtc
    }
    catch {
        $errorText = $_.Exception.Message
        Write-Warn -Message ('RunManifest.json could not be written: {0}' -f $errorText)
    }
    $stepResult = 'Success'
    if ($errorText) { $stepResult = 'Failed' }
    $steps.Add([pscustomobject]@{ Name = 'RunManifest.json'; Result = $stepResult; Error = $errorText })

    $failedCount = @($steps | Where-Object { $_.Result -ne 'Success' }).Count
    $result = 'Success'
    if ($failedCount -eq $steps.Count) { $result = 'Failed' }
    elseif ($failedCount -gt 0) { $result = 'Partial' }
    if ($null -ne $last) { $last.Packaging = $result }

    [pscustomobject]@{
        Result = $result
        Steps  = [object[]]$steps.ToArray()
    }
}

function Export-FileHashList {
    <#
    .SYNOPSIS
        Writes Hashes.csv: the SHA-256 of every file in the run folder except Hashes.csv itself. Never throws.
    .DESCRIPTION
        Paths are relative to the run folder and use backslashes, sorted ordinally. A file
        that cannot be read gets a row with the error and no hash, and the result is
        Partial. Run this after every other file is final, transcripts included.
    .PARAMETER RunFolder
        Run folder.
    .OUTPUTS
        PSCustomObject with Result, Path, Files, Unreadable, Sha256 (of Hashes.csv), and Error.
    .EXAMPLE
        Export-FileHashList -RunFolder $runFolder
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][string]$RunFolder
    )
    $folder = (Get-FullPath -Path $RunFolder).TrimEnd('\', '/')
    $hashPath = Join-Path -Path $folder -ChildPath 'Hashes.csv'
    $rows = New-Object System.Collections.Generic.List[object]
    $unreadable = 0
    try {
        $files = @(Get-ChildItem -LiteralPath $folder -Recurse -File -Force -ErrorAction Stop)
        $entries = foreach ($file in $files) {
            $relative = $file.FullName.Substring($folder.Length + 1).Replace('/', '\')
            if ($relative -eq 'Hashes.csv') { continue }
            [pscustomobject]@{ Relative = $relative; File = $file }
        }
        # Ordinal order, so the list reads the same on every machine and culture.
        # [Array]::Sort is not used: PowerShell can pass it a converted copy of the array.
        $byPath = @{}
        $keys = New-Object System.Collections.Generic.List[string]
        foreach ($entry in @($entries)) {
            $byPath[$entry.Relative] = $entry
            $keys.Add($entry.Relative)
        }
        $keys.Sort([System.StringComparer]::Ordinal)
        foreach ($entry in @($keys | ForEach-Object { $byPath[$_] })) {
            $hash = ''
            $errorText = ''
            try {
                $hash = (Get-FileHash -LiteralPath $entry.File.FullName -Algorithm SHA256 -ErrorAction Stop).Hash
            }
            catch {
                $errorText = $_.Exception.Message
                $unreadable++
            }
            $rows.Add([pscustomobject][ordered]@{
                    Path             = $entry.Relative
                    Bytes            = $entry.File.Length
                    LastWriteTimeUtc = $entry.File.LastWriteTimeUtc.ToString('o', [System.Globalization.CultureInfo]::InvariantCulture)
                    SHA256           = $hash
                    Error            = $errorText
                })
        }
        Save-Csv -InputObject $rows.ToArray() -Path $hashPath -Columns 'Path', 'Bytes', 'LastWriteTimeUtc', 'SHA256', 'Error' | Out-Null
        $listHash = (Get-FileHash -LiteralPath $hashPath -Algorithm SHA256 -ErrorAction Stop).Hash
        $result = 'Success'
        if ($unreadable -gt 0) { $result = 'Partial' }
        return [pscustomobject]@{ Result = $result; Path = $hashPath; Files = $rows.Count; Unreadable = $unreadable; Sha256 = $listHash; Error = $null }
    }
    catch {
        Write-Warn -Message ('Hashes.csv could not be written: {0}' -f $_.Exception.Message)
        return [pscustomobject]@{ Result = 'Failed'; Path = $hashPath; Files = $rows.Count; Unreadable = $unreadable; Sha256 = $null; Error = $_.Exception.Message }
    }
}

function Export-RunArchive {
    <#
    .SYNOPSIS
        Zips the run folder to <run folder>.zip next to it. Never throws.
    .DESCRIPTION
        The zip holds the run folder itself as its top folder. An existing zip of the same
        name (from an earlier invocation) is replaced. The zip is written outside the run
        folder, so Hashes.csv inside it stays valid.
    .PARAMETER RunFolder
        Run folder.
    .PARAMETER DestinationPath
        Zip path. Default: <run folder>.zip.
    .OUTPUTS
        PSCustomObject with Result, Path, Bytes, Sha256, and Error.
    .EXAMPLE
        Export-RunArchive -RunFolder $runFolder
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][string]$RunFolder,
        [string]$DestinationPath
    )
    $folder = (Get-FullPath -Path $RunFolder).TrimEnd('\', '/')
    if (-not $DestinationPath) { $DestinationPath = $folder + '.zip' }
    $DestinationPath = Get-FullPath -Path $DestinationPath
    try {
        $inside = $DestinationPath.StartsWith($folder + '\', [System.StringComparison]::OrdinalIgnoreCase) -or
        $DestinationPath.StartsWith($folder + '/', [System.StringComparison]::OrdinalIgnoreCase)
        if ($inside) { throw 'The zip must be written outside the run folder.' }
        # VERIFY: Microsoft.PowerShell.Archive 1.0.1.0 (the 5.1 inbox version) writes entry names
        # with backslashes and cannot add files over 2 GB. Confirm the zip opens on the receiving side.
        Compress-Archive -LiteralPath $folder -DestinationPath $DestinationPath -CompressionLevel Optimal -Force -ErrorAction Stop
        $item = Get-Item -LiteralPath $DestinationPath -ErrorAction Stop
        $hash = (Get-FileHash -LiteralPath $DestinationPath -Algorithm SHA256 -ErrorAction Stop).Hash
        return [pscustomobject]@{ Result = 'Success'; Path = $DestinationPath; Bytes = $item.Length; Sha256 = $hash; Error = $null }
    }
    catch {
        Write-Warn -Message ('The zip could not be written: {0}' -f $_.Exception.Message)
        return [pscustomobject]@{ Result = 'Failed'; Path = $DestinationPath; Bytes = $null; Sha256 = $null; Error = $_.Exception.Message }
    }
}

#endregion
