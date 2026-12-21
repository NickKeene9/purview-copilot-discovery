#Requires -Version 5.1
<#
.SYNOPSIS
    Data shaping for the optional (experimental) ContentExplorer and ActivityExplorer collectors.

.DESCRIPTION
    Pure functions: no cmdlet here talks to a tenant. The collectors call
    Export-ContentExplorerData and Export-ActivityExplorerData and pass the results here.

    Both cmdlets are new and lightly documented, so every property path and parameter value
    that has not been checked against a real tenant is marked # VERIFY:. The full raw output
    is always saved next to each CSV, so a wrong guess shows up as an empty column, never as
    lost data.

    Label references resolve to 'Path (guid)' through Get-LabelLookup (lib\Purview.psm1).
    A label GUID equal to the tenant ID is direct encryption, not a label. A GUID that does
    not resolve is another organization's label (IsExternalLabel). With no tenant ID, an
    unresolved GUID cannot be told apart from direct encryption, so both flags are left empty.

    Requires lib\Common.psm1 and lib\Purview.psm1.
#>

Set-StrictMode -Version 2.0

$script:GuidPattern = '^\{?[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}\}?$'

#region Shared

function Get-ExplorerColumn {
    <#
    .SYNOPSIS
        Returns the fixed column list for an optional collector CSV file.
    .PARAMETER File
        LabelItemCounts.csv, LabelActivity.csv, or LabelActivity_Summary.csv.
    .EXAMPLE
        Get-ExplorerColumn -File 'LabelItemCounts.csv'
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet('LabelItemCounts.csv', 'LabelActivity.csv', 'LabelActivity_Summary.csv')]
        [string]$File
    )
    switch ($File) {
        'LabelItemCounts.csv' { [string[]]@('Label', 'LabelGuid', 'TagName', 'Workload', 'Count', 'IsAmbiguousName', 'IsExternalLabel', 'IsDirectEncryption', 'Result', 'Error') }
        'LabelActivity.csv' { [string[]]@('Timestamp', 'Activity', 'User', 'Workload', 'Label', 'LabelGuid', 'OldLabel', 'OldLabelGuid', 'IsExternalLabel', 'IsDirectEncryption') }
        'LabelActivity_Summary.csv' { [string[]]@('Label', 'OldLabel', 'Activity', 'Workload', 'Count', 'Users', 'FirstUtc', 'LastUtc') }
    }
}

function Test-GuidText {
    <#
    .SYNOPSIS
        True when the text is a GUID, with or without braces.
    .PARAMETER Text
        Text to test.
    .EXAMPLE
        Test-GuidText -Text '7e57c0de-0000-4000-8000-000000000001'
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [AllowNull()][AllowEmptyString()][string]$Text
    )
    if (-not $Text) { return $false }
    return ($Text.Trim() -match $script:GuidPattern)
}

