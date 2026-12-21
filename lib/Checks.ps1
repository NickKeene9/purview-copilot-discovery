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

function Get-EvidenceItem {
    <#
    .SYNOPSIS
        Builds one evidence item: the thing found (Item) and what about it (Detail).
    .PARAMETER Item
        The site, policy, label, user, or setting the evidence is about.
    .PARAMETER Detail
        What was found about it, in a short phrase.
    .EXAMPLE
        Get-EvidenceItem -Item 'https://contoso.sharepoint.com/sites/HR' -Detail 'Anyone links allowed'
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowEmptyString()][string]$Item = '',
        [AllowEmptyString()][string]$Detail = ''
    )
    [pscustomobject]@{ Item = $Item; Detail = $Detail }
}

function Get-CheckOutcome {
    <#
    .SYNOPSIS
        Builds the result a check returns.
    .PARAMETER Fired
        True when the finding applies.
    .PARAMETER Evidence
        Evidence items (Get-EvidenceItem), or plain text lines, which become items with no detail.
    .PARAMETER Detail
        One line that says what was checked, kept for findings that did not fire.
    .PARAMETER Summary
        Optional short summary, used by a rule's found text as {summary}.
    .PARAMETER Count
        Optional count for {count} in a rule's found text. Default: the number of evidence items.
    .PARAMETER Rows
        Number of rows checked, for {rows} in a rule's found text.
    .PARAMETER FirstRow
        The first matching row, so a rule's found text can show its cells as {Column}.
    .EXAMPLE
        Get-CheckOutcome -Fired $true -Evidence @(Get-EvidenceItem -Item 'SPE_E3' -Detail '50 purchased, 42 assigned') -Detail '1 SKU checked.'
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][bool]$Fired,
        [AllowNull()][AllowEmptyCollection()][object[]]$Evidence = @(),
        [string]$Detail = '',
        [string]$Summary = '',
        [int]$Count = -1,
        [int]$Rows = -1,
        [AllowNull()]$FirstRow = $null
    )
    $items = foreach ($entry in @($Evidence | Where-Object { $null -ne $_ })) {
        if ($entry -is [string]) { Get-EvidenceItem -Item $entry }
        else { Get-EvidenceItem -Item ([string](Get-PropertyValue -InputObject $entry -Name 'Item')) -Detail ([string](Get-PropertyValue -InputObject $entry -Name 'Detail')) }
    }
    $items = @($items)
    if ($Count -lt 0) { $Count = $items.Count }
    [pscustomobject]@{
        Fired    = $Fired
        Evidence = $items
        Detail   = $Detail
        Summary  = $Summary
        Count    = $Count
        Rows     = $Rows
        FirstRow = $FirstRow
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
            Get-EvidenceItem -Item $sku.SkuPartNumber -Detail ('{0} purchased (enabled), {1} assigned, {2} {3}' -f $purchased, $assigned, [Math]::Abs($purchased - $assigned), $gap)
        }
    }
    $evidence = @($evidence)
    Get-CheckOutcome -Fired ($evidence.Count -gt 0) -Evidence $evidence -Rows $suite.Count -Detail ('{0} Purview Suite SKU(s) checked; seats match.' -f $suite.Count)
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

    $evidence = foreach ($key in @($published.Keys)) {
        $row = $published[$key]
        if ($null -eq $row) { Get-EvidenceItem -Item $key -Detail 'Published, but not in Labels.csv' }
        elseif ((ConvertTo-BoolValue -Value $row.IsSubLabel) -eq $true) { Get-EvidenceItem -Item (Get-LabelRowReference -Row $row) -Detail 'Published sub-label' }
        else { Get-EvidenceItem -Item (Get-LabelRowReference -Row $row) -Detail 'Published' }
    }
    $summary = '{0} labels published ({1} sub-labels) in {2} enabled label policies' -f $count, $subLabels.Count, $enabled.Count
    Get-CheckOutcome -Fired $fired -Evidence @($evidence) -Summary $summary -Count $count -Detail ('{0} label(s) published, no sub-labels.' -f $count)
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
            Get-EvidenceItem -Item ([string]$setting.Policy) -Detail ('{0} = {1}' -f $setting.Key, (Get-LabelRowReference -Row $row))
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
            Get-EvidenceItem -Item (Get-LabelRowReference -Row $label) -Detail ('Encrypted to {0} (not mail-enabled security groups)' -f ($individuals -join ', '))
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
            Get-EvidenceItem -Item ('{0} / {1}' -f $rule.ParentPolicyName, $rule.Name) -Detail ('Reports to {0} with {1}' -f $rule.GenerateIncidentReport, ($content -join ', '))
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
        sites and system sites are skipped.
    .PARAMETER Sources
        Needs Joined/Sites.csv.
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
    $sites = @(Get-CheckSourceRow -Sources $Sources -Source 'Joined/Sites.csv' -Columns 'Url', 'Title', 'IsPersonalSite', 'IsSystemSite', 'AllowsExternalSharing', 'SharingCapability')
    $pattern = '(?<![A-Za-z])(' + (($keywords | ForEach-Object { [regex]::Escape($_) }) -join '|') + ')'
    $regex = New-Object System.Text.RegularExpressions.Regex -ArgumentList $pattern, ([System.Text.RegularExpressions.RegexOptions]::IgnoreCase)

    $shared = @($sites | Where-Object { ((ConvertTo-BoolValue -Value $_.IsPersonalSite) -ne $true) -and ((ConvertTo-BoolValue -Value $_.IsSystemSite) -ne $true) -and ((ConvertTo-BoolValue -Value $_.AllowsExternalSharing) -eq $true) })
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
            Get-EvidenceItem -Item $url -Detail ('{0}; sharing {1}; keyword {2}' -f $site.Title, $site.SharingCapability, ($found -join ', '))
        }
    }
    $evidence = @($evidence)
    Get-CheckOutcome -Fired ($evidence.Count -gt 0) -Evidence $evidence -Detail ('{0} site(s) with external sharing checked; none has a sensitive keyword.' -f $shared.Count)
}

