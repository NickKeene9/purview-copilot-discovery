#Requires -Version 5.1
<#
.SYNOPSIS
    Findings engine: evaluates rules\findings.json against a run folder's raw CSV files and
    writes Findings.md, Findings.csv, and findings\<RuleId>.csv.

.DESCRIPTION
    Reads local files only and changes nothing in the tenant. Rule text is data: the engine
    never runs it. A rule is evaluated in one of three ways:
      - check: a simple expression (see ConvertFrom-CheckExpression), parsed by a fixed
        grammar and evaluated by comparing CSV cells in code. No script block is built from
        rule text and Invoke-Expression is never used.
      - function: a named check in lib\Checks.ps1, called through the literal switch in
        Get-NamedCheckOutcome. A name outside that switch is an error.
      - match 'none' with neither: fires when the source file has no rows.

    Each rule ends as one of:
      Fired         the check found a problem (shown as Issue)
      NotFired      the check ran and found no problem (shown as Pass)
      NotLicensed   the tenant's licenses do not include what the check needs: the rule's
                    capability is not available in raw\Licensing\Capabilities.csv, or a source
                    data point was recorded NotLicensed (shown as Not licensed)
      NotEvaluated  a source was not collected: its data point failed, or its section failed
                    or was not run (shown as Not checked)
      Error         the rule itself is invalid, or a column it reads is missing (shown as Not checked)
    One bad rule never stops the others.

    The section status is trusted before the file: a data point recorded as failed makes the
    rule NotEvaluated even if an older file is still on disk.

    Sources are limited to <Section>/<File>.csv inside the run folder's raw folder, so a rule
    cannot make the engine read any other file.

    Requires lib\Common.psm1.
#>

Set-StrictMode -Version 2.0

. "$PSScriptRoot/Checks.ps1"

$script:Severities = @('High', 'Medium', 'Low', 'Info')
$script:Areas = @('Licensing', 'Audit', 'Labels', 'DLP', 'SharePoint', 'Retention', 'Identity')
$script:Efforts = @('Quick', 'Moderate', 'Project')
$script:SourcePattern = '^(Licensing|Purview|SharePoint|ContentExplorer|ActivityExplorer|Joined|Imports)/[A-Za-z0-9_]+\.csv$'
$script:IdPattern = '^[A-Z]{2,5}-[0-9]{3}$'
$script:ColumnPattern = '^[A-Za-z_][A-Za-z0-9_]*$'
$script:CapabilityPattern = '^[A-Za-z][A-Za-z0-9]*$'
# Inline evidence (Findings.csv Evidence column) stops after this many items. The full list is in
# findings\<RuleId>.csv and on the Evidence sheet of Findings.xlsx.
$script:EvidenceInlineLimit = 10
$script:FindingColumns = @('Id', 'Severity', 'Area', 'Status', 'DisplayStatus', 'Title', 'Found', 'Effort', 'Source', 'EvidenceCount', 'Evidence', 'Detail', 'Impact', 'Fix', 'Command', 'Capability', 'Phase')
$script:EvidenceColumns = @('RuleId', 'Finding', 'Item', 'Detail')
$script:DisplayStatus = @{ Fired = 'Issue'; NotFired = 'Pass'; NotLicensed = 'Not licensed'; NotEvaluated = 'Not checked'; Error = 'Not checked' }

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

