#Requires -Version 5.1
<#
.SYNOPSIS
    Named checks for findings rules that a simple expression cannot express.

.DESCRIPTION
    Dot-sourced by lib\Findings.psm1. A rule in rules\findings.json names one of these
    functions in its "function" field. The engine calls them only through
    Get-NamedCheckOutcome, whose switch lists every allowed name literally, so the read-only
    scan sees every call and a rule cannot name any other command.

    Every check takes:
      -Sources     hashtable: source name (for example 'Purview/Labels.csv') to an object
                   with Rows (Import-Csv rows) and Columns (header names). The engine loads
                   every source the rule lists before calling the check, and never calls it
                   when a source is missing.
      -Parameters  the rule's "parameters" object, or null.
    and returns Get-CheckOutcome. A check reads local data only and changes nothing.

    To add a check: write the function here, add its name to Get-CheckFunctionName and a
    case to Get-NamedCheckOutcome, then add fixtures and tests (docs\AddingRules.md).
#>

Set-StrictMode -Version 2.0

function Get-CheckOutcome {
    <#
    .SYNOPSIS
        Builds the result a check returns.
    .PARAMETER Fired
        True when the finding applies.
    .PARAMETER Evidence
        One line per piece of evidence, taken from the data.
    .PARAMETER Detail
        One line that says what was checked, shown for findings that did not fire.
    .EXAMPLE
        Get-CheckOutcome -Fired $true -Evidence @('SPE_E3: 50 purchased, 42 assigned') -Detail '1 SKU checked.'
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][bool]$Fired,
        [AllowNull()][AllowEmptyCollection()][string[]]$Evidence = @(),
        [string]$Detail = ''
    )
    [pscustomobject]@{
        Fired    = $Fired
        Evidence = [string[]]@($Evidence | Where-Object { $null -ne $_ })
        Detail   = $Detail
    }
}

function Get-CheckSourceRow {
    <#
    .SYNOPSIS
        Returns the rows of one source, after checking that it has the columns the check reads.
    .DESCRIPTION
        Throws when the source is not in the table or lacks a required column, so the engine
        records the rule as Error instead of silently not firing.
    .PARAMETER Sources
        Source table passed to the check.
    .PARAMETER Source
        Source name, for example 'Purview/Labels.csv'.
    .PARAMETER Columns
        Columns the check reads.
    .EXAMPLE
        $rows = Get-CheckSourceRow -Sources $Sources -Source 'Purview/Labels.csv' -Columns 'Guid', 'IsSubLabel'
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][hashtable]$Sources,
        [Parameter(Mandatory = $true)][string]$Source,
        [string[]]$Columns = @()
    )
    if (-not $Sources.ContainsKey($Source)) { throw ('The rule does not list {0} as a source.' -f $Source) }
    $entry = $Sources[$Source]
    $missing = @($Columns | Where-Object { @($entry.Columns) -notcontains $_ })
    if ($missing.Count -gt 0) { throw ('{0} has no column {1}.' -f $Source, ($missing -join ', ')) }
    foreach ($row in @($entry.Rows)) { $row }
}

function Get-RuleParameter {
    <#
    .SYNOPSIS
        Reads one value from a rule's parameters, or returns the default.
    .PARAMETER Parameters
        The rule's parameters object (PSCustomObject from JSON, or a hashtable).
    .PARAMETER Name
        Parameter name.
    .PARAMETER Default
        Value when the parameter is not set.
    .EXAMPLE
        Get-RuleParameter -Parameters $Parameters -Name 'maxPublishedLabels' -Default 4
    #>
    [CmdletBinding()]
    param(
        [AllowNull()]$Parameters,
        [Parameter(Mandatory = $true)][string]$Name,
        [AllowNull()]$Default = $null
    )
    if ($null -eq $Parameters) { return $Default }
    if ($Parameters -is [System.Collections.IDictionary]) {
        if ($Parameters.Contains($Name)) { return $Parameters[$Name] }
        return $Default
    }
    $property = $Parameters.PSObject.Properties[$Name]
    if ($null -eq $property) { return $Default }
    return $property.Value
}

function Get-TextGuid {
    <#
    .SYNOPSIS
        Returns every GUID found in a text, lowercased, in order, without repeats.
    .PARAMETER Text
        Text such as 'Public (guid); General (guid)'.
    .EXAMPLE
        Get-TextGuid -Text $policy.Labels
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowNull()][AllowEmptyString()][string]$Text
    )
    if (-not $Text) { return }
    $seen = @{}
    foreach ($match in [regex]::Matches($Text, '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}')) {
        $guid = $match.Value.ToLowerInvariant()
        if (-not $seen.ContainsKey($guid)) {
            $seen[$guid] = $true
            $guid
        }
    }
}