function Get-EnabledPolicyName {
    <#
    .SYNOPSIS
        Returns a lookup of DLP policy names that are enabled (not switched off).
    .PARAMETER Policies
        DlpPolicies.csv rows.
    .EXAMPLE
        $enabled = Get-EnabledPolicyName -Policies $policies
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [AllowNull()][AllowEmptyCollection()][object[]]$Policies
    )
    $names = @{}
    foreach ($policy in @($Policies | Where-Object { $null -ne $_ })) {
        if ((ConvertTo-BoolValue -Value $policy.Enabled) -eq $true) { $names[[string]$policy.Name] = $policy }
    }
    return $names
}

function Test-CopilotDlpEnforcement {
    <#
    .SYNOPSIS
        DLP-008: fires when the only enabled Copilot DLP coverage is in test or simulation mode,
        or is only a Microsoft-created default policy.
    .DESCRIPTION
        Does not fire when no enabled policy covers Copilot at all (DLP-006 covers that). A
        policy counts as enforcing when its Mode is in enforceModes and it is not a default
        policy. A default policy is one whose CreatedBy or LastModifiedBy is in
        defaultCreators, or whose name matches defaultNamePatterns.
        # VERIFY: the Mode values for test and simulation, and how Microsoft-created default
        # Copilot DLP policies are named and attributed in CreatedBy and LastModifiedBy.
    .PARAMETER Sources
        Needs Purview/DlpPolicies.csv.
    .PARAMETER Parameters
        enforceModes, defaultCreators, defaultNamePatterns.
    .EXAMPLE
        Test-CopilotDlpEnforcement -Sources $sources -Parameters $rule.Parameters
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][hashtable]$Sources,
        [AllowNull()]$Parameters
    )
    $enforceModes = @(@(Get-RuleParameter -Parameters $Parameters -Name 'enforceModes' -Default @('Enable')) | ForEach-Object { [string]$_ })
    $creators = @(@(Get-RuleParameter -Parameters $Parameters -Name 'defaultCreators' -Default @('Microsoft Corporation')) | ForEach-Object { [string]$_ })
    $namePatterns = @(@(Get-RuleParameter -Parameters $Parameters -Name 'defaultNamePatterns' -Default @()) | ForEach-Object { [string]$_ })
    $policies = @(Get-CheckSourceRow -Sources $Sources -Source 'Purview/DlpPolicies.csv' -Columns 'Name', 'Mode', 'Enabled', 'AppliesToCopilot', 'CreatedBy', 'LastModifiedBy')
    $copilot = @($policies | Where-Object { ((ConvertTo-BoolValue -Value $_.Enabled) -eq $true) -and ((ConvertTo-BoolValue -Value $_.AppliesToCopilot) -eq $true) })
    if ($copilot.Count -eq 0) { return (Get-CheckOutcome -Fired $false -Detail 'No enabled policy covers Copilot (see DLP-006).') }

    $enforcing = 0
    $evidence = foreach ($policy in $copilot) {
        $name = [string]$policy.Name
        $isDefault = ($creators -contains [string]$policy.CreatedBy) -or ($creators -contains [string]$policy.LastModifiedBy) -or
            (@($namePatterns | Where-Object { $name -like $_ }).Count -gt 0)
        $isEnforced = $enforceModes -contains [string]$policy.Mode
        if ($isEnforced -and -not $isDefault) { $enforcing++; continue }
        $why = @()
        if (-not $isEnforced) { $why += ('mode {0}' -f $policy.Mode) }
        if ($isDefault) { $why += 'Microsoft-created default policy' }
        Get-EvidenceItem -Item $name -Detail ($why -join '; ')
    }
    $evidence = @($evidence)
    Get-CheckOutcome -Fired ($enforcing -eq 0) -Evidence $evidence -Rows $copilot.Count -Detail ('{0} of {1} Copilot DLP policies enforce.' -f $enforcing, $copilot.Count)
}