function Get-ExpressionEvidence {
    <#
    .SYNOPSIS
        Builds one evidence item from a row: Item is the item column, Detail lists the other
        evidence columns as 'Column: value'.
    .PARAMETER Row
        CSV row.
    .PARAMETER ItemColumn
        Column shown as the item.
    .PARAMETER Columns
        Evidence columns.
    .PARAMETER NameItem
        Show the item as 'Column: value'. Used for one-row settings files (a rule with no
        item column), where the value alone, such as False, says nothing.
    .EXAMPLE
        Get-ExpressionEvidence -Row $row -ItemColumn 'Url' -Columns 'Url', 'SharingCapability'
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]$Row,
        [Parameter(Mandatory = $true)][string]$ItemColumn,
        [AllowEmptyCollection()][string[]]$Columns = @(),
        [switch]$NameItem
    )
    $parts = foreach ($column in @($Columns | Where-Object { $_ -ne $ItemColumn })) {
        $text = Get-CellText -Row $Row -Column $column
        if ($text -eq '') { $text = '(empty)' }
        '{0}: {1}' -f $column, $text
    }
    $item = Get-CellText -Row $Row -Column $ItemColumn
    if ($item -eq '') { $item = '(empty)' }
    if ($NameItem) { $item = '{0}: {1}' -f $ItemColumn, $item }
    Get-EvidenceItem -Item $item -Detail (@($parts) -join ', ')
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
        if ($rows.Count -eq 0) { return (Get-CheckOutcome -Fired $true -Evidence @(Get-EvidenceItem -Item ('raw/{0}' -f $Source.Source) -Detail 'No rows') -Rows 0) }
        return (Get-CheckOutcome -Fired $false -Rows $rows.Count -Detail ('{0} has {1} row(s).' -f $Source.Source, $rows.Count))
    }

    $missing = @($Rule.Expression.Columns + $evidenceColumns + @($Rule.Item | Where-Object { $_ }) | Select-Object -Unique | Where-Object {
            (@($Source.Columns) -notcontains $_) -and (@($Rule.OptionalColumns) -notcontains $_)
        })
    if ($missing.Count -gt 0) { throw ('{0} has no column {1}.' -f $Source.Source, ($missing -join ', ')) }
    if ($evidenceColumns.Count -eq 0) { $evidenceColumns = @($Rule.Expression.Columns) }
    $itemColumn = $Rule.Item
    $nameItem = $false
    if (-not $itemColumn) { $itemColumn = $evidenceColumns[0]; $nameItem = $true }

    $matched = @($rows | Where-Object { Test-CheckExpression -Row $_ -Expression $Rule.Expression })
    if ($Rule.Match -eq 'none') {
        if ($matched.Count -gt 0) {
            return (Get-CheckOutcome -Fired $false -Rows $rows.Count -Detail ('{0} of {1} row(s) match: {2}' -f $matched.Count, $rows.Count, $Rule.Expression.Text))
        }
        if ($rows.Count -eq 0) {
            return (Get-CheckOutcome -Fired $true -Evidence @(Get-EvidenceItem -Item ('raw/{0}' -f $Source.Source) -Detail 'No rows') -Rows 0)
        }
        $evidence = @($rows | ForEach-Object { Get-ExpressionEvidence -Row $_ -ItemColumn $itemColumn -Columns $evidenceColumns -NameItem:$nameItem })
        $first = $null
        if ($rows.Count -gt 0) { $first = $rows[0] }
        return (Get-CheckOutcome -Fired $true -Evidence $evidence -Rows $rows.Count -FirstRow $first)
    }
    if ($matched.Count -eq 0) {
        return (Get-CheckOutcome -Fired $false -Rows $rows.Count -Detail ('No row matches ({0} row(s) checked).' -f $rows.Count))
    }
    $items = @($matched | ForEach-Object { Get-ExpressionEvidence -Row $_ -ItemColumn $itemColumn -Columns $evidenceColumns -NameItem:$nameItem })
    return (Get-CheckOutcome -Fired $true -Evidence $items -Rows $rows.Count -FirstRow $matched[0])
}