function ConvertTo-ExplorerLabelInfo {
    <#
    .SYNOPSIS
        Resolves a label reference from an explorer cmdlet to a label path and its flags.
    .DESCRIPTION
        Returns Label ('Path (guid)', or text saying what it is), LabelGuid, IsExternalLabel,
        and IsDirectEncryption. The flags are $null when they cannot be known: no reference,
        or an unresolved GUID with no tenant ID to compare.
    .PARAMETER Lookup
        Output of Get-LabelLookup for this tenant's labels.
    .PARAMETER Reference
        Label GUID or name, as the cmdlet returned it.
    .PARAMETER TenantId
        Tenant ID. A label GUID equal to it means direct encryption.
    .PARAMETER LabelsUnknown
        The label list could not be read, so a GUID that does not resolve is Unresolved, not
        External. Direct encryption is still detected from the tenant ID.
    .EXAMPLE
        ConvertTo-ExplorerLabelInfo -Lookup $lookup -Reference $record.SensitivityLabelId -TenantId $tenantId
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]$Lookup,
        [AllowNull()][object]$Reference,
        [AllowNull()][AllowEmptyString()][string]$TenantId,
        [switch]$LabelsUnknown
    )
    $text = ''
    if ($null -ne $Reference) { $text = ([string]$Reference).Trim() }
    if (-not $text) {
        return [pscustomobject]@{ Label = ''; LabelGuid = ''; IsExternalLabel = $null; IsDirectEncryption = $null }
    }

    $entry = Get-LabelLookupEntry -Lookup $Lookup -Reference $text
    if ($null -ne $entry) {
        return [pscustomobject]@{ Label = $entry.Reference; LabelGuid = $entry.Guid; IsExternalLabel = $false; IsDirectEncryption = $false }
    }

    if (Test-GuidText -Text $text) {
        $guid = ConvertTo-LabelKey -Id $text
        if ($TenantId -and ($guid -eq (ConvertTo-LabelKey -Id $TenantId))) {
            return [pscustomobject]@{ Label = ('Direct encryption ({0})' -f $guid); LabelGuid = $guid; IsExternalLabel = $false; IsDirectEncryption = $true }
        }
        if ($TenantId -and -not $LabelsUnknown) {
            return [pscustomobject]@{ Label = ('External label ({0})' -f $guid); LabelGuid = $guid; IsExternalLabel = $true; IsDirectEncryption = $false }
        }
        return [pscustomobject]@{ Label = ('Unresolved label ({0})' -f $guid); LabelGuid = $guid; IsExternalLabel = $null; IsDirectEncryption = $null }
    }

    if ($Lookup.Ambiguous.ContainsKey($text.ToLowerInvariant())) {
        return [pscustomobject]@{ Label = ('Ambiguous label name ({0})' -f $text); LabelGuid = ''; IsExternalLabel = $false; IsDirectEncryption = $false }
    }
    # A name that is not one of this tenant's labels: deleted, renamed, or from elsewhere.
    return [pscustomobject]@{ Label = ('Unknown label ({0})' -f $text); LabelGuid = ''; IsExternalLabel = $null; IsDirectEncryption = $null }
}

function ConvertTo-CellValue {
    <#
    .SYNOPSIS
        Returns '' for a null value, so CSV cells are written the same way by Windows PowerShell 5.1 and PowerShell 7.
    .PARAMETER Value
        Cell value.
    .EXAMPLE
        ConvertTo-CellValue -Value $row.IsExternalLabel
    #>
    [CmdletBinding()]
    [OutputType([string], [object])]
    param(
        [AllowNull()][object]$Value
    )
    if ($null -eq $Value) { return '' }
    return $Value
}

function Get-TenantIdFromRun {
    <#
    .SYNOPSIS
        Reads the tenant ID from raw\Licensing\TenantInfo.csv in a run folder. Returns null when it is not there.
    .PARAMETER RunFolder
        Run folder.
    .EXAMPLE
        Get-TenantIdFromRun -RunFolder $OutputPath
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][string]$RunFolder
    )
    $path = Join-Path -Path (Join-Path -Path (Join-Path -Path $RunFolder -ChildPath 'raw') -ChildPath 'Licensing') -ChildPath 'TenantInfo.csv'
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
    $row = @(Import-Csv -LiteralPath $path) | Select-Object -First 1
    if ($null -eq $row) { return $null }
    $id = [string](Get-PropertyValue -InputObject $row -Name 'TenantId')
    if (Test-GuidText -Text $id) { return (ConvertTo-LabelKey -Id $id) }
    return $null
}

#endregion

#region Content explorer

function Get-ContentExplorerWorkload {
    <#
    .SYNOPSIS
        Lists the workloads label item counts are fetched for, one Export-ContentExplorerData call each.
    .EXAMPLE
        Get-ContentExplorerWorkload
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    # VERIFY: the -Workload values Export-ContentExplorerData accepts. The documentation names
    # Exchange, SharePoint, OneDrive, and Teams; some versions may want EXO, SPO, ODB.
    'Exchange'
    'SharePoint'
    'OneDrive'
    'Teams'
}