function Test-DisabledRuleInEnabledPolicy {
    <#
    .SYNOPSIS
        DLP-009: fires when a disabled rule sits in an enabled DLP policy.
    .PARAMETER Sources
        Needs Purview/DlpRules.csv and Purview/DlpPolicies.csv.
    .PARAMETER Parameters
        Not used.
    .EXAMPLE
        Test-DisabledRuleInEnabledPolicy -Sources $sources
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Parameters', Justification = 'Every check has the same parameters.')]
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][hashtable]$Sources,
        [AllowNull()]$Parameters
    )
    $enabled = Get-EnabledPolicyName -Policies @(Get-CheckSourceRow -Sources $Sources -Source 'Purview/DlpPolicies.csv' -Columns 'Name', 'Enabled')
    $rules = @(Get-CheckSourceRow -Sources $Sources -Source 'Purview/DlpRules.csv' -Columns 'ParentPolicyName', 'Name', 'Disabled')
    $inEnabled = @($rules | Where-Object { $enabled.ContainsKey([string]$_.ParentPolicyName) })
    $evidence = foreach ($rule in $inEnabled) {
        if ((ConvertTo-BoolValue -Value $rule.Disabled) -eq $true) {
            Get-EvidenceItem -Item ('{0} / {1}' -f $rule.ParentPolicyName, $rule.Name) -Detail 'Rule disabled in an enabled policy'
        }
    }
    $evidence = @($evidence)
    Get-CheckOutcome -Fired ($evidence.Count -gt 0) -Evidence $evidence -Rows $inEnabled.Count -Detail ('{0} rule(s) in enabled policies checked; none is disabled.' -f $inEnabled.Count)
}