function ConvertTo-FindingText {
    <#
    .SYNOPSIS
        Fills a rule's found template from an outcome: the one-line "What we found".
    .DESCRIPTION
        Placeholders: {count} (evidence items, or the check's count), {rows} (rows checked),
        {s} ('' for one, 's' otherwise), {ies} ('y' for one, 'ies' otherwise), {item} and
        {detail} (the first evidence item), {summary} (the check's summary), and {Column}
        for a cell of the first matching row. An unknown placeholder is left blank. With no
        template: the first item and detail for one item, else '<count> items; see Evidence'.
    .PARAMETER Template
        The rule's found text.
    .PARAMETER Outcome
        Outcome from a check.
    .EXAMPLE
        ConvertTo-FindingText -Template '{count} site{s} with no owner; see Evidence' -Outcome $outcome
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowEmptyString()][string]$Template,
        [Parameter(Mandatory = $true)]$Outcome
    )
    $items = @($Outcome.Evidence)
    $count = [int]$Outcome.Count
    $first = $null
    if ($items.Count -gt 0) { $first = $items[0] }
    if (-not $Template) {
        if (($count -eq 1) -and ($null -ne $first)) {
            if ($first.Detail) { return ('{0}: {1}' -f $first.Item, $first.Detail) }
            return [string]$first.Item
        }
        if ($Outcome.Summary) { return [string]$Outcome.Summary }
        return ('{0} items; see Evidence' -f $count)
    }
    $values = @{
        count   = [string]$count
        rows    = ''
        s       = 's'
        ies     = 'ies'
        item    = ''
        detail  = ''
        summary = [string]$Outcome.Summary
    }
    if ([int]$Outcome.Rows -ge 0) { $values['rows'] = [string]$Outcome.Rows }
    if ($count -eq 1) { $values['s'] = ''; $values['ies'] = 'y' }
    if ($null -ne $first) { $values['item'] = [string]$first.Item; $values['detail'] = [string]$first.Detail }
    $row = $Outcome.FirstRow
    $evaluator = {
        param($match)
        $name = $match.Groups[1].Value
        if ($values.ContainsKey($name)) { return $values[$name] }
        if ($null -ne $row) { return (Get-CellText -Row $row -Column $name) }
        return ''
    }
    return [regex]::Replace($Template, '\{([A-Za-z_][A-Za-z0-9_]*)\}', [System.Text.RegularExpressions.MatchEvaluator]$evaluator)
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
    .DESCRIPTION
        Required fields: id, title, severity, area, effort, source, impact, fix, and a check, a
        function, or match none. Optional: evidence, item, optionalColumns, parameters, found,
        pass, command, capability, phase. See docs\AddingRules.md.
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
    $capabilities = @(Get-LicenseMap | ForEach-Object { $_.Name })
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

        foreach ($field in @('title', 'impact', 'fix')) {
            if (-not (Get-RuleText -Item $item -Name $field)) { $errors.Add(('{0} is missing.' -f $field)) }
        }
        $severity = (Get-RuleText -Item $item -Name 'severity')
        $canonical = @($script:Severities | Where-Object { $_ -ieq $severity })
        if ($canonical.Count -eq 0) { $errors.Add(('severity must be one of {0}.' -f ($script:Severities -join ', '))) }
        else { $severity = $canonical[0] }
        $area = (Get-RuleText -Item $item -Name 'area')
        $canonicalArea = @($script:Areas | Where-Object { $_ -ieq $area })
        if ($canonicalArea.Count -eq 0) { $errors.Add(('area must be one of {0}.' -f ($script:Areas -join ', '))) }
        else { $area = $canonicalArea[0] }
        $effort = (Get-RuleText -Item $item -Name 'effort')
        $canonicalEffort = @($script:Efforts | Where-Object { $_ -ieq $effort })
        if ($canonicalEffort.Count -eq 0) { $errors.Add(('effort must be one of {0}.' -f ($script:Efforts -join ', '))) }
        else { $effort = $canonicalEffort[0] }
        $capability = (Get-RuleText -Item $item -Name 'capability')
        if ($capability -and (($capability -notmatch $script:CapabilityPattern) -or ($capabilities -notcontains $capability))) {
            $errors.Add(('capability {0} is not in rules/license-map.json.' -f $capability))
        }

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
        $itemColumn = (Get-RuleText -Item $item -Name 'item')
        foreach ($column in @($evidence + $optional + @($itemColumn | Where-Object { $_ }))) {
            if ($column -notmatch $script:ColumnPattern) { $errors.Add(('column name {0} is not valid.' -f $column)) }
        }

        $loadError = $null
        if ($errors.Count -gt 0) { $loadError = $errors -join ' ' }
        [pscustomobject]@{
            Id              = $id
            Title           = (Get-RuleText -Item $item -Name 'title')
            Severity        = $severity
            Area            = $area
            Effort          = $effort
            Sources         = [string[]]$sources
            Check           = $check
            Expression      = $expression
            Function        = $function
            Match           = $match
            Evidence        = [string[]]$evidence
            Item            = $itemColumn
            OptionalColumns = [string[]]$optional
            Parameters      = Get-PropertyValue -InputObject $item -Name 'parameters'
            Found           = (Get-RuleText -Item $item -Name 'found')
            Pass            = (Get-RuleText -Item $item -Name 'pass')
            Impact          = (Get-RuleText -Item $item -Name 'impact')
            Fix             = (Get-RuleText -Item $item -Name 'fix')
            Command         = (Get-RuleText -Item $item -Name 'command')
            Capability      = $capability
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
        Loads one source CSV from the run folder, with a per-run cache, after checking the
        section status for the data point that writes it.
    .DESCRIPTION
        Returns Source, Path, State, Rows, Columns, Reason, and PointName. State is:
          Found        the file was read
          NotLicensed  its data point was recorded NotLicensed
          Failed       its data point failed (the file is not read, even if an old copy exists)
          Missing      no file, and no data point says why
        Reason is a plain sentence for the report.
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
    $display = 'raw\{0}\{1}' -f $section, $file

    if (-not $Context.Status.ContainsKey($section)) {
        $Context.Status[$section] = Read-SectionStatus -OutputPath $Context.RunFolder -Section $section -WarningAction SilentlyContinue
    }
    $status = $Context.Status[$section]
    $point = Get-DataPointForFile -Status $status -Section $section -File $file
    $pointResult = ''
    $pointName = ''
    if ($null -ne $point) {
        $pointResult = [string](Get-PropertyValue -InputObject $point -Name 'Result')
        $pointName = [string](Get-PropertyValue -InputObject $point -Name 'Name')
    }
    $step = 'the {0} section' -f $section
    $rerun = 'Rerun the {0} section with -Section {0} -ResumeFolder <this folder>.' -f $section
    if ($section -eq 'Joined') {
        $step = 'the join step'
        $rerun = 'Rerun the SharePoint and Licensing sections, or rebuild with -ReportOnly.'
    }
    elseif ($section -eq 'Imports') {
        $step = 'the imported SharePoint Advanced Management reports'
        $rerun = 'Fix the file named in raw\Imports\ReportFiles.csv and status\Imports.json, then rebuild with -ReportOnly.'
    }

    $entry = [pscustomobject]@{ Source = $Source; Path = $path; State = 'Missing'; Rows = @(); Columns = @(); Reason = ''; PointName = $pointName }
    if ($pointResult -eq 'NotLicensed') {
        $entry.State = 'NotLicensed'
        $entry.Reason = ('This tenant''s licenses do not include the data this check reads ({0} in {1}).' -f $pointName, $step)
    }
    elseif ($pointResult -eq 'Failed') {
        $entry.State = 'Failed'
        $errorText = [string](Get-PropertyValue -InputObject $point -Name 'Error')
        $entry.Reason = ('{0} could not be read in {1}, so this was not checked. {2}' -f $pointName, $step, $rerun)
        if ($errorText) { $entry.Reason += (' Error: {0}' -f $errorText) }
    }
    elseif (Test-Path -LiteralPath $path -PathType Leaf) {
        $text = [System.IO.File]::ReadAllText($path).TrimStart([char]0xFEFF)
        $firstLine = ($text -split "`r?`n", 2)[0]
        $entry.Columns = [string[]]@(ConvertFrom-CsvHeaderLine -Line $firstLine)
        $entry.Rows = @(Import-Csv -LiteralPath $path -Encoding UTF8)
        $entry.State = 'Found'
    }
    elseif ($section -eq 'Imports') {
        # Imported reports are optional: no file means the operator has not imported that report yet.
        $entry.Reason = 'The SharePoint Advanced Management report this check reads was not imported, so this was not checked. Download it (see ManualSteps.md), save it in Imports\SharePointAdvancedManagement\, and rebuild with -ReportOnly.'
    }
    elseif ($null -ne $status) {
        $entry.Reason = ('{0} was not written ({1} result: {2}), so this was not checked. {3}' -f $display, $step, (Get-PropertyValue -InputObject $status -Name 'Result'), $rerun)
    }
    else {
        $entry.Reason = ('{0} was not run, so this was not checked. {1}' -f $step, $rerun)
        $entry.Reason = $entry.Reason.Substring(0, 1).ToUpperInvariant() + $entry.Reason.Substring(1)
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
        Status     = @{}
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

function Get-FindingDisplayStatus {
    <#
    .SYNOPSIS
        The status in plain words: Issue, Pass, Not licensed, or Not checked.
    .PARAMETER Status
        Fired, NotFired, NotLicensed, NotEvaluated, or Error.
    .EXAMPLE
        Get-FindingDisplayStatus -Status 'Fired'
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowEmptyString()][string]$Status
    )
    if ($script:DisplayStatus.ContainsKey($Status)) { return $script:DisplayStatus[$Status] }
    return 'Not checked'
}

function Get-NotLicensedText {
    <#
    .SYNOPSIS
        The plain sentence for a NotLicensed rule: what the license would unlock. Never says "failed".
    .PARAMETER Capability
        The rule's capability, or empty.
    .PARAMETER Reason
        Extra text, for example which data point was not licensed.
    .EXAMPLE
        Get-NotLicensedText -Capability 'CopilotDlp'
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowEmptyString()][string]$Capability = '',
        [AllowEmptyString()][string]$Reason = ''
    )
    $parts = New-Object System.Collections.Generic.List[string]
    $entry = $null
    if ($Capability) { $entry = @(Get-LicenseMap | Where-Object { $_.Name -eq $Capability }) | Select-Object -First 1 }
    if ($null -ne $entry) {
        $parts.Add(('Not licensed in this tenant. A license with {0} would unlock: {1}' -f (@($entry.Plans) -join ' or '), $entry.Description))
    }
    else {
        $parts.Add('Not licensed in this tenant.')
    }
    if ($Reason) { $parts.Add($Reason) }
    return ($parts -join ' ')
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
        $found = ''
        if ($rule.LoadError) {
            $reason = 'The rule is not valid, so it was not checked: {0}' -f $rule.LoadError
        }
        else {
            try {
                $capabilityState = $null
                if ($rule.Capability) { $capabilityState = Get-CapabilityState -RunFolder $context.RunFolder -Capability $rule.Capability }
                if ($capabilityState -eq $false) {
                    $status = 'NotLicensed'
                    $reason = Get-NotLicensedText -Capability $rule.Capability -Reason 'No subscribed plan in raw\Licensing\Capabilities.csv unlocks it.'
                }
                else {
                    $sources = @{}
                    $notLicensed = New-Object System.Collections.Generic.List[string]
                    $notCollected = New-Object System.Collections.Generic.List[string]
                    foreach ($name in $rule.Sources) {
                        $entry = Get-FindingSource -Context $context -Source $name
                        if ($entry.State -eq 'NotLicensed') { $notLicensed.Add($entry.Reason) }
                        elseif ($entry.State -ne 'Found') { $notCollected.Add($entry.Reason) }
                        $sources[$name] = $entry
                    }
                    if ($notLicensed.Count -gt 0) {
                        $status = 'NotLicensed'
                        $reason = Get-NotLicensedText -Capability $rule.Capability -Reason (@($notLicensed | Select-Object -Unique) -join ' ')
                    }
                    elseif ($notCollected.Count -gt 0) {
                        $status = 'NotEvaluated'
                        $reason = @($notCollected | Select-Object -Unique) -join ' '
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
                            $found = ConvertTo-FindingText -Template $rule.Found -Outcome $outcome
                        }
                        else {
                            $status = 'NotFired'
                            $reason = $outcome.Detail
                        }
                    }
                }
            }
            catch {
                $status = 'Error'
                $outcome = $null
                $reason = 'The rule could not be evaluated, so it was not checked: {0}' -f $_.Exception.Message
            }
        }
        $evidence = @()
        if (($null -ne $outcome) -and $outcome.Fired) { $evidence = @($outcome.Evidence) }
        [pscustomobject]@{
            Id            = $rule.Id
            Severity      = $rule.Severity
            Area          = $rule.Area
            Effort        = $rule.Effort
            Status        = $status
            DisplayStatus = Get-FindingDisplayStatus -Status $status
            Title         = $rule.Title
            Found         = $found
            Source        = ($rule.Sources | ForEach-Object { 'raw/' + $_ }) -join '; '
            Evidence      = $evidence
            Detail        = $reason
            Impact        = $rule.Impact
            Fix           = $rule.Fix
            Command       = $rule.Command
            Pass          = $rule.Pass
            Capability    = $rule.Capability
            Phase         = $rule.Phase
            Rank          = Get-SeverityRank -Severity $rule.Severity
        }
    }
    @($results) | Sort-Object -Property Rank, Id
}