function Get-ContentExplorerTag {
    <#
    .SYNOPSIS
        Lists the -TagName values to query: one per distinct label display name, plus the tenant ID.
    .DESCRIPTION
        Content explorer names labels by display name, and sub-label display names often repeat
        under different parents. A display name used by more than one label is queried once,
        and its count cannot be split between those labels: IsAmbiguousName is true and Label
        lists every label that shares the name.

        The tenant ID is queried as a tag too, for items with direct encryption. It is left out
        when the tenant ID is not known.
    .PARAMETER Lookup
        Output of Get-LabelLookup.
    .PARAMETER TenantId
        Tenant ID, or empty.
    .EXAMPLE
        Get-ContentExplorerTag -Lookup $lookup -TenantId $tenantId
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]$Lookup,
        [AllowNull()][AllowEmptyString()][string]$TenantId
    )
    # VERIFY: -TagName takes the label display name (what content explorer shows). If it
    # takes Name or a GUID instead, change the property read here.
    $groups = @{}
    $order = New-Object System.Collections.Generic.List[string]
    foreach ($entry in @($Lookup.Entries)) {
        $tagName = [string]$entry.DisplayName
        if (-not $tagName) { $tagName = [string]$entry.Name }
        if (-not $tagName) { continue }
        $key = $tagName.ToLowerInvariant()
        if (-not $groups.ContainsKey($key)) {
            $groups[$key] = New-Object System.Collections.Generic.List[object]
            $order.Add($tagName)
        }
        $groups[$key].Add($entry)
    }
    $order.Sort([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($tagName in $order) {
        $members = @($groups[$tagName.ToLowerInvariant()] | Sort-Object -Property Path)
        $guid = ''
        if ($members.Count -eq 1) { $guid = $members[0].Guid }
        [pscustomobject][ordered]@{
            TagName            = $tagName
            Label              = (@($members | ForEach-Object { $_.Reference }) -join '; ')
            LabelGuid          = $guid
            IsAmbiguousName    = ($members.Count -gt 1)
            IsExternalLabel    = $false
            IsDirectEncryption = $false
        }
    }
    if (Test-GuidText -Text $TenantId) {
        $id = ConvertTo-LabelKey -Id $TenantId
        # VERIFY: content explorer reports items with direct encryption under the tenant ID as the tag name.
        [pscustomobject][ordered]@{
            TagName            = $id
            Label              = ('Direct encryption ({0})' -f $id)
            LabelGuid          = $id
            IsAmbiguousName    = $false
            IsExternalLabel    = $false
            IsDirectEncryption = $true
        }
    }
}

function Get-ContentExplorerSummaryRecord {
    <#
    .SYNOPSIS
        Returns the summary record from Export-ContentExplorerData output, or null.
    .DESCRIPTION
        The cmdlet returns the summary (TotalCount, MorePagesAvailable, PageCookie,
        RecordsReturned) as the first object, followed by the items. Only the summary is
        kept, so no file names or paths are stored.
    .PARAMETER Response
        Output of one Export-ContentExplorerData call.
    .EXAMPLE
        Get-ContentExplorerSummaryRecord -Response @($response)
    #>
    [CmdletBinding()]
    [OutputType([object])]
    param(
        [AllowNull()][AllowEmptyCollection()][object[]]$Response
    )
    # VERIFY: the first object holds TotalCount, MorePagesAvailable, PageCookie, and RecordsReturned.
    foreach ($item in @($Response)) {
        if ($null -eq $item) { continue }
        foreach ($name in @('TotalCount', 'MorePagesAvailable', 'PageCookie', 'RecordsReturned')) {
            if ($item.PSObject.Properties[$name]) { return $item }
        }
        return $null
    }
    return $null
}

function ConvertTo-LabelItemCountRow {
    <#
    .SYNOPSIS
        Builds LabelItemCounts.csv rows from the content explorer query results.
    .DESCRIPTION
        One row per tag and workload. Result is Success (TotalCount read), Unparsed (the
        cmdlet answered but no TotalCount was found; see LabelItemCounts_Full.json), or
        Failed (the call threw).
    .PARAMETER Queries
        Objects with TagName, Workload, Summary, and Error, as saved in LabelItemCounts_Full.json.
    .PARAMETER Tags
        Output of Get-ContentExplorerTag.
    .EXAMPLE
        ConvertTo-LabelItemCountRow -Queries $queries -Tags $tags
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()][AllowEmptyCollection()][object[]]$Queries,
        [AllowNull()][AllowEmptyCollection()][object[]]$Tags
    )
    $tagMap = @{}
    foreach ($tag in @($Tags | Where-Object { $null -ne $_ })) { $tagMap[([string]$tag.TagName).ToLowerInvariant()] = $tag }

    foreach ($query in @($Queries | Where-Object { $null -ne $_ })) {
        $tagName = [string](Get-PropertyValue -InputObject $query -Name 'TagName')
        $tag = $null
        if ($tagMap.ContainsKey($tagName.ToLowerInvariant())) { $tag = $tagMap[$tagName.ToLowerInvariant()] }
        $errorText = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $query -Name 'Error')
        $summary = Get-PropertyValue -InputObject $query -Name 'Summary'

        $count = $null
        $result = 'Failed'
        if (-not $errorText) {
            $total = Get-PropertyValue -InputObject $summary -Name 'TotalCount'
            $parsed = 0
            if (($null -ne $total) -and [int]::TryParse([string]$total, [ref]$parsed)) {
                $count = $parsed
                $result = 'Success'
            }
            else {
                $result = 'Unparsed'
                $errorText = 'The response had no TotalCount. See LabelItemCounts_Full.json.'
            }
        }

        $label = $tagName
        $guid = ''
        $ambiguous = $false
        $external = $null
        $direct = $null
        if ($null -ne $tag) {
            $label = $tag.Label
            $guid = $tag.LabelGuid
            $ambiguous = [bool]$tag.IsAmbiguousName
            $external = $tag.IsExternalLabel
            $direct = $tag.IsDirectEncryption
        }

        [pscustomobject][ordered]@{
            Label              = $label
            LabelGuid          = $guid
            TagName            = $tagName
            Workload           = [string](Get-PropertyValue -InputObject $query -Name 'Workload')
            Count              = ConvertTo-CellValue -Value $count
            IsAmbiguousName    = $ambiguous
            IsExternalLabel    = ConvertTo-CellValue -Value $external
            IsDirectEncryption = ConvertTo-CellValue -Value $direct
            Result             = $result
            Error              = $errorText
        }
    }
}