function Get-TextList {
    <#
    .SYNOPSIS
        Splits a '; '-joined CSV value into trimmed, non-empty items.
    .PARAMETER Text
        Cell text.
    .EXAMPLE
        Get-TextList -Text 'Title; Severity; Service'
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowNull()][AllowEmptyString()][string]$Text
    )
    if (-not $Text) { return }
    foreach ($item in ($Text -split ';')) {
        $trimmed = $item.Trim()
        if ($trimmed) { $trimmed }
    }
}

function Get-LabelRowIndex {
    <#
    .SYNOPSIS
        Indexes Labels.csv rows by lowercased Guid and ImmutableId.
    .PARAMETER Rows
        Labels.csv rows.
    .EXAMPLE
        $index = Get-LabelRowIndex -Rows $labels
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [AllowNull()][AllowEmptyCollection()][object[]]$Rows
    )
    $index = @{}
    foreach ($row in @($Rows | Where-Object { $null -ne $_ })) {
        foreach ($id in @([string]$row.Guid, [string]$row.ImmutableId)) {
            if ($id) { $index[$id.ToLowerInvariant()] = $row }
        }
    }
    return $index
}

function Get-LabelRowReference {
    <#
    .SYNOPSIS
        Returns a label row's 'Path (guid)' text.
    .PARAMETER Row
        Labels.csv row.
    .EXAMPLE
        Get-LabelRowReference -Row $row
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)]$Row
    )
    if ($Row.PSObject.Properties['Reference'] -and $Row.Reference) { return [string]$Row.Reference }
    return ('{0} ({1})' -f $Row.Path, $Row.Guid)
}

function Test-PurviewSuiteSeatMismatch {
    <#
    .SYNOPSIS
        LIC-004: fires when a SKU with the Purview Suite plan has purchased (enabled) seats that differ from assigned seats.
    .PARAMETER Sources
        Needs Licensing/Licenses.csv.
    .PARAMETER Parameters
        Not used.
    .EXAMPLE
        Test-PurviewSuiteSeatMismatch -Sources $sources
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Parameters', Justification = 'Every check has the same parameters.')]
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][hashtable]$Sources,
        [AllowNull()]$Parameters
    )
    $rows = @(Get-CheckSourceRow -Sources $Sources -Source 'Licensing/Licenses.csv' -Columns 'SkuPartNumber', 'HasPurviewSuitePlan', 'PrepaidEnabled', 'ConsumedUnits')
    $suite = @($rows | Where-Object { (ConvertTo-BoolValue -Value $_.HasPurviewSuitePlan) -eq $true })
    if ($suite.Count -eq 0) { return (Get-CheckOutcome -Fired $false -Detail 'No SKU includes the Purview Suite plan (see LIC-003).') }
    $evidence = foreach ($sku in $suite) {
        $purchased = 0
        $assigned = 0
        [void][int]::TryParse([string]$sku.PrepaidEnabled, [ref]$purchased)
        [void][int]::TryParse([string]$sku.ConsumedUnits, [ref]$assigned)
        if ($purchased -ne $assigned) {
            $gap = 'unassigned'
            if ($assigned -gt $purchased) { $gap = 'assigned beyond purchased' }
            '{0}: {1} purchased (enabled), {2} assigned, {3} {4}' -f $sku.SkuPartNumber, $purchased, $assigned, [Math]::Abs($purchased - $assigned), $gap
        }
    }
    $evidence = @($evidence)
    Get-CheckOutcome -Fired ($evidence.Count -gt 0) -Evidence $evidence -Detail ('{0} Purview Suite SKU(s) checked; seats match.' -f $suite.Count)
}