#endregion

#region Reports

function ConvertTo-EvidenceText {
    <#
    .SYNOPSIS
        One evidence item as text: 'Item: Detail', or the item alone.
    .PARAMETER Evidence
        Evidence item.
    .EXAMPLE
        ConvertTo-EvidenceText -Evidence $item
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)]$Evidence
    )
    if ($Evidence.Detail) { return ('{0}: {1}' -f $Evidence.Item, $Evidence.Detail) }
    return [string]$Evidence.Item
}

function Get-InlineEvidence {
    <#
    .SYNOPSIS
        Evidence for one cell: the first 10 items joined by ' | ', then 'plus N more (see Evidence sheet)'.
    .PARAMETER Evidence
        Evidence items.
    .PARAMETER Limit
        Items shown. Default 10.
    .EXAMPLE
        Get-InlineEvidence -Evidence $result.Evidence
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowNull()][AllowEmptyCollection()][object[]]$Evidence,
        [int]$Limit = $script:EvidenceInlineLimit
    )
    $all = @($Evidence | Where-Object { $null -ne $_ })
    $shown = @($all | Select-Object -First $Limit | ForEach-Object { ConvertTo-EvidenceText -Evidence $_ })
    if ($all.Count -gt $Limit) { $shown += ('plus {0} more (see Evidence sheet)' -f ($all.Count - $Limit)) }
    return ($shown -join ' | ')
}