#endregion

#region Activity explorer

function Get-ActivityExplorerFilter {
    <#
    .SYNOPSIS
        Returns the -Filter1 value for label applied, changed, and removed events.
    .EXAMPLE
        Get-ActivityExplorerFilter
    #>
    [CmdletBinding()]
    [OutputType([string[]], [System.Array])]
    param()
    # VERIFY: the filter form (first element is the field, the rest are values joined with OR)
    # and the activity value names.
    , [string[]]@('Activity', 'LabelApplied', 'LabelChanged', 'LabelRemoved')
}

function ConvertFrom-ActivityExplorerPage {
    <#
    .SYNOPSIS
        Reads one page of Export-ActivityExplorerData -OutputFormat Json output.
    .DESCRIPTION
        Returns Records (parsed from ResultData), RecordCount, LastPage, and WaterMark (the
        -PageCookie for the next page). LastPage is true when the page says so, or when it has
        no watermark, so paging always ends.
    .PARAMETER Page
        One object returned by Export-ActivityExplorerData.
    .EXAMPLE
        ConvertFrom-ActivityExplorerPage -Page $page
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()][object]$Page
    )
    # VERIFY: Export-ActivityExplorerData returns RecordCount, LastPage, WaterMark, and
    # ResultData (a JSON string with -OutputFormat Json).
    $records = @()
    $data = Get-PropertyValue -InputObject $Page -Name 'ResultData'
    if ($data -is [string]) {
        if ($data.Trim()) { $records = @($data | ConvertFrom-Json | ForEach-Object { $_ }) }
    }
    elseif ($null -ne $data) {
        $records = @($data | ForEach-Object { $_ })
    }
    $records = @($records | Where-Object { $null -ne $_ })

    $watermark = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $Page -Name 'WaterMark')
    $lastValue = ConvertTo-BoolValue -Value (Get-PropertyValue -InputObject $Page -Name 'LastPage')
    $last = ($lastValue -eq $true) -or (-not $watermark)

    $count = $records.Count
    $reported = Get-PropertyValue -InputObject $Page -Name 'RecordCount'
    $parsed = 0
    if (($null -ne $reported) -and [int]::TryParse([string]$reported, [ref]$parsed)) { $count = $parsed }

    [pscustomobject]@{
        Records     = [object[]]$records
        RecordCount = $count
        LastPage    = $last
        WaterMark   = $watermark
    }
}