function Test-DlpSitCoverage {
    <#
    .SYNOPSIS
        DLP-010, DLP-011, DLP-012: fires when no enabled rule in an enabled DLP policy references
        any sensitive information type that matches sitPatterns.
    .DESCRIPTION
        Matches the type names in DlpRules.csv SensitiveInformationTypes, which lists each type
        as 'Name (min, max, confidence)'. Types used only inside an advanced rule are read from
        that column too when the collector could parse them.
        # VERIFY: the built-in type names in the tenant (they can be renamed between releases).
    .PARAMETER Sources
        Needs Purview/DlpRules.csv and Purview/DlpPolicies.csv.
    .PARAMETER Parameters
        sitPatterns: wildcard patterns for the type names. label: what the types are, for the evidence.
    .EXAMPLE
        Test-DlpSitCoverage -Sources $sources -Parameters @{ sitPatterns = @('U.S. Social Security Number*'); label = 'U.S. SSN' }
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][hashtable]$Sources,
        [AllowNull()]$Parameters
    )
    $patterns = @(@(Get-RuleParameter -Parameters $Parameters -Name 'sitPatterns' -Default @()) | ForEach-Object { [string]$_ } | Where-Object { $_ })
    if ($patterns.Count -eq 0) { throw 'This check needs at least one pattern in parameters.sitPatterns.' }
    $label = [string](Get-RuleParameter -Parameters $Parameters -Name 'label' -Default 'these types')
    $enabled = Get-EnabledPolicyName -Policies @(Get-CheckSourceRow -Sources $Sources -Source 'Purview/DlpPolicies.csv' -Columns 'Name', 'Enabled')
    $rules = @(Get-CheckSourceRow -Sources $Sources -Source 'Purview/DlpRules.csv' -Columns 'ParentPolicyName', 'Name', 'Disabled', 'SensitiveInformationTypes')
    $active = @($rules | Where-Object { $enabled.ContainsKey([string]$_.ParentPolicyName) -and ((ConvertTo-BoolValue -Value $_.Disabled) -ne $true) })

    $covering = New-Object System.Collections.Generic.List[string]
    foreach ($rule in $active) {
        foreach ($entry in @(Get-TextList -Text ([string]$rule.SensitiveInformationTypes))) {
            $typeName = ($entry -replace '\s*\([^()]*\)\s*$', '').Trim()
            if (@($patterns | Where-Object { $typeName -like $_ }).Count -gt 0) {
                $covering.Add(('{0} / {1}: {2}' -f $rule.ParentPolicyName, $rule.Name, $typeName))
            }
        }
    }
    if ($covering.Count -gt 0) {
        return (Get-CheckOutcome -Fired $false -Rows $active.Count -Detail ('{0} covered by {1}' -f $label, ($covering -join '; ')))
    }
    $evidence = @(Get-EvidenceItem -Item $label -Detail ('No enabled rule in an enabled policy references {0} ({1} active rule(s) checked)' -f ($patterns -join ', '), $active.Count))
    Get-CheckOutcome -Fired $true -Evidence $evidence -Rows $active.Count -Summary ('No enabled DLP rule covers {0}' -f $label)
}