function Get-FindingCount {
    <#
    .SYNOPSIS
        Counts results: issues by severity and by area, and totals by display status.
    .PARAMETER Results
        Output of Get-FindingResult.
    .EXAMPLE
        $counts = Get-FindingCount -Results $results
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()][AllowEmptyCollection()][object[]]$Results
    )
    $all = @($Results | Where-Object { $null -ne $_ })
    $issues = @($all | Where-Object { $_.Status -eq 'Fired' })
    $bySeverity = [ordered]@{}
    foreach ($severity in $script:Severities) { $bySeverity[$severity] = @($issues | Where-Object { $_.Severity -eq $severity }).Count }
    $byArea = [ordered]@{}
    foreach ($area in $script:Areas) { $byArea[$area] = @($issues | Where-Object { $_.Area -eq $area }).Count }
    [pscustomobject]@{
        Issues      = $issues.Count
        BySeverity  = $bySeverity
        ByArea      = $byArea
        Passed      = @($all | Where-Object { $_.Status -eq 'NotFired' }).Count
        NotLicensed = @($all | Where-Object { $_.Status -eq 'NotLicensed' }).Count
        NotChecked  = @($all | Where-Object { ($_.Status -eq 'NotEvaluated') -or ($_.Status -eq 'Error') }).Count
    }
}

