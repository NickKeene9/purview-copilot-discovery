#Requires -Version 5.1
<#
.SYNOPSIS
    Findings engine: evaluates rules\findings.json against a run folder's raw CSV files and
    writes Findings.md and Findings.csv.

.DESCRIPTION
    Reads local files only and changes nothing in the tenant. Rule text is data: the engine
    never runs it. A rule is evaluated in one of three ways:
      - check: a simple expression (see ConvertFrom-CheckExpression), parsed by a fixed
        grammar and evaluated by comparing CSV cells in code. No script block is built from
        rule text and Invoke-Expression is never used.
      - function: a named check in lib\Checks.ps1, called through the literal switch in
        Get-NamedCheckOutcome. A name outside that switch is an error.
      - match 'none' with neither: fires when the source file has no rows.

    Each rule ends as Fired, NotFired, NotEvaluated (a source file is missing, for example
    because its section failed or was not run), or Error (the rule itself is invalid, or a
    column it reads is missing). One bad rule never stops the others.

    Sources are limited to <Section>/<File>.csv inside the run folder's raw folder, so a rule
    cannot make the engine read any other file.

    Requires lib\Common.psm1.
#>

Set-StrictMode -Version 2.0

. "$PSScriptRoot/Checks.ps1"

$script:Severities = @('High', 'Medium', 'Low', 'Info')
$script:SourcePattern = '^(Licensing|Purview|SharePoint|ContentExplorer|ActivityExplorer)/[A-Za-z0-9_]+\.csv$'
$script:IdPattern = '^[A-Z]{2,5}-[0-9]{3}$'
$script:ColumnPattern = '^[A-Za-z_][A-Za-z0-9_]*$'
$script:EvidenceLimitCsv = 50
$script:EvidenceLimitMarkdown = 25
$script:FindingColumns = @('Id', 'Severity', 'Status', 'Title', 'Source', 'EvidenceCount', 'Evidence', 'Detail', 'Impact', 'Recommendation', 'Phase')

#region Expressions