function Get-ActivityValue {
    <#
    .SYNOPSIS
        Returns the first non-empty value among candidate property paths of an activity record.
    .PARAMETER Record
        Activity explorer record.
    .PARAMETER Names
        Candidate property names or dotted paths, in order.
    .EXAMPLE
        Get-ActivityValue -Record $record -Names 'Happened', 'CreationTime'
    #>
    [CmdletBinding()]
    [OutputType([object])]
    param(
        [AllowNull()][object]$Record,
        [Parameter(Mandatory = $true)][string[]]$Names
    )
    foreach ($name in $Names) {
        $value = Get-PropertyValue -InputObject $Record -Name $name
        if (($null -ne $value) -and ([string]$value).Trim()) { return $value }
    }
    return $null
}

function Get-CombinedExplorerFlag {
    <#
    .SYNOPSIS
        Combines the flag of the new and the old label of an event: true if either is true,
        false if either is known, and null when neither can be known.
    .PARAMETER First
        Flag of the new label (true, false, or null).
    .PARAMETER Second
        Flag of the old label (true, false, or null).
    .EXAMPLE
        Get-CombinedExplorerFlag -First $label.IsExternalLabel -Second $old.IsExternalLabel
    #>
    [CmdletBinding()]
    [OutputType([bool], [object])]
    param(
        [AllowNull()][object]$First,
        [AllowNull()][object]$Second
    )
    if (($First -eq $true) -or ($Second -eq $true)) { return $true }
    if (($First -eq $false) -or ($Second -eq $false)) { return $false }
    return $null
}

function ConvertTo-LabelActivityRow {
    <#
    .SYNOPSIS
        Builds LabelActivity.csv rows from activity explorer records, oldest first.
    .PARAMETER Records
        Parsed activity explorer records.
    .PARAMETER Lookup
        Output of Get-LabelLookup.
    .PARAMETER TenantId
        Tenant ID, or empty.
    .PARAMETER LabelsUnknown
        The label list could not be read. See ConvertTo-ExplorerLabelInfo.
    .EXAMPLE
        ConvertTo-LabelActivityRow -Records $records -Lookup $lookup -TenantId $tenantId
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()][AllowEmptyCollection()][object[]]$Records,
        [Parameter(Mandatory = $true)]$Lookup,
        [AllowNull()][AllowEmptyString()][string]$TenantId,
        [switch]$LabelsUnknown
    )
    # VERIFY: record property names. Each column reads the first candidate that has a value.
    $timeNames = @('Happened', 'CreationTime', 'TimeStamp', 'Timestamp')
    $userNames = @('User', 'UserId', 'UserPrincipalName')
    $labelNames = @('SensitivityLabelId', 'SensitivityLabel', 'LabelId', 'SensitivityLabelEventData.SensitivityLabelId')
    $oldLabelNames = @('OldSensitivityLabelId', 'OldSensitivityLabel', 'PreviousSensitivityLabelId', 'SensitivityLabelEventData.OldSensitivityLabelId')

    $rows = foreach ($record in @($Records | Where-Object { $null -ne $_ })) {
        $label = ConvertTo-ExplorerLabelInfo -Lookup $Lookup -Reference (Get-ActivityValue -Record $record -Names $labelNames) -TenantId $TenantId -LabelsUnknown:$LabelsUnknown
        $old = ConvertTo-ExplorerLabelInfo -Lookup $Lookup -Reference (Get-ActivityValue -Record $record -Names $oldLabelNames) -TenantId $TenantId -LabelsUnknown:$LabelsUnknown
        $external = Get-CombinedExplorerFlag -First $label.IsExternalLabel -Second $old.IsExternalLabel
        $direct = Get-CombinedExplorerFlag -First $label.IsDirectEncryption -Second $old.IsDirectEncryption
        [pscustomobject][ordered]@{
            Timestamp          = ConvertTo-DateText -Value (Get-ActivityValue -Record $record -Names $timeNames)
            Activity           = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $record -Name 'Activity')
            User               = ConvertTo-TextValue -Value (Get-ActivityValue -Record $record -Names $userNames)
            Workload           = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $record -Name 'Workload')
            Label              = $label.Label
            LabelGuid          = $label.LabelGuid
            OldLabel           = $old.Label
            OldLabelGuid       = $old.LabelGuid
            IsExternalLabel    = ConvertTo-CellValue -Value $external
            IsDirectEncryption = ConvertTo-CellValue -Value $direct
        }
    }
    @($rows) | Sort-Object -Property Timestamp, Activity, User, Label
}