function Get-FindingCountRow {
    <#
    .SYNOPSIS
        Counts results by severity for issues, plus not licensed, not checked, and passed totals.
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
    $counts = Get-FindingCount -Results $Results
    foreach ($severity in $script:Severities) { [pscustomobject]@{ Name = $severity; Count = $counts.BySeverity[$severity] } }
    [pscustomobject]@{ Name = 'Not licensed'; Count = $counts.NotLicensed }
    [pscustomobject]@{ Name = 'Not checked'; Count = $counts.NotChecked }
    [pscustomobject]@{ Name = 'Passed'; Count = $counts.Passed }
}

function Get-IssueOrder {
    <#
    .SYNOPSIS
        Issues (Fired results) sorted by severity, then area, then rule ID.
    .PARAMETER Results
        Output of Get-FindingResult.
    .EXAMPLE
        Get-IssueOrder -Results $results
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()][AllowEmptyCollection()][object[]]$Results
    )
    $issues = @($Results | Where-Object { ($null -ne $_) -and ($_.Status -eq 'Fired') })
    $sorted = New-Object System.Collections.Generic.List[object]
    foreach ($item in $issues) { $sorted.Add($item) }
    $comparison = [System.Comparison[object]] {
        param($a, $b)
        $rank = (Get-SeverityRank -Severity $a.Severity).CompareTo((Get-SeverityRank -Severity $b.Severity))
        if ($rank -ne 0) { return $rank }
        $area = [string]::CompareOrdinal([string]$a.Area, [string]$b.Area)
        if ($area -ne 0) { return $area }
        return [string]::CompareOrdinal([string]$a.Id, [string]$b.Id)
    }
    $sorted.Sort($comparison)
    foreach ($item in $sorted) { $item }
}