function ConvertFrom-CheckExpression {
    <#
    .SYNOPSIS
        Parses a check expression into OR groups of AND clauses. Throws on anything outside the grammar.
    .DESCRIPTION
        Grammar:
          expression := clause { (-and | -or) clause }
          clause     := Column operator value
          operator   := -eq -ne -gt -ge -lt -le -like -notlike -contains -notcontains
          value      := $true | $false | $null | number | 'text' | "text"
        -and binds tighter than -or. There are no parentheses, variables, or commands.
        In single-quoted text, '' stands for one quote. Double-quoted text is taken literally.
        Operator rules: $true, $false, and $null work with -eq and -ne only. -gt, -ge, -lt, and
        -le need a number. -like, -notlike, -contains, and -notcontains need text.
    .PARAMETER Expression
        Rule check text, for example "EnableAIPIntegration -eq $false".
    .EXAMPLE
        ConvertFrom-CheckExpression -Expression "Mode -like 'Test*' -and Enabled -eq `$true"
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Expression
    )
    $clauseRegex = New-Object System.Text.RegularExpressions.Regex -ArgumentList (
        '\G\s*(?<column>[A-Za-z_][A-Za-z0-9_]*)\s+(?<op>-(?:eq|ne|gt|ge|lt|le|like|notlike|contains|notcontains))\s+' +
        '(?<value>\$true\b|\$false\b|\$null\b|-?[0-9]+(?:\.[0-9]+)?(?![A-Za-z0-9_.])|''(?:[^'']|'''')*''|"[^"]*")'
    ), ([System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    $joinRegex = New-Object System.Text.RegularExpressions.Regex -ArgumentList '\G\s+(?<join>-and|-or)(?=\s)', ([System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    $endRegex = New-Object System.Text.RegularExpressions.Regex -ArgumentList '\G\s*$'

    if (-not $Expression.Trim()) { throw 'The check expression is empty.' }
    $groups = New-Object System.Collections.Generic.List[object]
    $current = New-Object System.Collections.Generic.List[object]
    $columns = New-Object System.Collections.Generic.List[string]
    $position = 0
    while ($true) {
        $clause = $clauseRegex.Match($Expression, $position)
        if (-not $clause.Success) {
            throw ('The check expression is not valid at position {0}: {1}' -f $position, $Expression.Substring($position).Trim())
        }
        $position = $clause.Index + $clause.Length
        $op = $clause.Groups['op'].Value.ToLowerInvariant()
        $raw = $clause.Groups['value'].Value
        $type = 'String'
        $value = $null
        switch -Regex ($raw) {
            '^\$true$' { $type = 'Bool'; $value = $true; break }
            '^\$false$' { $type = 'Bool'; $value = $false; break }
            '^\$null$' { $type = 'Null'; $value = $null; break }
            '^-?[0-9]' { $type = 'Number'; $value = [double]::Parse($raw, [System.Globalization.CultureInfo]::InvariantCulture); break }
            "^'" { $value = $raw.Substring(1, $raw.Length - 2).Replace("''", "'"); break }
            default { $value = $raw.Substring(1, $raw.Length - 2) }
        }
        if (($type -eq 'Bool' -or $type -eq 'Null') -and ($op -ne '-eq') -and ($op -ne '-ne')) {
            throw ('{0} can only be used with -eq or -ne: {1}' -f $raw, $clause.Value.Trim())
        }
        if (($op -in @('-gt', '-ge', '-lt', '-le')) -and ($type -ne 'Number')) {
            throw ('{0} needs a number: {1}' -f $op, $clause.Value.Trim())
        }
        if (($op -in @('-like', '-notlike', '-contains', '-notcontains')) -and ($type -ne 'String')) {
            throw ('{0} needs quoted text: {1}' -f $op, $clause.Value.Trim())
        }
        $column = $clause.Groups['column'].Value
        if (-not $columns.Contains($column)) { $columns.Add($column) }
        $current.Add([pscustomobject]@{ Column = $column; Operator = $op; Type = $type; Value = $value; Text = $clause.Value.Trim() })

        if ($endRegex.Match($Expression, $position).Success) { break }
        $join = $joinRegex.Match($Expression, $position)
        if (-not $join.Success) {
            throw ('Expected -and or -or at position {0}: {1}' -f $position, $Expression.Substring($position).Trim())
        }
        $position = $join.Index + $join.Length
        if ($join.Groups['join'].Value -ieq '-or') {
            $groups.Add($current.ToArray())
            $current = New-Object System.Collections.Generic.List[object]
        }
    }
    $groups.Add($current.ToArray())
    [pscustomobject]@{
        Text    = $Expression.Trim()
        Groups  = $groups.ToArray()
        Columns = $columns.ToArray()
    }
}

function Get-CellText {
    <#
    .SYNOPSIS
        Returns a row's cell as text. A missing column reads as empty text.
    .PARAMETER Row
        CSV row.
    .PARAMETER Column
        Column name.
    .EXAMPLE
        Get-CellText -Row $row -Column 'Mode'
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)]$Row,
        [Parameter(Mandatory = $true)][string]$Column
    )
    $property = $Row.PSObject.Properties[$Column]
    if ($null -eq $property -or $null -eq $property.Value) { return '' }
    return [string]$property.Value
}

function Test-CheckClause {
    <#
    .SYNOPSIS
        Evaluates one parsed clause against one CSV row.
    .DESCRIPTION
        Comparisons ignore case. A $true or $false clause reads the cell as a boolean; a cell
        that is not a boolean never equals either. A number clause reads the cell as a
        number; a cell that is not a number fails every comparison except -ne. -contains reads
        the cell as a '; '-joined list. Every -ne and -not operator is the opposite of its pair.
    .PARAMETER Row
        CSV row.
    .PARAMETER Clause
        One clause from ConvertFrom-CheckExpression.
    .EXAMPLE
        Test-CheckClause -Row $row -Clause $parsed.Groups[0][0]
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)]$Row,
        [Parameter(Mandatory = $true)]$Clause
    )
    $cell = Get-CellText -Row $Row -Column $Clause.Column
    $negate = ($Clause.Operator -eq '-ne') -or ($Clause.Operator -eq '-notlike') -or ($Clause.Operator -eq '-notcontains')
    $result = $false
    switch ($Clause.Type) {
        'Null' {
            $result = ($cell.Trim() -eq '')
        }
        'Bool' {
            $parsed = ConvertTo-BoolValue -Value $cell
            $result = ($null -ne $parsed) -and ($parsed -eq $Clause.Value)
        }
        'Number' {
            $number = 0.0
            $isNumber = [double]::TryParse($cell.Trim(), [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$number)
            if ($isNumber) {
                switch ($Clause.Operator) {
                    '-gt' { $result = ($number -gt $Clause.Value) }
                    '-ge' { $result = ($number -ge $Clause.Value) }
                    '-lt' { $result = ($number -lt $Clause.Value) }
                    '-le' { $result = ($number -le $Clause.Value) }
                    default { $result = ($number -eq $Clause.Value) }
                }
            }
        }
        default {
            switch ($Clause.Operator) {
                { $_ -eq '-like' -or $_ -eq '-notlike' } { $result = ($cell -like $Clause.Value) }
                { $_ -eq '-contains' -or $_ -eq '-notcontains' } { $result = (@(Get-TextList -Text $cell) -contains $Clause.Value) }
                default { $result = ($cell -eq $Clause.Value) }
            }
        }
    }
    if ($negate) { return (-not $result) }
    return [bool]$result
}

function Test-CheckExpression {
    <#
    .SYNOPSIS
        Evaluates a parsed expression against one CSV row: true when any OR group has every clause true.
    .PARAMETER Row
        CSV row.
    .PARAMETER Expression
        Output of ConvertFrom-CheckExpression.
    .EXAMPLE
        Test-CheckExpression -Row $row -Expression $parsed
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)]$Row,
        [Parameter(Mandatory = $true)]$Expression
    )
    foreach ($group in $Expression.Groups) {
        $all = $true
        foreach ($clause in @($group)) {
            if (-not (Test-CheckClause -Row $Row -Clause $clause)) { $all = $false; break }
        }
        if ($all) { return $true }
    }
    return $false
}

function ConvertTo-EvidenceLine {
    <#
    .SYNOPSIS
        Formats a row's evidence columns as 'Column: value, Column: value'.
    .PARAMETER Row
        CSV row.
    .PARAMETER Columns
        Columns to show.
    .EXAMPLE
        ConvertTo-EvidenceLine -Row $row -Columns 'Url', 'SharingCapability'
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)]$Row,
        [Parameter(Mandatory = $true)][string[]]$Columns
    )
    $parts = foreach ($column in $Columns) {
        $text = Get-CellText -Row $Row -Column $column
        if ($text -eq '') { $text = '(empty)' }
        '{0}: {1}' -f $column, $text
    }
    return (@($parts) -join ', ')
}

function Get-ExpressionOutcome {
    <#
    .SYNOPSIS
        Evaluates a check expression rule (or a match 'none' rule with no check) against its one source.
    .PARAMETER Rule
        Validated rule from Get-FindingRule.
    .PARAMETER Source
        Loaded source from Get-FindingSource.
    .EXAMPLE
        Get-ExpressionOutcome -Rule $rule -Source $source
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]$Rule,
        [Parameter(Mandatory = $true)]$Source
    )
    $rows = @($Source.Rows)
    $evidenceColumns = @($Rule.Evidence)

    if ($null -eq $Rule.Expression) {
        # match 'none' with no check: fires when the file has no rows.
        if ($rows.Count -eq 0) {
            return (Get-CheckOutcome -Fired $true -Evidence @(('{0} has no rows.' -f $Source.Source)))
        }
        return (Get-CheckOutcome -Fired $false -Detail ('{0} has {1} row(s).' -f $Source.Source, $rows.Count))
    }

    $missing = @($Rule.Expression.Columns + $evidenceColumns | Select-Object -Unique | Where-Object {
            (@($Source.Columns) -notcontains $_) -and (@($Rule.OptionalColumns) -notcontains $_)
        })
    if ($missing.Count -gt 0) { throw ('{0} has no column {1}.' -f $Source.Source, ($missing -join ', ')) }
    if ($evidenceColumns.Count -eq 0) { $evidenceColumns = @($Rule.Expression.Columns) }

    $matched = @($rows | Where-Object { Test-CheckExpression -Row $_ -Expression $Rule.Expression })
    if ($Rule.Match -eq 'none') {
        if ($matched.Count -gt 0) {
            return (Get-CheckOutcome -Fired $false -Detail ('{0} of {1} row(s) match: {2}' -f $matched.Count, $rows.Count, $Rule.Expression.Text))
        }
        $evidence = New-Object System.Collections.Generic.List[string]
        $evidence.Add(('No row in {0} matches: {1} ({2} row(s) checked).' -f $Source.Source, $Rule.Expression.Text, $rows.Count))
        foreach ($row in $rows) { $evidence.Add((ConvertTo-EvidenceLine -Row $row -Columns $evidenceColumns)) }
        return (Get-CheckOutcome -Fired $true -Evidence $evidence.ToArray())
    }
    if ($matched.Count -eq 0) {
        return (Get-CheckOutcome -Fired $false -Detail ('No row matches ({0} row(s) checked).' -f $rows.Count))
    }
    $lines = @($matched | ForEach-Object { ConvertTo-EvidenceLine -Row $_ -Columns $evidenceColumns })
    return (Get-CheckOutcome -Fired $true -Evidence $lines)
}

#endregion

#region Rules and sources

function Get-RuleText {
    <#
    .SYNOPSIS
        Reads one text field of a rule from the rules file, or empty text.
    .PARAMETER Item
        Rule object from the JSON.
    .PARAMETER Name
        Field name.
    .EXAMPLE
        Get-RuleText -Item $item -Name 'title'
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)]$Item,
        [Parameter(Mandatory = $true)][string]$Name
    )
    $value = Get-PropertyValue -InputObject $Item -Name $Name
    if ($null -eq $value) { return '' }
    return [string]$value
}

function Get-FindingRule {
    <#
    .SYNOPSIS
        Loads and validates the rules file. Invalid rules are returned with LoadError set, never dropped.
    .PARAMETER Path
        Path of rules\findings.json.
    .EXAMPLE
        $rules = Get-FindingRule -Path .\rules\findings.json
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][string]$Path
    )
    $document = [System.IO.File]::ReadAllText((Get-FullPath -Path $Path)) | ConvertFrom-Json
    $items = @()
    if ($null -ne $document.PSObject.Properties['rules']) { $items = @($document.rules) }
    if ($items.Count -eq 0) { throw ('{0} has no rules.' -f $Path) }

    $allowedFunctions = Get-CheckFunctionName
    $seen = @{}
    $index = 0
    foreach ($item in $items) {
        $index++
        $errors = New-Object System.Collections.Generic.List[string]
        $id = (Get-RuleText -Item $item -Name 'id')
        if (-not $id) { $id = 'RULE-{0}' -f $index; $errors.Add('id is missing.') }
        elseif ($id -notmatch $script:IdPattern) { $errors.Add(('id {0} does not look like ABC-001.' -f $id)) }
        if ($seen.ContainsKey($id)) { $errors.Add(('id {0} is used more than once.' -f $id)) }
        $seen[$id] = $true

        foreach ($field in @('title', 'impact', 'recommendation', 'phase')) {
            if (-not (Get-RuleText -Item $item -Name $field)) { $errors.Add(('{0} is missing.' -f $field)) }
        }
        $severity = (Get-RuleText -Item $item -Name 'severity')
        $canonical = @($script:Severities | Where-Object { $_ -ieq $severity })
        if ($canonical.Count -eq 0) { $errors.Add(('severity must be one of {0}.' -f ($script:Severities -join ', '))) }
        else { $severity = $canonical[0] }

        $sources = @(@(Get-PropertyValue -InputObject $item -Name 'source') | Where-Object { $null -ne $_ } | ForEach-Object { [string]$_ })
        if ($sources.Count -eq 0) { $errors.Add('source is missing.') }
        foreach ($source in $sources) {
            if ($source -notmatch $script:SourcePattern) { $errors.Add(('source {0} must be <Section>/<File>.csv.' -f $source)) }
        }

        $check = (Get-RuleText -Item $item -Name 'check')
        $function = (Get-RuleText -Item $item -Name 'function')
        $match = (Get-RuleText -Item $item -Name 'match')
        if (-not $match) { $match = 'any' }
        $match = $match.ToLowerInvariant()
        $expression = $null
        if ($check -and $function) { $errors.Add('use either check or function, not both.') }
        if ($function) {
            if ($allowedFunctions -notcontains $function) { $errors.Add(('function {0} is not a check in lib/Checks.ps1.' -f $function)) }
            if ($match -ne 'any') { $errors.Add('match applies to check rules only.') }
        }
        else {
            if (@('any', 'none') -notcontains $match) { $errors.Add('match must be any or none.') }
            if ($sources.Count -gt 1) { $errors.Add('a check rule reads one source.') }
            if ($check) {
                try { $expression = ConvertFrom-CheckExpression -Expression $check }
                catch { $errors.Add($_.Exception.Message) }
            }
            elseif ($match -ne 'none') {
                $errors.Add('give a check, a function, or match none.')
            }
        }

        $evidence = @(@(Get-PropertyValue -InputObject $item -Name 'evidence') | Where-Object { $null -ne $_ } | ForEach-Object { [string]$_ })
        $optional = @(@(Get-PropertyValue -InputObject $item -Name 'optionalColumns') | Where-Object { $null -ne $_ } | ForEach-Object { [string]$_ })
        foreach ($column in @($evidence + $optional)) {
            if ($column -notmatch $script:ColumnPattern) { $errors.Add(('column name {0} is not valid.' -f $column)) }
        }

        $loadError = $null
        if ($errors.Count -gt 0) { $loadError = $errors -join ' ' }
        [pscustomobject]@{
            Id              = $id
            Title           = (Get-RuleText -Item $item -Name 'title')
            Severity        = $severity
            Sources         = [string[]]$sources
            Check           = $check
            Expression      = $expression
            Function        = $function
            Match           = $match
            Evidence        = [string[]]$evidence
            OptionalColumns = [string[]]$optional
            Parameters      = Get-PropertyValue -InputObject $item -Name 'parameters'
            Impact          = (Get-RuleText -Item $item -Name 'impact')
            Recommendation  = (Get-RuleText -Item $item -Name 'recommendation')
            Phase           = (Get-RuleText -Item $item -Name 'phase')
            LoadError       = $loadError
        }
    }
}

function ConvertFrom-CsvHeaderLine {
    <#
    .SYNOPSIS
        Splits a CSV header line into column names, honoring double quotes.
    .PARAMETER Line
        First line of a CSV file.
    .EXAMPLE
        ConvertFrom-CsvHeaderLine -Line '"Name","Mode"'
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowEmptyString()][string]$Line
    )
    if (-not $Line) { return }
    foreach ($match in [regex]::Matches($Line, '(?:^|,)(?:"((?:[^"]|"")*)"|([^,]*))')) {
        if ($match.Groups[1].Success) { $match.Groups[1].Value.Replace('""', '"') }
        else { $match.Groups[2].Value.Trim() }
    }
}

function Get-FindingSource {
    <#
    .SYNOPSIS
        Loads one source CSV from the run folder, with a per-run cache.
    .DESCRIPTION
        Returns Source, Path, Found, Rows, Columns, and Reason. When the file is missing,
        Reason names the section's result from status\<Section>.json if there is one.
    .PARAMETER Context
        Output of Get-FindingContext.
    .PARAMETER Source
        '<Section>/<File>.csv'.
    .EXAMPLE
        Get-FindingSource -Context $context -Source 'Purview/Labels.csv'
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]$Context,
        [Parameter(Mandatory = $true)][string]$Source
    )
    if ($Context.Cache.ContainsKey($Source)) { return $Context.Cache[$Source] }
    if ($Source -notmatch $script:SourcePattern) { throw ('Source {0} is not <Section>/<File>.csv.' -f $Source) }
    $section = $Source.Substring(0, $Source.IndexOf('/'))
    $file = $Source.Substring($Source.IndexOf('/') + 1)
    $path = Join-Path -Path (Join-Path -Path $Context.RawPath -ChildPath $section) -ChildPath $file

    $entry = [pscustomobject]@{ Source = $Source; Path = $path; Found = $false; Rows = @(); Columns = @(); Reason = '' }
    if (Test-Path -LiteralPath $path -PathType Leaf) {
        $text = [System.IO.File]::ReadAllText($path).TrimStart([char]0xFEFF)
        $firstLine = ($text -split "`r?`n", 2)[0]
        $entry.Columns = [string[]]@(ConvertFrom-CsvHeaderLine -Line $firstLine)
        $entry.Rows = @(Import-Csv -LiteralPath $path -Encoding UTF8)
        $entry.Found = $true
    }
    else {
        $result = $null
        $statusPath = Join-Path -Path $Context.StatusPath -ChildPath ($section + '.json')
        if (Test-Path -LiteralPath $statusPath -PathType Leaf) {
            try { $result = (Get-Content -LiteralPath $statusPath -Raw -Encoding UTF8 | ConvertFrom-Json).Result }
            catch { $result = $null }
        }
        if ($result) { $entry.Reason = ('raw/{0} not found (section {1}: {2}).' -f $Source, $section, $result) }
        else { $entry.Reason = ('raw/{0} not found (section {1} was not run).' -f $Source, $section) }
    }
    $Context.Cache[$Source] = $entry
    return $entry
}

function Get-FindingContext {
    <#
    .SYNOPSIS
        Builds the read context for one run folder.
    .PARAMETER RunFolder
        Run folder.
    .EXAMPLE
        $context = Get-FindingContext -RunFolder $runFolder
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][string]$RunFolder
    )
    $full = Get-FullPath -Path $RunFolder
    [pscustomobject]@{
        RunFolder  = $full
        RawPath    = Join-Path -Path $full -ChildPath 'raw'
        StatusPath = Join-Path -Path $full -ChildPath 'status'
        Cache      = @{}
    }
}

#endregion

#region Evaluation

function Get-SeverityRank {
    <#
    .SYNOPSIS
        Sort rank of a severity: High 0, Medium 1, Low 2, Info 3, anything else 4.
    .PARAMETER Severity
        Severity name.
    .EXAMPLE
        Get-SeverityRank -Severity 'High'
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [AllowEmptyString()][string]$Severity
    )
    $rank = [array]::IndexOf($script:Severities, $Severity)
    if ($rank -lt 0) { return 4 }
    return $rank
}

function Get-FindingResult {
    <#
    .SYNOPSIS
        Evaluates every rule against a run folder and returns one result per rule.
    .DESCRIPTION
        Never throws for a single rule: a rule that fails to load or evaluate is returned with
        Status Error and the reason. Results are sorted by severity, then id.
    .PARAMETER RunFolder
        Run folder that holds raw\ and status\.
    .PARAMETER RulesPath
        rules\findings.json. Default: the repo's rules file.
    .EXAMPLE
        $results = Get-FindingResult -RunFolder 'C:\Output\contoso_20260101-0900'
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][string]$RunFolder,
        [string]$RulesPath = (Join-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -ChildPath 'rules/findings.json')
    )
    $context = Get-FindingContext -RunFolder $RunFolder
    $results = foreach ($rule in @(Get-FindingRule -Path $RulesPath)) {
        $status = 'Error'
        $outcome = $null
        $reason = ''
        if ($rule.LoadError) {
            $reason = 'Invalid rule: {0}' -f $rule.LoadError
        }
        else {
            try {
                $sources = @{}
                $missing = New-Object System.Collections.Generic.List[string]
                foreach ($name in $rule.Sources) {
                    $entry = Get-FindingSource -Context $context -Source $name
                    if (-not $entry.Found) { $missing.Add($entry.Reason) }
                    $sources[$name] = $entry
                }
                if ($missing.Count -gt 0) {
                    $status = 'NotEvaluated'
                    $reason = $missing -join ' '
                }
                else {
                    if ($rule.Function) {
                        $outcome = Get-NamedCheckOutcome -Name $rule.Function -Sources $sources -Parameters $rule.Parameters
                    }
                    else {
                        $outcome = Get-ExpressionOutcome -Rule $rule -Source $sources[$rule.Sources[0]]
                    }
                    # Detail says what was checked, so it is kept only for a rule that did not fire.
                    if ($outcome.Fired) {
                        $status = 'Fired'
                        $reason = '{0} evidence item(s).' -f @($outcome.Evidence).Count
                    }
                    else {
                        $status = 'NotFired'
                        $reason = $outcome.Detail
                    }
                }
            }
            catch {
                $status = 'Error'
                $reason = 'Could not evaluate: {0}' -f $_.Exception.Message
            }
        }
        $evidence = @()
        if (($null -ne $outcome) -and $outcome.Fired) { $evidence = @($outcome.Evidence) }
        [pscustomobject]@{
            Id             = $rule.Id
            Severity       = $rule.Severity
            Status         = $status
            Title          = $rule.Title
            Source         = ($rule.Sources | ForEach-Object { 'raw/' + $_ }) -join '; '
            Evidence       = [string[]]$evidence
            Detail         = $reason
            Impact         = $rule.Impact
            Recommendation = $rule.Recommendation
            Phase          = $rule.Phase
            Rank           = Get-SeverityRank -Severity $rule.Severity
        }
    }
    @($results) | Sort-Object -Property Rank, Id
}

#endregion

#region Reports

function ConvertTo-MarkdownText {
    <#
    .SYNOPSIS
        Escapes tenant data for Markdown, so values cannot add formatting, links, or HTML.
    .PARAMETER Text
        Text to escape.
    .EXAMPLE
        ConvertTo-MarkdownText -Text 'adele.vance_fabrikam.com#EXT#@contoso.onmicrosoft.com'
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowNull()][AllowEmptyString()][string]$Text
    )
    if ($null -eq $Text) { return '' }
    # Brackets are escaped, so no link can form, and < > are escaped, so no HTML can form.
    $escaped = [regex]::Replace($Text, '([\\`*_{}\[\]<>|~])', '\$1')
    return ($escaped -replace "[`r`n]+", ' ')
}

function Get-FindingCountRow {
    <#
    .SYNOPSIS
        Counts results by severity for fired findings, plus not evaluated and error totals.
    .PARAMETER Results
        Output of Get-FindingResult.
    .EXAMPLE
        Get-FindingCountRow -Results $results
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()][AllowEmptyCollection()][object[]]$Results
    )
    $all = @($Results | Where-Object { $null -ne $_ })
    foreach ($severity in $script:Severities) {
        [pscustomobject]@{ Name = $severity; Count = @($all | Where-Object { $_.Status -eq 'Fired' -and $_.Severity -eq $severity }).Count }
    }
    [pscustomobject]@{ Name = 'Not evaluated'; Count = @($all | Where-Object { $_.Status -eq 'NotEvaluated' }).Count }
    [pscustomobject]@{ Name = 'Rule errors'; Count = @($all | Where-Object { $_.Status -eq 'Error' }).Count }
    [pscustomobject]@{ Name = 'Did not fire'; Count = @($all | Where-Object { $_.Status -eq 'NotFired' }).Count }
}

function ConvertTo-FindingMarkdown {
    <#
    .SYNOPSIS
        Builds the Findings.md text from the template and the results.
    .DESCRIPTION
        The template's placeholders are {{TenantName}}, {{GeneratedUtc}}, {{SummaryTable}},
        {{Findings}}, {{NotEvaluated}}, and {{NotFired}}. They are replaced as plain text.
    .PARAMETER Results
        Output of Get-FindingResult.
    .PARAMETER TenantName
        Tenant name for the heading.
    .PARAMETER TemplatePath
        templates\Findings.md.template.
    .PARAMETER GeneratedUtc
        Timestamp text for the report.
    .EXAMPLE
        ConvertTo-FindingMarkdown -Results $results -TenantName contoso -TemplatePath .\templates\Findings.md.template -GeneratedUtc (Get-UtcTimestamp)
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowNull()][AllowEmptyCollection()][object[]]$Results,
        [Parameter(Mandatory = $true)][string]$TenantName,
        [Parameter(Mandatory = $true)][string]$TemplatePath,
        [Parameter(Mandatory = $true)][string]$GeneratedUtc
    )
    $all = @($Results | Where-Object { $null -ne $_ })
    $nl = "`n"

    $summary = New-Object System.Collections.Generic.List[string]
    $summary.Add('| Result | Count |')
    $summary.Add('|---|---|')
    foreach ($row in @(Get-FindingCountRow -Results $all)) { $summary.Add(('| {0} | {1} |' -f $row.Name, $row.Count)) }

    $sections = New-Object System.Collections.Generic.List[string]
    foreach ($severity in $script:Severities) {
        $fired = @($all | Where-Object { $_.Status -eq 'Fired' -and $_.Severity -eq $severity })
        if ($fired.Count -eq 0) { continue }
        $sections.Add(('## {0} ({1})' -f $severity, $fired.Count))
        $sections.Add('')
        foreach ($finding in $fired) {
            $sections.Add(('### {0}: {1}' -f $finding.Id, $finding.Title))
            $sections.Add('')
            $sections.Add(('- **Severity:** {0}' -f $finding.Severity))
            $sections.Add(('- **Source:** {0}' -f (ConvertTo-MarkdownText -Text $finding.Source)))
            $sections.Add(('- **Phase:** {0}' -f $finding.Phase))
            $sections.Add('')
            $sections.Add('**Evidence**')
            $sections.Add('')
            $evidence = @($finding.Evidence)
            foreach ($line in @($evidence | Select-Object -First $script:EvidenceLimitMarkdown)) {
                $sections.Add(('- {0}' -f (ConvertTo-MarkdownText -Text $line)))
            }
            if ($evidence.Count -gt $script:EvidenceLimitMarkdown) {
                $sections.Add(('- ...and {0} more (see Findings.csv and {1}).' -f ($evidence.Count - $script:EvidenceLimitMarkdown), (ConvertTo-MarkdownText -Text $finding.Source)))
            }
            $sections.Add('')
            $sections.Add(('**Impact:** {0}' -f $finding.Impact))
            $sections.Add('')
            $sections.Add(('**Recommendation:** {0}' -f $finding.Recommendation))
            $sections.Add('')
        }
    }
    if ($sections.Count -eq 0) { $sections.Add('No findings fired.') }

    $notEvaluated = @($all | Where-Object { $_.Status -eq 'NotEvaluated' -or $_.Status -eq 'Error' })
    $notEvaluatedLines = New-Object System.Collections.Generic.List[string]
    if ($notEvaluated.Count -eq 0) { $notEvaluatedLines.Add('Every rule was evaluated.') }
    foreach ($item in $notEvaluated) {
        $label = 'not evaluated'
        if ($item.Status -eq 'Error') { $label = 'rule error' }
        $notEvaluatedLines.Add(('- {0} ({1}, {2}): {3} {4}' -f $item.Id, $item.Severity, $label, $item.Title, (ConvertTo-MarkdownText -Text $item.Detail)))
    }

    $notFired = @($all | Where-Object { $_.Status -eq 'NotFired' })
    $notFiredLines = New-Object System.Collections.Generic.List[string]
    if ($notFired.Count -eq 0) { $notFiredLines.Add('None.') }
    foreach ($item in $notFired) {
        $notFiredLines.Add(('- {0} ({1}): {2}. {3}' -f $item.Id, $item.Severity, $item.Title, (ConvertTo-MarkdownText -Text $item.Detail)))
    }

    $template = [System.IO.File]::ReadAllText((Get-FullPath -Path $TemplatePath)).TrimStart([char]0xFEFF) -replace "`r`n", "`n"
    $text = $template.Replace('{{TenantName}}', (ConvertTo-MarkdownText -Text $TenantName))
    $text = $text.Replace('{{GeneratedUtc}}', $GeneratedUtc)
    $text = $text.Replace('{{SummaryTable}}', ($summary -join $nl))
    $text = $text.Replace('{{Findings}}', (($sections -join $nl).TrimEnd()))
    $text = $text.Replace('{{NotEvaluated}}', ($notEvaluatedLines -join $nl))
    $text = $text.Replace('{{NotFired}}', ($notFiredLines -join $nl))
    return $text
}

function ConvertTo-FindingCsvRow {
    <#
    .SYNOPSIS
        Builds Findings.csv rows: one per rule, with evidence joined by ' | '.
    .PARAMETER Results
        Output of Get-FindingResult.
    .EXAMPLE
        ConvertTo-FindingCsvRow -Results $results
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()][AllowEmptyCollection()][object[]]$Results
    )
    foreach ($item in @($Results | Where-Object { $null -ne $_ })) {
        $evidence = @($item.Evidence)
        $shown = @($evidence | Select-Object -First $script:EvidenceLimitCsv)
        if ($evidence.Count -gt $script:EvidenceLimitCsv) { $shown += ('...and {0} more' -f ($evidence.Count - $script:EvidenceLimitCsv)) }
        [pscustomobject][ordered]@{
            Id             = $item.Id
            Severity       = $item.Severity
            Status         = $item.Status
            Title          = $item.Title
            Source         = $item.Source
            EvidenceCount  = $evidence.Count
            Evidence       = ($shown -join ' | ')
            Detail         = $item.Detail
            Impact         = $item.Impact
            Recommendation = $item.Recommendation
            Phase          = $item.Phase
        }
    }
}

function Export-FindingReport {
    <#
    .SYNOPSIS
        Evaluates the rules against a run folder and writes Findings.md and Findings.csv to it.
    .DESCRIPTION
        Writes local files only. Returns the results so the caller can print counts.
    .PARAMETER RunFolder
        Run folder.
    .PARAMETER TenantName
        Tenant name for the report heading.
    .PARAMETER RulesPath
        rules\findings.json. Default: the repo's rules file.
    .PARAMETER TemplatePath
        templates\Findings.md.template. Default: the repo's template.
    .EXAMPLE
        $results = Export-FindingReport -RunFolder $runFolder -TenantName contoso
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][string]$RunFolder,
        [Parameter(Mandatory = $true)][string]$TenantName,
        [string]$RulesPath = (Join-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -ChildPath 'rules/findings.json'),
        [string]$TemplatePath = (Join-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -ChildPath 'templates/Findings.md.template')
    )
    $results = @(Get-FindingResult -RunFolder $RunFolder -RulesPath $RulesPath)
    $full = Get-FullPath -Path $RunFolder
    $markdown = ConvertTo-FindingMarkdown -Results $results -TenantName $TenantName -TemplatePath $TemplatePath -GeneratedUtc (Get-UtcTimestamp)
    Save-Text -InputObject @($markdown.TrimEnd()) -Path (Join-Path -Path $full -ChildPath 'Findings.md') | Out-Null
    Save-Csv -InputObject @(ConvertTo-FindingCsvRow -Results $results) -Path (Join-Path -Path $full -ChildPath 'Findings.csv') -Columns $script:FindingColumns | Out-Null
    foreach ($item in $results) { $item }
}

#endregion

Export-ModuleMember -Function @(
    'ConvertFrom-CheckExpression',
    'Test-CheckClause',
    'Test-CheckExpression',
    'Get-ExpressionOutcome',
    'Get-FindingRule',
    'ConvertFrom-CsvHeaderLine',
    'Get-FindingSource',
    'Get-FindingContext',
    'Get-SeverityRank',
    'Get-FindingResult',
    'ConvertTo-MarkdownText',
    'Get-FindingCountRow',
    'ConvertTo-FindingMarkdown',
    'ConvertTo-FindingCsvRow',
    'Export-FindingReport',
    'Get-CheckOutcome',
    'Get-CheckFunctionName',
    'Get-NamedCheckOutcome',
    'Get-TextList',
    'Get-TextGuid'
)