function ConvertTo-LabelActivitySummaryRow {
    <#
    .SYNOPSIS
        Builds LabelActivity_Summary.csv: event counts by label, old label, activity, and workload.
    .DESCRIPTION
        OldLabel keeps changes apart by where they came from, so a downgrade (for example
        Highly Confidential changed to General) is its own row, and a removal shows the label
        that was removed. Users is the number of distinct users. FirstUtc and LastUtc are the earliest and
        latest timestamps. Rows are sorted by count, highest first, then by label.
    .PARAMETER Rows
        Output of ConvertTo-LabelActivityRow.
    .EXAMPLE
        ConvertTo-LabelActivitySummaryRow -Rows $rows
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()][AllowEmptyCollection()][object[]]$Rows
    )
    $groups = @{}
    $keys = New-Object System.Collections.Generic.List[string]
    foreach ($row in @($Rows | Where-Object { $null -ne $_ })) {
        $key = '{0}|{1}|{2}|{3}' -f $row.Label, $row.OldLabel, $row.Activity, $row.Workload
        if (-not $groups.ContainsKey($key)) {
            $groups[$key] = New-Object System.Collections.Generic.List[object]
            $keys.Add($key)
        }
        $groups[$key].Add($row)
    }
    $summary = foreach ($key in $keys) {
        $items = $groups[$key].ToArray()
        $times = @($items | ForEach-Object { $_.Timestamp } | Where-Object { $_ } | Sort-Object)
        $first = ''
        $last = ''
        if ($times.Count -gt 0) {
            $first = $times[0]
            $last = $times[$times.Count - 1]
        }
        [pscustomobject][ordered]@{
            Label    = $items[0].Label
            OldLabel = $items[0].OldLabel
            Activity = $items[0].Activity
            Workload = $items[0].Workload
            Count    = $items.Count
            Users    = @($items | ForEach-Object { ([string]$_.User).ToLowerInvariant() } | Where-Object { $_ } | Sort-Object -Unique).Count
            FirstUtc = $first
            LastUtc  = $last
        }
    }
    @($summary) | Sort-Object -Property @{ Expression = { $_.Count }; Descending = $true }, Label, OldLabel, Activity, Workload
}

#endregion

Export-ModuleMember -Function @(
    'Get-ExplorerColumn',
    'Test-GuidText',
    'ConvertTo-ExplorerLabelInfo',
    'ConvertTo-CellValue',
    'Get-TenantIdFromRun',
    'Get-ContentExplorerWorkload',
    'Get-ContentExplorerTag',
    'Get-ContentExplorerSummaryRecord',
    'ConvertTo-LabelItemCountRow',
    'Get-ActivityExplorerFilter',
    'ConvertFrom-ActivityExplorerPage',
    'Get-ActivityValue',
    'Get-CombinedExplorerFlag',
    'ConvertTo-LabelActivityRow',
    'ConvertTo-LabelActivitySummaryRow'
)