function ConvertTo-FindingMarkdown {
    <#
    .SYNOPSIS
        Builds the lean Findings.md text from the template and the results.
    .DESCRIPTION
        The template's placeholders are {{TenantName}}, {{GeneratedUtc}}, {{Version}},
        {{CountLine}}, {{TopIssues}}, {{OtherIssues}}, and {{NotChecked}}. They are replaced
        as plain text. Commands are never shown here: they are in Findings.xlsx and
        Findings.csv.
    .PARAMETER Results
        Output of Get-FindingResult.
    .PARAMETER TenantName
        Tenant name for the heading.
    .PARAMETER TemplatePath
        templates\Findings.md.template.
    .PARAMETER GeneratedUtc
        Timestamp text for the report.
    .PARAMETER Version
        Tool version.
    .EXAMPLE
        ConvertTo-FindingMarkdown -Results $results -TenantName contoso -TemplatePath .\templates\Findings.md.template -GeneratedUtc (Get-UtcTimestamp) -Version 0.2.0
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowNull()][AllowEmptyCollection()][object[]]$Results,
        [Parameter(Mandatory = $true)][string]$TenantName,
        [Parameter(Mandatory = $true)][string]$TemplatePath,
        [Parameter(Mandatory = $true)][string]$GeneratedUtc,
        [string]$Version = ''
    )
    $all = @($Results | Where-Object { $null -ne $_ })
    $nl = "`n"
    $counts = Get-FindingCount -Results $all
    $issueWord = 'issues'
    if ($counts.Issues -eq 1) { $issueWord = 'issue' }
    $countLine = '**{0} {1}:** {2} high, {3} medium, {4} low, {5} info. {6} passed, {7} not licensed, {8} not checked.' -f $counts.Issues, $issueWord,
        $counts.BySeverity['High'], $counts.BySeverity['Medium'], $counts.BySeverity['Low'], $counts.BySeverity['Info'], $counts.Passed, $counts.NotLicensed, $counts.NotChecked

    $issues = @(Get-IssueOrder -Results $all)
    $top = New-Object System.Collections.Generic.List[string]
    foreach ($issue in @($issues | Where-Object { $_.Severity -eq 'High' })) {
        $top.Add(('**{0}** ({1})  ' -f (ConvertTo-MarkdownText -Text $issue.Title), $issue.Id))
        $top.Add(('What we found: {0}  ' -f (ConvertTo-MarkdownText -Text $issue.Found)))
        $top.Add(('Fix: {0}' -f (ConvertTo-MarkdownText -Text $issue.Fix)))
        $top.Add('')
    }
    if ($top.Count -eq 0) { $top.Add('No high severity issues.') }

    $other = New-Object System.Collections.Generic.List[string]
    $rest = @($issues | Where-Object { $_.Severity -ne 'High' })
    if ($rest.Count -eq 0) { $other.Add('None.') }
    else {
        $other.Add('| Severity | Finding | Fix |')
        $other.Add('|---|---|---|')
        foreach ($issue in $rest) {
            $other.Add(('| {0} | {1} ({2}) | {3} |' -f $issue.Severity, (ConvertTo-MarkdownText -Text $issue.Title), $issue.Id, (ConvertTo-MarkdownText -Text $issue.Fix)))
        }
    }

    $notChecked = New-Object System.Collections.Generic.List[string]
    $skipped = @($all | Where-Object { @('NotLicensed', 'NotEvaluated', 'Error') -contains $_.Status })
    if ($skipped.Count -eq 0) { $notChecked.Add('Every check ran.') }
    foreach ($item in $skipped) {
        $notChecked.Add(('- {0} ({1}): {2}. {3}' -f $item.Id, $item.DisplayStatus, (ConvertTo-MarkdownText -Text $item.Title), (ConvertTo-MarkdownText -Text $item.Detail)))
    }

    $template = [System.IO.File]::ReadAllText((Get-FullPath -Path $TemplatePath)).TrimStart([char]0xFEFF) -replace "`r`n", "`n"
    $text = $template.Replace('{{TenantName}}', (ConvertTo-MarkdownText -Text $TenantName))
    $text = $text.Replace('{{GeneratedUtc}}', $GeneratedUtc)
    $text = $text.Replace('{{Version}}', $Version)
    $text = $text.Replace('{{CountLine}}', $countLine)
    $text = $text.Replace('{{TopIssues}}', (($top -join $nl).TrimEnd()))
    $text = $text.Replace('{{OtherIssues}}', ($other -join $nl))
    $text = $text.Replace('{{NotChecked}}', ($notChecked -join $nl))
    return $text
}

function ConvertTo-FindingCsvRow {
    <#
    .SYNOPSIS
        Builds Findings.csv rows: one per rule, every field, with inline evidence capped at 10 items.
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
        [pscustomobject][ordered]@{
            Id            = $item.Id
            Severity      = $item.Severity
            Area          = $item.Area
            Status        = $item.Status
            DisplayStatus = $item.DisplayStatus
            Title         = $item.Title
            Found         = $item.Found
            Effort        = $item.Effort
            Source        = $item.Source
            EvidenceCount = $evidence.Count
            Evidence      = Get-InlineEvidence -Evidence $evidence
            Detail        = $item.Detail
            Impact        = $item.Impact
            Fix           = $item.Fix
            Command       = $item.Command
            Capability    = $item.Capability
            Phase         = $item.Phase
        }
    }
}

function ConvertTo-FindingEvidenceRow {
    <#
    .SYNOPSIS
        Builds evidence rows (RuleId, Finding, Item, Detail) for issues, in report order.
    .PARAMETER Results
        Output of Get-FindingResult.
    .PARAMETER Id
        Only this rule.
    .EXAMPLE
        ConvertTo-FindingEvidenceRow -Results $results
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()][AllowEmptyCollection()][object[]]$Results,
        [string]$Id
    )
    foreach ($issue in @(Get-IssueOrder -Results $Results)) {
        if ($Id -and ($issue.Id -ne $Id)) { continue }
        foreach ($evidence in @($issue.Evidence)) {
            [pscustomobject][ordered]@{ RuleId = $issue.Id; Finding = $issue.Title; Item = $evidence.Item; Detail = $evidence.Detail }
        }
    }
}