function Test-PublishedLabelCount {
    <#
    .SYNOPSIS
        LBL-001: fires when enabled label policies publish more than maxPublishedLabels labels, or any sub-label.
    .PARAMETER Sources
        Needs Purview/LabelPolicies.csv and Purview/Labels.csv.
    .PARAMETER Parameters
        maxPublishedLabels (default 4).
    .EXAMPLE
        Test-PublishedLabelCount -Sources $sources -Parameters @{ maxPublishedLabels = 4 }
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][hashtable]$Sources,
        [AllowNull()]$Parameters
    )
    $max = [int](Get-RuleParameter -Parameters $Parameters -Name 'maxPublishedLabels' -Default 4)
    $policies = @(Get-CheckSourceRow -Sources $Sources -Source 'Purview/LabelPolicies.csv' -Columns 'Name', 'Enabled', 'Labels')
    $index = Get-LabelRowIndex -Rows @(Get-CheckSourceRow -Sources $Sources -Source 'Purview/Labels.csv' -Columns 'Guid', 'ImmutableId', 'Path', 'IsSubLabel')

    $enabled = @($policies | Where-Object { (ConvertTo-BoolValue -Value $_.Enabled) -ne $false })
    # A label can be listed by Guid or by ImmutableId; count each label once.
    $published = [ordered]@{}
    $unresolved = New-Object System.Collections.Generic.List[string]
    foreach ($policy in $enabled) {
        foreach ($guid in @(Get-TextGuid -Text $policy.Labels)) {
            if ($index.ContainsKey($guid)) {
                $row = $index[$guid]
                $published[([string]$row.Guid).ToLowerInvariant()] = $row
            }
            elseif (-not $unresolved.Contains($guid)) {
                $unresolved.Add($guid)
                $published[$guid] = $null
            }
        }
    }
    $subLabels = @($published.Values | Where-Object { ($null -ne $_) -and ((ConvertTo-BoolValue -Value $_.IsSubLabel) -eq $true) })
    $count = $published.Count
    $fired = ($count -gt $max) -or ($subLabels.Count -gt 0)

    $evidence = New-Object System.Collections.Generic.List[string]
    $evidence.Add(('{0} label(s) published in {1} enabled label policy(ies) (more than {2} fires this finding).' -f $count, $enabled.Count, $max))
    foreach ($row in $subLabels) { $evidence.Add(('Published sub-label: {0}' -f (Get-LabelRowReference -Row $row))) }
    foreach ($guid in $unresolved) { $evidence.Add(('Published GUID not in Labels.csv: {0}' -f $guid)) }
    Get-CheckOutcome -Fired $fired -Evidence $evidence.ToArray() -Detail ('{0} label(s) published, no sub-labels.' -f $count)
}

function Test-DefaultSubLabel {
    <#
    .SYNOPSIS
        LBL-004: fires when a label policy default setting points at a sub-label.
    .PARAMETER Sources
        Needs Purview/LabelPolicySettings.csv and Purview/Labels.csv.
    .PARAMETER Parameters
        keys: the setting keys to check.
    .EXAMPLE
        Test-DefaultSubLabel -Sources $sources -Parameters @{ keys = @('defaultlabelid') }
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][hashtable]$Sources,
        [AllowNull()]$Parameters
    )
    $keys = @(@(Get-RuleParameter -Parameters $Parameters -Name 'keys' -Default @('defaultlabelid')) | ForEach-Object { ([string]$_).ToLowerInvariant() })
    $settings = @(Get-CheckSourceRow -Sources $Sources -Source 'Purview/LabelPolicySettings.csv' -Columns 'Policy', 'Key', 'Value', 'ResolvedLabel')
    $index = Get-LabelRowIndex -Rows @(Get-CheckSourceRow -Sources $Sources -Source 'Purview/Labels.csv' -Columns 'Guid', 'ImmutableId', 'Path', 'IsSubLabel')

    $checked = 0
    $evidence = foreach ($setting in $settings) {
        if ($keys -notcontains ([string]$setting.Key).ToLowerInvariant()) { continue }
        $guid = @(Get-TextGuid -Text ([string]$setting.Value)) | Select-Object -First 1
        if (-not $guid) { continue }
        $checked++
        if (-not $index.ContainsKey($guid)) { continue }
        $row = $index[$guid]
        if ((ConvertTo-BoolValue -Value $row.IsSubLabel) -eq $true) {
            '{0}: {1} = {2}' -f $setting.Policy, $setting.Key, (Get-LabelRowReference -Row $row)
        }
    }
    $evidence = @($evidence)
    Get-CheckOutcome -Fired ($evidence.Count -gt 0) -Evidence $evidence -Detail ('{0} default label setting(s) checked; none is a sub-label.' -f $checked)
}