function Test-HighlyConfidentialOrgWideAccess {
    <#
    .SYNOPSIS
        LBL-008: fires when an encrypted label in the Highly Confidential tier grants rights to
        the whole organization: a tenant domain, or an everyone entry.
    .DESCRIPTION
        A rights entry counts as org-wide when it equals one of the tenant's verified domains
        (TenantInfo.csv) or one of orgWideEntries. The tier is matched on the label path with
        tierPatterns, as in LBL-007.
        # VERIFY: how 'all users and groups in your organization' appears in RightsIdentities
        # (the shipped orgWideEntries list is a guess).
    .PARAMETER Sources
        Needs Purview/Labels.csv and Licensing/TenantInfo.csv.
    .PARAMETER Parameters
        tierPatterns, orgWideEntries.
    .EXAMPLE
        Test-HighlyConfidentialOrgWideAccess -Sources $sources -Parameters $rule.Parameters
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][hashtable]$Sources,
        [AllowNull()]$Parameters
    )
    $patterns = @(Get-RuleParameter -Parameters $Parameters -Name 'tierPatterns' -Default @('Highly Confidential*'))
    $orgWide = @(@(Get-RuleParameter -Parameters $Parameters -Name 'orgWideEntries' -Default @('AuthenticatedUsers')) | ForEach-Object { ([string]$_).ToLowerInvariant() })
    $labels = @(Get-CheckSourceRow -Sources $Sources -Source 'Purview/Labels.csv' -Columns 'Path', 'Guid', 'Disabled', 'HasEncryption', 'RightsIdentities')
    $tenant = @(Get-CheckSourceRow -Sources $Sources -Source 'Licensing/TenantInfo.csv' -Columns 'VerifiedDomains')
    $domains = @{}
    foreach ($row in $tenant) {
        foreach ($domain in @(Get-TextList -Text ([string]$row.VerifiedDomains))) { $domains[$domain.ToLowerInvariant()] = $true }
    }
    $tier = @($labels | Where-Object {
            $path = [string]$_.Path
            ((ConvertTo-BoolValue -Value $_.HasEncryption) -eq $true) -and
            ((ConvertTo-BoolValue -Value $_.Disabled) -ne $true) -and
            (@($patterns | Where-Object { $path -like $_ }).Count -gt 0)
        })
    $evidence = foreach ($label in $tier) {
        $wide = @(Get-TextList -Text ([string]$label.RightsIdentities) | Where-Object {
                $key = $_.ToLowerInvariant()
                $domains.ContainsKey($key) -or ($orgWide -contains $key)
            })
        if ($wide.Count -gt 0) {
            Get-EvidenceItem -Item (Get-LabelRowReference -Row $label) -Detail ('Encrypted to {0} (whole organization)' -f ($wide -join ', '))
        }
    }
    $evidence = @($evidence)
    Get-CheckOutcome -Fired ($evidence.Count -gt 0) -Evidence $evidence -Rows $tier.Count -Detail ('{0} encrypted label(s) in the tier checked; none is encrypted to the whole organization.' -f $tier.Count)
}

function Test-LabelPolicyDefault {
    <#
    .SYNOPSIS
        LBL-010: fires for a label policy that neither makes labeling mandatory nor sets a
        default label for documents or for email.
    .DESCRIPTION
        A policy is listed when its mandatory setting is not true and its defaultlabelid or
        outlookdefaultlabel is blank or None. A policy with mandatory labeling is never listed.
    .PARAMETER Sources
        Needs Purview/LabelPolicySettings.csv.
    .PARAMETER Parameters
        Not used.
    .EXAMPLE
        Test-LabelPolicyDefault -Sources $sources
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Parameters', Justification = 'Every check has the same parameters.')]
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][hashtable]$Sources,
        [AllowNull()]$Parameters
    )
    $settings = @(Get-CheckSourceRow -Sources $Sources -Source 'Purview/LabelPolicySettings.csv' -Columns 'Policy', 'Key', 'Value', 'Present')
    $byPolicy = [ordered]@{}
    foreach ($setting in $settings) {
        $policy = [string]$setting.Policy
        if (-not $byPolicy.Contains($policy)) { $byPolicy[$policy] = @{} }
        if ((ConvertTo-BoolValue -Value $setting.Present) -eq $true) { $byPolicy[$policy][([string]$setting.Key).ToLowerInvariant()] = [string]$setting.Value }
    }
    $evidence = foreach ($policy in @($byPolicy.Keys)) {
        $values = $byPolicy[$policy]
        $mandatory = ($values.ContainsKey('mandatory')) -and ((ConvertTo-BoolValue -Value $values['mandatory']) -eq $true)
        if ($mandatory) { continue }
        $blank = @()
        foreach ($key in @('defaultlabelid', 'outlookdefaultlabel')) {
            $value = ''
            if ($values.ContainsKey($key)) { $value = ([string]$values[$key]).Trim() }
            if ((-not $value) -or ($value -ieq 'None')) { $blank += $key }
        }
        if ($blank.Count -gt 0) {
            Get-EvidenceItem -Item $policy -Detail ('Labeling not mandatory; no default label: {0}' -f ($blank -join ', '))
        }
    }
    $evidence = @($evidence)
    Get-CheckOutcome -Fired ($evidence.Count -gt 0) -Evidence $evidence -Rows $byPolicy.Count -Detail ('{0} label policy(ies) checked; each makes labeling mandatory or sets default labels.' -f $byPolicy.Count)
}