function Export-FindingReport {
    <#
    .SYNOPSIS
        Evaluates the rules against a run folder and writes Findings.md, Findings.csv, and
        findings\<RuleId>.csv (the full evidence of each issue) to it.
    .DESCRIPTION
        Writes local files only. Earlier findings\<RuleId>.csv files are removed first, so a
        rule that no longer fires leaves no file behind. Returns the results so the caller
        can print counts and build Findings.xlsx (lib\Workbook.psm1).
    .PARAMETER RunFolder
        Run folder.
    .PARAMETER TenantName
        Tenant name for the report heading.
    .PARAMETER RulesPath
        rules\findings.json. Default: the repo's rules file.
    .PARAMETER TemplatePath
        templates\Findings.md.template. Default: the repo's template.
    .PARAMETER Version
        Tool version for the report. Default: the repo's VERSION file.
    .PARAMETER GeneratedUtc
        Timestamp for the report. Default: now.
    .EXAMPLE
        $results = Export-FindingReport -RunFolder $runFolder -TenantName contoso
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][string]$RunFolder,
        [Parameter(Mandatory = $true)][string]$TenantName,
        [string]$RulesPath = (Join-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -ChildPath 'rules/findings.json'),
        [string]$TemplatePath = (Join-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -ChildPath 'templates/Findings.md.template'),
        [string]$Version = (Get-ToolVersion),
        [string]$GeneratedUtc = (Get-UtcTimestamp)
    )
    $results = @(Get-FindingResult -RunFolder $RunFolder -RulesPath $RulesPath)
    $full = Get-FullPath -Path $RunFolder
    $markdown = ConvertTo-FindingMarkdown -Results $results -TenantName $TenantName -TemplatePath $TemplatePath -GeneratedUtc $GeneratedUtc -Version $Version
    Save-Text -InputObject @($markdown.TrimEnd()) -Path (Join-Path -Path $full -ChildPath 'Findings.md') | Out-Null
    Save-Csv -InputObject @(ConvertTo-FindingCsvRow -Results $results) -Path (Join-Path -Path $full -ChildPath 'Findings.csv') -Columns $script:FindingColumns | Out-Null

    $folder = Join-Path -Path $full -ChildPath 'findings'
    if (-not (Test-Path -LiteralPath $folder)) { New-Item -Path $folder -ItemType Directory -Force | Out-Null }
    foreach ($old in @(Get-ChildItem -LiteralPath $folder -File -Filter '*.csv')) {
        if ($old.Name -match '^[A-Z]{2,5}-[0-9]{3}\.csv$') { [System.IO.File]::Delete($old.FullName) }
    }
    foreach ($issue in @($results | Where-Object { $_.Status -eq 'Fired' })) {
        $rows = @(ConvertTo-FindingEvidenceRow -Results @($issue))
        Save-Csv -InputObject $rows -Path (Join-Path -Path $folder -ChildPath ($issue.Id + '.csv')) -Columns $script:EvidenceColumns | Out-Null
    }
    foreach ($item in $results) { $item }
}

function Get-ToolVersion {
    <#
    .SYNOPSIS
        Reads the tool version from the repo's VERSION file, or 'unknown'.
    .EXAMPLE
        Get-ToolVersion
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    $path = Join-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -ChildPath 'VERSION'
    if (Test-Path -LiteralPath $path -PathType Leaf) { return ([System.IO.File]::ReadAllText($path)).Trim() }
    return 'unknown'
}

#endregion

Export-ModuleMember -Function @(
    'ConvertFrom-CheckExpression',
    'Test-CheckClause',
    'Test-CheckExpression',
    'Get-ExpressionEvidence',
    'Get-ExpressionOutcome',
    'ConvertTo-FindingText',
    'Get-FindingRule',
    'ConvertFrom-CsvHeaderLine',
    'Get-FindingSource',
    'Get-FindingContext',
    'Get-SeverityRank',
    'Get-FindingDisplayStatus',
    'Get-NotLicensedText',
    'Get-FindingResult',
    'ConvertTo-EvidenceText',
    'Get-InlineEvidence',
    'Get-FindingCount',
    'Get-FindingCountRow',
    'Get-IssueOrder',
    'ConvertTo-FindingMarkdown',
    'ConvertTo-FindingCsvRow',
    'ConvertTo-FindingEvidenceRow',
    'Export-FindingReport',
    'Get-ToolVersion',
    'Get-EvidenceItem',
    'Get-CheckOutcome',
    'Get-CheckFunctionName',
    'Get-NamedCheckOutcome',
    'Get-TextList',
    'Get-TextGuid'
)