function Test-HighlyConfidentialIndividualAccess {
    <#
    .SYNOPSIS
        LBL-007: fires when an encrypted label in the Highly Confidential tier grants rights to addresses that are not mail-enabled security groups.
    .DESCRIPTION
        An identity counts as an individual when it contains '@' and is not the primary SMTP
        address of a mail-enabled security group in MailEnabledSecurityGroups.csv. Domain
        entries (no '@') and the legacy IPC_USER_ID_OWNER entry are not counted (LBL-003
        covers the owner entry). The tier is matched on the label path with tierPatterns.
        # VERIFY: the tenant's top tier name. Add it to tierPatterns if it is not listed.
    .PARAMETER Sources
        Needs Purview/Labels.csv and Purview/MailEnabledSecurityGroups.csv.
    .PARAMETER Parameters
        tierPatterns: wildcard patterns matched against the label path.
    .EXAMPLE
        Test-HighlyConfidentialIndividualAccess -Sources $sources -Parameters @{ tierPatterns = @('Highly Confidential*') }
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][hashtable]$Sources,
        [AllowNull()]$Parameters
    )
    $patterns = @(Get-RuleParameter -Parameters $Parameters -Name 'tierPatterns' -Default @('Highly Confidential*'))
    $labels = @(Get-CheckSourceRow -Sources $Sources -Source 'Purview/Labels.csv' -Columns 'Path', 'Guid', 'Disabled', 'HasEncryption', 'RightsIdentities')
    $groups = @(Get-CheckSourceRow -Sources $Sources -Source 'Purview/MailEnabledSecurityGroups.csv' -Columns 'PrimarySmtpAddress')
    $groupAddresses = @{}
    foreach ($group in $groups) {
        if ($group.PrimarySmtpAddress) { $groupAddresses[([string]$group.PrimarySmtpAddress).ToLowerInvariant()] = $true }
    }

    $tier = @($labels | Where-Object {
            $path = [string]$_.Path
            ((ConvertTo-BoolValue -Value $_.HasEncryption) -eq $true) -and
            ((ConvertTo-BoolValue -Value $_.Disabled) -ne $true) -and
            (@($patterns | Where-Object { $path -like $_ }).Count -gt 0)
        })
    $evidence = foreach ($label in $tier) {
        $individuals = @(Get-TextList -Text ([string]$label.RightsIdentities) | Where-Object {
                ($_ -like '*@*') -and ($_ -ne 'IPC_USER_ID_OWNER') -and (-not $groupAddresses.ContainsKey($_.ToLowerInvariant()))
            })
        if ($individuals.Count -gt 0) {
            '{0}: {1} (not mail-enabled security groups)' -f (Get-LabelRowReference -Row $label), ($individuals -join ', ')
        }
    }
    $evidence = @($evidence)
    Get-CheckOutcome -Fired ($evidence.Count -gt 0) -Evidence $evidence -Detail ('{0} encrypted label(s) in the tier checked; all rights go to mail-enabled security groups or domains.' -f $tier.Count)
}

function Test-DlpIncidentReportContent {
    <#
    .SYNOPSIS
        DLP-004: fires when an enabled rule sends incident reports whose content includes any of contentValues.
    .DESCRIPTION
        # VERIFY: which IncidentReportContent values include the matched content or the item.
        # 'Default' is not listed because what it includes is not confirmed; add it to
        # contentValues if it does.
    .PARAMETER Sources
        Needs Purview/DlpRules.csv.
    .PARAMETER Parameters
        contentValues: IncidentReportContent values that include matched content.
    .EXAMPLE
        Test-DlpIncidentReportContent -Sources $sources -Parameters @{ contentValues = @('All', 'MatchedItem') }
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][hashtable]$Sources,
        [AllowNull()]$Parameters
    )
    $values = @(@(Get-RuleParameter -Parameters $Parameters -Name 'contentValues' -Default @('All', 'MatchedItem')) | ForEach-Object { [string]$_ })
    $rules = @(Get-CheckSourceRow -Sources $Sources -Source 'Purview/DlpRules.csv' -Columns 'ParentPolicyName', 'Name', 'Disabled', 'GenerateIncidentReport', 'IncidentReportContent')
    $reporting = @($rules | Where-Object { ((ConvertTo-BoolValue -Value $_.Disabled) -ne $true) -and ([string]$_.GenerateIncidentReport) })
    $evidence = foreach ($rule in $reporting) {
        $content = @(Get-TextList -Text ([string]$rule.IncidentReportContent))
        $hits = @($content | Where-Object { $values -contains $_ })
        if ($hits.Count -gt 0) {
            '{0} / {1}: reports to {2}, content {3}' -f $rule.ParentPolicyName, $rule.Name, $rule.GenerateIncidentReport, ($content -join ', ')
        }
    }
    $evidence = @($evidence)
    Get-CheckOutcome -Fired ($evidence.Count -gt 0) -Evidence $evidence -Detail ('{0} enabled rule(s) with incident reports checked.' -f $reporting.Count)
}