function Test-RetentionLocationCoverage {
    <#
    .SYNOPSIS
        RET-002: fires when no enabled retention policy covers any of the locationColumns.
    .DESCRIPTION
        RetentionPolicies.csv adds one column per location property found on the policies. A
        policy covers a location when that column is not empty. A column no policy has counts
        as empty.
        # VERIFY: the location that holds Copilot interactions. The shipped list uses
        # TeamsChatLocation ('Teams chats and Copilot interactions' in the portal).
    .PARAMETER Sources
        Needs Purview/RetentionPolicies.csv.
    .PARAMETER Parameters
        locationColumns, label.
    .EXAMPLE
        Test-RetentionLocationCoverage -Sources $sources -Parameters @{ locationColumns = @('TeamsChatLocation') }
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][hashtable]$Sources,
        [AllowNull()]$Parameters
    )
    $locations = @(@(Get-RuleParameter -Parameters $Parameters -Name 'locationColumns' -Default @()) | ForEach-Object { [string]$_ } | Where-Object { $_ })
    if ($locations.Count -eq 0) { throw 'This check needs at least one column in parameters.locationColumns.' }
    $label = [string](Get-RuleParameter -Parameters $Parameters -Name 'label' -Default 'this location')
    $policies = @(Get-CheckSourceRow -Sources $Sources -Source 'Purview/RetentionPolicies.csv' -Columns 'Name', 'Enabled')
    $enabled = @($policies | Where-Object { (ConvertTo-BoolValue -Value $_.Enabled) -eq $true })
    $covering = @($enabled | Where-Object {
            $policy = $_
            @($locations | Where-Object { [string](Get-PropertyValue -InputObject $policy -Name $_) }).Count -gt 0
        } | ForEach-Object { [string]$_.Name })
    if ($covering.Count -gt 0) {
        return (Get-CheckOutcome -Fired $false -Rows $enabled.Count -Detail ('{0} covered by {1}' -f $label, ($covering -join '; ')))
    }
    $evidence = @(Get-EvidenceItem -Item $label -Detail ('No enabled retention policy has {0} set ({1} enabled policy(ies) checked)' -f ($locations -join ' or '), $enabled.Count))
    Get-CheckOutcome -Fired $true -Evidence $evidence -Rows $enabled.Count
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
        'Test-SensitiveSiteExternalSharing',
        'Test-CopilotDlpEnforcement',
        'Test-DisabledRuleInEnabledPolicy',
        'Test-DlpSitCoverage',
        'Test-HighlyConfidentialOrgWideAccess',
        'Test-LabelPolicyDefault',
        'Test-RetentionLocationCoverage'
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
        'Test-CopilotDlpEnforcement' { return (Test-CopilotDlpEnforcement -Sources $Sources -Parameters $Parameters) }
        'Test-DisabledRuleInEnabledPolicy' { return (Test-DisabledRuleInEnabledPolicy -Sources $Sources -Parameters $Parameters) }
        'Test-DlpSitCoverage' { return (Test-DlpSitCoverage -Sources $Sources -Parameters $Parameters) }
        'Test-HighlyConfidentialOrgWideAccess' { return (Test-HighlyConfidentialOrgWideAccess -Sources $Sources -Parameters $Parameters) }
        'Test-LabelPolicyDefault' { return (Test-LabelPolicyDefault -Sources $Sources -Parameters $Parameters) }
        'Test-RetentionLocationCoverage' { return (Test-RetentionLocationCoverage -Sources $Sources -Parameters $Parameters) }
        default { throw ('Unknown check function: {0}' -f $Name) }
    }
}