function Test-SensitiveSiteExternalSharing {
    <#
    .SYNOPSIS
        SPO-010: fires when a site that allows external sharing has a sensitive keyword in its title or URL.
    .DESCRIPTION
        A keyword matches at the start of a word: 'Exec' matches ExecLeadership and Executive,
        'HR' matches HR-Contracts but not Chrome. Matching ignores case. OneDrive personal
        sites are skipped.
    .PARAMETER Sources
        Needs SharePoint/SPOSites.csv.
    .PARAMETER Parameters
        keywords: the sensitive keywords.
    .EXAMPLE
        Test-SensitiveSiteExternalSharing -Sources $sources -Parameters @{ keywords = @('HR', 'Finance') }
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][hashtable]$Sources,
        [AllowNull()]$Parameters
    )
    $keywords = @(@(Get-RuleParameter -Parameters $Parameters -Name 'keywords' -Default @()) | ForEach-Object { [string]$_ } | Where-Object { $_ })
    if ($keywords.Count -eq 0) { throw 'SPO-010 needs at least one keyword in parameters.keywords.' }
    $sites = @(Get-CheckSourceRow -Sources $Sources -Source 'SharePoint/SPOSites.csv' -Columns 'Url', 'Title', 'IsPersonalSite', 'AllowsExternalSharing', 'SharingCapability')
    $pattern = '(?<![A-Za-z])(' + (($keywords | ForEach-Object { [regex]::Escape($_) }) -join '|') + ')'
    $regex = New-Object System.Text.RegularExpressions.Regex -ArgumentList $pattern, ([System.Text.RegularExpressions.RegexOptions]::IgnoreCase)

    $shared = @($sites | Where-Object { ((ConvertTo-BoolValue -Value $_.IsPersonalSite) -ne $true) -and ((ConvertTo-BoolValue -Value $_.AllowsExternalSharing) -eq $true) })
    $evidence = foreach ($site in $shared) {
        $url = [string]$site.Url
        # Match on the path only, so the tenant host name never matches a keyword.
        $path = $url
        $hostEnd = $url.IndexOf('/', $url.IndexOf('//') + 2)
        if (($url.IndexOf('//') -ge 0) -and ($hostEnd -gt 0)) { $path = $url.Substring($hostEnd) }
        $found = @()
        foreach ($match in $regex.Matches(([string]$site.Title) + ' ' + $path)) {
            $word = @($keywords | Where-Object { $_ -ieq $match.Groups[1].Value })[0]
            if ($found -notcontains $word) { $found += $word }
        }
        if ($found.Count -gt 0) {
            '{0} ({1}; sharing {2}; keyword {3})' -f $url, $site.Title, $site.SharingCapability, ($found -join ', ')
        }
    }
    $evidence = @($evidence)
    Get-CheckOutcome -Fired ($evidence.Count -gt 0) -Evidence $evidence -Detail ('{0} site(s) with external sharing checked; none has a sensitive keyword.' -f $shared.Count)
}

function Get-CheckFunctionName {
    <#
    .SYNOPSIS
        Lists the check functions a rule may name.
    .EXAMPLE
        Get-CheckFunctionName
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param()
    [string[]]@(
        'Test-PurviewSuiteSeatMismatch',
        'Test-PublishedLabelCount',
        'Test-DefaultSubLabel',
        'Test-HighlyConfidentialIndividualAccess',
        'Test-DlpIncidentReportContent',
        'Test-SensitiveSiteExternalSharing'
    )
}

function Get-NamedCheckOutcome {
    <#
    .SYNOPSIS
        Runs the check a rule names. Only the names in this switch can run.
    .PARAMETER Name
        Check function name from the rule.
    .PARAMETER Sources
        Loaded sources.
    .PARAMETER Parameters
        The rule's parameters.
    .EXAMPLE
        Get-NamedCheckOutcome -Name 'Test-PublishedLabelCount' -Sources $sources -Parameters $rule.parameters
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][hashtable]$Sources,
        [AllowNull()]$Parameters
    )
    switch -Exact ($Name) {
        'Test-PurviewSuiteSeatMismatch' { return (Test-PurviewSuiteSeatMismatch -Sources $Sources -Parameters $Parameters) }
        'Test-PublishedLabelCount' { return (Test-PublishedLabelCount -Sources $Sources -Parameters $Parameters) }
        'Test-DefaultSubLabel' { return (Test-DefaultSubLabel -Sources $Sources -Parameters $Parameters) }
        'Test-HighlyConfidentialIndividualAccess' { return (Test-HighlyConfidentialIndividualAccess -Sources $Sources -Parameters $Parameters) }
        'Test-DlpIncidentReportContent' { return (Test-DlpIncidentReportContent -Sources $Sources -Parameters $Parameters) }
        'Test-SensitiveSiteExternalSharing' { return (Test-SensitiveSiteExternalSharing -Sources $Sources -Parameters $Parameters) }
        default { throw ('Unknown check function: {0}' -f $Name) }
    }
}
