#Requires -Version 5.1
<#
.SYNOPSIS
    Data shaping for the Purview collector: labels, label policies, DLP, auto-labeling,
    sensitive information types, retention, audit, IRM, and mail-enabled security groups.

.DESCRIPTION
    No function here calls a tenant. The collector reads the objects with Get-* cmdlets and
    these functions turn them into the CSV rows, so they can be tested with the contoso
    fixtures and no connection.

    Several Purview properties are nested or JSON strings, and their shape differs between
    module versions (Get-Label LabelActions and Settings, label policy Settings, DLP rule
    conditions). Every parser here accepts the forms seen so far and falls back to an empty
    value instead of failing. Property paths not yet confirmed against a real object carry a
    # VERIFY: comment. The collector also saves every raw object as JSON, so nothing is lost
    when a parser misses a value.

    Requires lib\Common.psm1.
#>

Set-StrictMode -Version 2.0

$script:HighlightedPolicySettings = @(
    'mandatory',
    'defaultlabelid',
    'requiredowngradejustification',
    'outlookdefaultlabel',
    'teamworkdefaultlabelid',
    'siteandgroupdefaultlabelid',
    'disablemandatoryinoutlook'
)
# Policy setting keys whose value is a label ID (or 'None').
$script:LabelValuedSettings = @('defaultlabelid', 'outlookdefaultlabel', 'teamworkdefaultlabelid', 'siteandgroupdefaultlabelid', 'powerbidefaultlabelid')
$script:LegacyOwnerIdentity = 'IPC_USER_ID_OWNER'
$script:LocationPropertyPattern = '(?i)Location(Exception)?$'
$script:GuidPattern = '(?i)^\{?[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\}?$'

#region General helpers

# Fixed columns of each CSV, in order. Used for the header of an empty file. Location columns are
# added after these, one per location property found on the objects.
$script:FileColumns = @{
    'Labels.csv'                    = @('Path', 'DisplayName', 'Name', 'Guid', 'ImmutableId', 'ParentId', 'ParentPath', 'Priority', 'ContentType', 'Disabled', 'IsParent', 'IsSubLabel', 'HasEncryption', 'EncryptionType', 'RemovesProtection', 'RightsDefinitions', 'RightsIdentities', 'OfflineAccessDays', 'ContentExpiration', 'TemplateId', 'HeaderText', 'FooterText', 'WatermarkText', 'HasLegacyOwnerEntry', 'LabelActionTypes', 'Reference')
    'LabelPolicies.csv'             = @('Name', 'Guid', 'Mode', 'Enabled', 'Priority', 'LabelCount', 'Labels', 'ExchangeLocation', 'ExchangeLocationException', 'ModernGroupLocation', 'ModernGroupLocationException')
    'LabelPolicySettings.csv'       = @('Policy', 'Key', 'Value', 'ResolvedLabel', 'Present', 'IsHighlighted')
    'DlpPolicies.csv'               = @('Name', 'Guid', 'Mode', 'Enabled', 'Workload', 'Priority', 'AppliesToCopilot', 'CreatedBy', 'WhenCreated', 'LastModifiedBy', 'Locations')
    'DlpRules.csv'                  = @('ParentPolicyName', 'Name', 'Guid', 'Disabled', 'Priority', 'SensitiveInformationTypes', 'SensitiveTypeCount', 'UsesAdvancedRule', 'AccessScope', 'BlockAccess', 'BlockAccessScope', 'RestrictAccess', 'NotifyUser', 'NotifyPolicyTipCustomText', 'GenerateIncidentReport', 'IncidentReportContent', 'ReportSeverityLevel', 'GenerateAlert', 'NotifyAllowOverride', 'OverridesAllowed')
    'DlpRules_LabelCheck.csv'       = @('ParentPolicyName', 'Rule', 'ReferencesLabels', 'ReferencedLabelCount', 'ReferencedLabels')
    'AutoLabelPolicies.csv'         = @('Name', 'Guid', 'Mode', 'Enabled', 'Workload', 'Priority', 'LabelApplied')
    'AutoLabelRules.csv'            = @('ParentPolicyName', 'Name', 'Guid', 'Disabled', 'Priority', 'Workload', 'SensitiveInformationTypes', 'SensitiveTypeCount', 'UsesAdvancedRule', 'OtherConditions')
    'CustomSITs.csv'                = @('Name', 'Id', 'Publisher', 'Type', 'RecommendedConfidence', 'RulePackId', 'Description')
    'RetentionPolicies.csv'         = @('Name', 'Guid', 'Enabled', 'Mode', 'Workload', 'DistributionStatus')
    'RetentionRules.csv'            = @('Policy', 'Name', 'Guid', 'Mode', 'Disabled', 'Workload', 'RetentionDuration', 'RetentionDurationDisplayHint', 'RetentionComplianceAction', 'ExpirationDateOption', 'ApplyComplianceTag', 'PublishComplianceTag')
    'AuditConfig.csv'               = @('UnifiedAuditLogIngestionEnabled', 'AdminAuditLogEnabled', 'Source')
    'IRMConfig.csv'                 = @('AzureRMSLicensingEnabled', 'SimplifiedClientAccessEnabled', 'DecryptAttachmentsForEncryptOnly', 'InternalLicensingEnabled')
    'MailEnabledSecurityGroups.csv' = @('Name', 'DisplayName', 'PrimarySmtpAddress', 'ExternalDirectoryObjectId', 'HiddenFromAddressListsEnabled', 'MemberJoinRestriction', 'ManagedBy', 'MemberCount', 'MemberCountError')
}

function Get-PurviewColumn {
    <#
    .SYNOPSIS
        Returns the fixed columns of one Purview CSV file, in order.
    .PARAMETER File
        File name, for example DlpRules.csv.
    .EXAMPLE
        Get-PurviewColumn -File 'Labels.csv'
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory = $true)][string]$File
    )
    if (-not $script:FileColumns.ContainsKey($File)) { throw ('No column list for {0}.' -f $File) }
    [string[]]$script:FileColumns[$File]
}


function ConvertTo-BoolValue {
    <#
    .SYNOPSIS
        Converts true/false in any of the forms Purview returns to a boolean, or null.
    .PARAMETER Value
        A boolean, a 'true'/'false' string in any case, or a number.
    .EXAMPLE
        ConvertTo-BoolValue -Value 'False'
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [AllowNull()][object]$Value
    )
    if ($null -eq $Value) { return $null }
    if ($Value -is [bool]) { return $Value }
    $text = ([string]$Value).Trim()
    if ($text -eq '') { return $null }
    if ($text -ieq 'true') { return $true }
    if ($text -ieq 'false') { return $false }
    $number = 0
    if ([int]::TryParse($text, [ref]$number)) { return ($number -ne 0) }
    return $null
}

function ConvertTo-TextValue {
    <#
    .SYNOPSIS
        Returns a value as one line of text. Lists are joined with '; '.
    .PARAMETER Value
        Any value.
    .EXAMPLE
        ConvertTo-TextValue -Value $rule.NotifyUser
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowNull()][object]$Value
    )
    if ($null -eq $Value) { return '' }
    return [string](ConvertTo-FlatValue -Value $Value)
}

function ConvertTo-DateText {
    <#
    .SYNOPSIS
        Formats a date as UTC 'yyyy-MM-ddTHH:mm:ssZ', whether it arrives as a DateTime or a string.
    .DESCRIPTION
        Windows PowerShell 5.1 leaves ISO date strings from JSON as strings, and PowerShell 7
        turns them into DateTime, so both are normalized to one form. Text that is not a
        date is returned as it is.
    .PARAMETER Value
        DateTime or date string.
    .EXAMPLE
        ConvertTo-DateText -Value $policy.WhenCreatedUTC
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowNull()][object]$Value
    )
    if ($null -eq $Value) { return '' }
    $date = ConvertTo-UtcDateTime -Value $Value
    if ($null -eq $date) { return [string]$Value }
    return $date.ToString('yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture)
}

function Get-ObjectEntry {
    <#
    .SYNOPSIS
        Returns the name/value pairs of a dictionary or an object's properties.
    .PARAMETER InputObject
        Dictionary or object.
    .EXAMPLE
        Get-ObjectEntry -InputObject $node
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()][object]$InputObject
    )
    if ($null -eq $InputObject) { return }
    if ($InputObject -is [System.Collections.IDictionary]) {
        foreach ($key in @($InputObject.Keys)) {
            [pscustomobject]@{ Name = [string]$key; Value = $InputObject[$key] }
        }
        return
    }
    foreach ($property in $InputObject.PSObject.Properties) {
        if ($property.MemberType -notmatch 'Property') { continue }
        $value = $null
        try { $value = $property.Value } catch { $value = $null }
        [pscustomobject]@{ Name = $property.Name; Value = $value }
    }
}

function Test-ComplexValue {
    <#
    .SYNOPSIS
        True when a value is a dictionary or an object with properties, not a scalar.
    .PARAMETER Value
        Value to test.
    .EXAMPLE
        Test-ComplexValue -Value $node
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [AllowNull()][object]$Value
    )
    if ($null -eq $Value) { return $false }
    if ($Value -is [string] -or $Value -is [ValueType]) { return $false }
    if ($Value -is [System.Collections.IDictionary]) { return $true }
    if ($Value -is [System.Collections.IEnumerable]) { return $false }
    return $true
}

function ConvertFrom-JsonText {
    <#
    .SYNOPSIS
        Parses a JSON string, or returns null when it is not JSON.
    .PARAMETER Text
        Text that may hold JSON.
    .EXAMPLE
        ConvertFrom-JsonText -Text $rule.AdvancedRule
    #>
    [CmdletBinding()]
    param(
        [AllowNull()][AllowEmptyString()][string]$Text
    )
    if (-not $Text) { return $null }
    $trimmed = $Text.Trim()
    if (-not ($trimmed.StartsWith('{') -or $trimmed.StartsWith('['))) { return $null }
    try {
        return (ConvertFrom-Json -InputObject $trimmed)
    }
    catch {
        return $null
    }
}

function ConvertTo-LocationText {
    <#
    .SYNOPSIS
        Flattens a policy location list (ExchangeLocation, SharePointLocation, ...) to text.
    .DESCRIPTION
        Location entries come back as strings or as objects. For objects the Name, then
        DisplayName, then ImmutableIdentity is used. # VERIFY: location object property names.
    .PARAMETER Value
        The location property value.
    .EXAMPLE
        ConvertTo-LocationText -Value $policy.ExchangeLocation
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowNull()][object]$Value
    )
    if ($null -eq $Value) { return '' }
    $names = foreach ($item in @($Value)) {
        if ($null -eq $item) { continue }
        if ($item -is [string]) { if ($item) { $item }; continue }
        $name = $null
        foreach ($property in @('Name', 'DisplayName', 'ImmutableIdentity', 'Identity')) {
            $candidate = Get-PropertyValue -InputObject $item -Name $property
            if ($candidate) { $name = [string]$candidate; break }
        }
        if (-not $name) { $name = [string]$item }
        if ($name) { $name }
    }
    return (@($names) -join '; ')
}

function Get-LocationPropertyName {
    <#
    .SYNOPSIS
        Returns every location property name (ending in Location or LocationException) found on the objects.
    .PARAMETER InputObject
        Policy objects.
    .EXAMPLE
        Get-LocationPropertyName -InputObject $dlpPolicies
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [AllowNull()][AllowEmptyCollection()][object[]]$InputObject
    )
    $names = foreach ($item in @($InputObject | Where-Object { $null -ne $_ })) {
        foreach ($entry in @(Get-ObjectEntry -InputObject $item)) {
            if ($entry.Name -match $script:LocationPropertyPattern) { $entry.Name }
        }
    }
    [string[]]@($names | Sort-Object -Unique)
}

#endregion

#region Settings and label actions

function ConvertTo-SettingTable {
    <#
    .SYNOPSIS
        Turns a Purview Settings list into an ordered table of lower-case key to string value.
    .DESCRIPTION
        Accepts the forms seen in Get-Label and Get-LabelPolicy output:
          strings such as '[mandatory, true]'
          objects or KeyValuePairs with Key and Value
          dictionaries (each entry is a setting, or a single Key/Value pair)
        Values that are not strings are flattened. A later duplicate key replaces an earlier one.
        # VERIFY: the Settings form on the module version in use. Both are handled.
    .PARAMETER InputObject
        The Settings value.
    .EXAMPLE
        (ConvertTo-SettingTable -InputObject $policy.Settings)['defaultlabelid']
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param(
        [AllowNull()][object]$InputObject
    )
    $table = [ordered]@{}
    if ($null -eq $InputObject) { return $table }
    $items = $InputObject
    if ($InputObject -is [string]) { $items = @($InputObject) }
    foreach ($item in @($items)) {
        if ($null -eq $item) { continue }
        $key = $null
        $value = $null
        if ($item -is [string]) {
            $match = [regex]::Match($item.Trim(), '^\[\s*([^,\]]+?)\s*,\s*(.*?)\s*\]$', [System.Text.RegularExpressions.RegexOptions]::Singleline)
            if (-not $match.Success) { continue }
            $key = $match.Groups[1].Value
            $value = $match.Groups[2].Value
        }
        elseif ($item -is [System.Collections.IDictionary]) {
            if ($item.Contains('Key') -and $item.Contains('Value') -and $item.Count -eq 2) {
                $key = [string]$item['Key']
                $value = $item['Value']
            }
            else {
                foreach ($dictionaryKey in @($item.Keys)) {
                    $table[([string]$dictionaryKey).ToLowerInvariant()] = ConvertTo-TextValue -Value $item[$dictionaryKey]
                }
                continue
            }
        }
        else {
            $key = Get-PropertyValue -InputObject $item -Name 'Key'
            $value = Get-PropertyValue -InputObject $item -Name 'Value'
            if ($null -eq $key) { continue }
        }
        if (-not $key) { continue }
        if ($value -isnot [string]) { $value = ConvertTo-TextValue -Value $value }
        $table[([string]$key).Trim().ToLowerInvariant()] = $value
    }
    return $table
}

function ConvertFrom-LabelAction {
    <#
    .SYNOPSIS
        Parses Get-Label LabelActions into objects with Type, SubType, and a Settings table.
    .DESCRIPTION
        Each LabelActions entry is usually a JSON string such as
        {"Type":"encrypt","SubType":null,"Settings":[{"Key":"protectiontype","Value":"template"}, ...]}.
        Objects in the same shape are accepted too. An entry that does not parse is returned
        with Type '(unparsed)' and its text in Raw.
        # VERIFY: LabelActions entry shape and action type names (encrypt,
        # applycontentmarkingheader, applycontentmarkingfooter, applywatermarking).
    .PARAMETER InputObject
        The LabelActions value.
    .EXAMPLE
        ConvertFrom-LabelAction -InputObject $label.LabelActions
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()][object]$InputObject
    )
    if ($null -eq $InputObject) { return }
    $items = $InputObject
    if ($InputObject -is [string]) { $items = @($InputObject) }
    foreach ($item in @($items)) {
        if ($null -eq $item) { continue }
        $action = $item
        $raw = $null
        if ($item -is [string]) {
            $raw = $item
            $action = ConvertFrom-JsonText -Text $item
            if ($null -eq $action) {
                [pscustomobject]@{ Type = '(unparsed)'; SubType = $null; Settings = [ordered]@{}; Raw = $raw }
                continue
            }
        }
        $type = [string](Get-PropertyValue -InputObject $action -Name 'Type')
        [pscustomobject]@{
            Type     = $type.ToLowerInvariant()
            SubType  = Get-PropertyValue -InputObject $action -Name 'SubType'
            Settings = ConvertTo-SettingTable -InputObject (Get-PropertyValue -InputObject $action -Name 'Settings')
            Raw      = $raw
        }
    }
}

function ConvertFrom-RightsDefinition {
    <#
    .SYNOPSIS
        Parses encryption rights definitions into Identity and Rights pairs.
    .DESCRIPTION
        Accepts a JSON array ([{"Identity":"contoso.com","Rights":"VIEW,EDIT"}]), the
        Set-Label text form (identity:rights,rights;identity:rights), or objects with
        Identity and Rights.
    .PARAMETER InputObject
        The rights definitions value.
    .EXAMPLE
        ConvertFrom-RightsDefinition -InputObject $settings['rightsdefinitions']
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()][object]$InputObject
    )
    if ($null -eq $InputObject) { return }
    $items = @($InputObject)
    if ($InputObject -is [string]) {
        $text = $InputObject.Trim()
        if (-not $text) { return }
        $parsed = ConvertFrom-JsonText -Text $text
        if ($null -ne $parsed) {
            $items = @($parsed)
        }
        else {
            foreach ($part in ($text -split ';')) {
                $part = $part.Trim()
                if (-not $part) { continue }
                $index = $part.IndexOf(':')
                if ($index -lt 0) {
                    [pscustomobject]@{ Identity = $part; Rights = '' }
                }
                else {
                    [pscustomobject]@{ Identity = $part.Substring(0, $index).Trim(); Rights = $part.Substring($index + 1).Trim() }
                }
            }
            return
        }
    }
    foreach ($item in $items) {
        if ($null -eq $item) { continue }
        if ($item -is [string]) {
            ConvertFrom-RightsDefinition -InputObject $item
            continue
        }
        $identity = [string](Get-PropertyValue -InputObject $item -Name 'Identity')
        $rights = Get-PropertyValue -InputObject $item -Name 'Rights'
        if (-not $identity -and -not $rights) { continue }
        [pscustomobject]@{ Identity = $identity; Rights = (ConvertTo-TextValue -Value $rights) -replace ';\s*', ',' }
    }
}

function Get-LabelEncryption {
    <#
    .SYNOPSIS
        Reads a label's encryption settings from LabelActions, or from Encryption* properties.
    .DESCRIPTION
        HasEncryption is true when an enabled encrypt action applies protection.
        EncryptionType is Template (admin-defined permissions), UserDefined, or None. A label
        that removes protection is None, with RemovesProtection true.
        HasLegacyOwnerEntry is true when the rights include an IPC_USER_ID_OWNER entry.
        # VERIFY: encrypt setting keys protectiontype, rightsdefinitions, offlineaccessdays,
        # contentexpiredondateindaysornever, templateid, and the Encryption* property fallbacks.
    .PARAMETER Label
        One Get-Label object.
    .EXAMPLE
        Get-LabelEncryption -Label $label
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][object]$Label
    )
    $actions = @(ConvertFrom-LabelAction -InputObject (Get-PropertyValue -InputObject $Label -Name 'LabelActions'))
    $encrypt = @($actions | Where-Object { $_.Type -eq 'encrypt' }) | Select-Object -First 1
    $settings = [ordered]@{}
    if ($null -ne $encrypt) { $settings = $encrypt.Settings }

    $enabled = $null
    $protection = $null
    $rightsValue = $null
    $offline = $null
    $expiration = $null
    if ($null -ne $encrypt) {
        $disabled = ConvertTo-BoolValue -Value $settings['disabled']
        $enabled = -not ($disabled -eq $true)
        $protection = [string]$settings['protectiontype']
        $rightsValue = $settings['rightsdefinitions']
        $offline = $settings['offlineaccessdays']
        $expiration = $settings['contentexpiredondateindaysornever']
    }
    else {
        $enabled = ConvertTo-BoolValue -Value (Get-PropertyValue -InputObject $Label -Name 'EncryptionEnabled')
        $protection = [string](Get-PropertyValue -InputObject $Label -Name 'EncryptionProtectionType')
        $rightsValue = Get-PropertyValue -InputObject $Label -Name 'EncryptionRightsDefinitions'
        $offline = Get-PropertyValue -InputObject $Label -Name 'EncryptionOfflineAccessDays'
        $expiration = Get-PropertyValue -InputObject $Label -Name 'EncryptionContentExpiredOnDateInDaysOrNever'
    }

    $rights = @(ConvertFrom-RightsDefinition -InputObject $rightsValue)
    $removes = $protection -ieq 'removeprotection'
    $type = 'None'
    $hasEncryption = $false
    if (($enabled -eq $true) -and -not $removes) {
        $hasEncryption = $true
        switch -Regex ($protection) {
            '^(?i)template$' { $type = 'Template'; break }
            '^(?i)userdefined$' { $type = 'UserDefined'; break }
            '^$' {
                if ($rights.Count -gt 0 -or $settings['templateid']) { $type = 'Template' } else { $type = 'Unknown' }
                break
            }
            default { $type = $protection }
        }
    }

    $rawText = ''
    if ($null -ne $encrypt -and $encrypt.Raw) { $rawText = $encrypt.Raw }
    $legacy = (@($rights | Where-Object { $_.Identity -ieq $script:LegacyOwnerIdentity }).Count -gt 0) -or ($rawText -match $script:LegacyOwnerIdentity)

    [pscustomobject]@{
        HasEncryption       = $hasEncryption
        EncryptionType      = $type
        RemovesProtection   = [bool]$removes
        RightsDefinitions   = (@($rights | ForEach-Object { '{0}: {1}' -f $_.Identity, $_.Rights }) -join '; ')
        RightsIdentities    = (@($rights | ForEach-Object { $_.Identity } | Where-Object { $_ }) -join '; ')
        OfflineAccessDays   = ConvertTo-TextValue -Value $offline
        ContentExpiration   = ConvertTo-TextValue -Value $expiration
        TemplateId          = ConvertTo-TextValue -Value $settings['templateid']
        HasLegacyOwnerEntry = [bool]$legacy
    }
}

function Get-LabelMarking {
    <#
    .SYNOPSIS
        Reads a label's header, footer, and watermark text.
    .DESCRIPTION
        Uses the applycontentmarkingheader, applycontentmarkingfooter, and applywatermarking
        actions (setting 'text'), with the ApplyContentMarking*Text and ApplyWaterMarkingText
        properties as fallbacks. A disabled action returns no text.
        # VERIFY: marking action types, the 'text' key, and the fallback property names.
    .PARAMETER Label
        One Get-Label object.
    .EXAMPLE
        Get-LabelMarking -Label $label
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][object]$Label
    )
    $actions = @(ConvertFrom-LabelAction -InputObject (Get-PropertyValue -InputObject $Label -Name 'LabelActions'))
    $result = [ordered]@{ HeaderText = ''; FooterText = ''; WatermarkText = '' }
    $map = @(
        @{ Column = 'HeaderText'; Type = 'applycontentmarkingheader'; Property = 'ApplyContentMarkingHeaderText' },
        @{ Column = 'FooterText'; Type = 'applycontentmarkingfooter'; Property = 'ApplyContentMarkingFooterText' },
        @{ Column = 'WatermarkText'; Type = 'applywatermarking'; Property = 'ApplyWaterMarkingText' }
    )
    foreach ($item in $map) {
        $action = @($actions | Where-Object { $_.Type -eq $item.Type }) | Select-Object -First 1
        if ($null -ne $action) {
            if ((ConvertTo-BoolValue -Value $action.Settings['disabled']) -ne $true) {
                $result[$item.Column] = [string]$action.Settings['text']
            }
        }
        else {
            $result[$item.Column] = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $Label -Name $item.Property)
        }
    }
    [pscustomobject]$result
}

#endregion

#region Label lookup

function Get-LabelLookup {
    <#
    .SYNOPSIS
        Builds a label lookup by GUID, ImmutableId, and (when unique) Name and DisplayName.
    .DESCRIPTION
        Policies and rules refer to labels by GUID or by Name. Names that repeat (sub-label
        display names often do) are left out of the name index, so a reference by such a
        name shows as ambiguous instead of picking the wrong label.
    .PARAMETER Labels
        Get-Label objects.
    .EXAMPLE
        $lookup = Get-LabelLookup -Labels $labels
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()][AllowEmptyCollection()][object[]]$Labels
    )
    $map = Get-LabelPathMap -Labels @($Labels)
    $entries = @($map.Values | Sort-Object -Property Guid -Unique)
    $byName = @{}
    $ambiguous = @{}
    foreach ($entry in $entries) {
        foreach ($name in @($entry.Name, $entry.DisplayName)) {
            if (-not $name) { continue }
            $key = $name.ToLowerInvariant()
            if ($byName.ContainsKey($key) -and ($byName[$key].Guid -ne $entry.Guid)) {
                $ambiguous[$key] = $true
            }
            else {
                $byName[$key] = $entry
            }
        }
    }
    foreach ($key in @($ambiguous.Keys)) { $byName.Remove($key) }
    [pscustomobject]@{
        Map       = $map
        Entries   = $entries
        ByName    = $byName
        Ambiguous = $ambiguous
    }
}

function Get-LabelLookupEntry {
    <#
    .SYNOPSIS
        Finds the lookup entry for a label GUID, ImmutableId, or unique name. Returns null when not found.
    .PARAMETER Lookup
        Output of Get-LabelLookup.
    .PARAMETER Reference
        GUID or name.
    .EXAMPLE
        Get-LabelLookupEntry -Lookup $lookup -Reference $settings['defaultlabelid']
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]$Lookup,
        [AllowNull()][object]$Reference
    )
    if ($null -eq $Reference) { return $null }
    $text = ([string]$Reference).Trim()
    if (-not $text) { return $null }
    $key = ConvertTo-LabelKey -Id $text
    if ($Lookup.Map.ContainsKey($key)) { return $Lookup.Map[$key] }
    $nameKey = $text.ToLowerInvariant()
    if ($Lookup.ByName.ContainsKey($nameKey)) { return $Lookup.ByName[$nameKey] }
    return $null
}

function ConvertTo-LabelReferenceText {
    <#
    .SYNOPSIS
        Returns 'Path (guid)' for a label reference, or text that says why it did not resolve.
    .PARAMETER Lookup
        Output of Get-LabelLookup.
    .PARAMETER Reference
        GUID or name.
    .EXAMPLE
        ConvertTo-LabelReferenceText -Lookup $lookup -Reference $policy.ApplySensitivityLabel
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)]$Lookup,
        [AllowNull()][object]$Reference
    )
    if ($null -eq $Reference) { return '' }
    $text = ([string]$Reference).Trim()
    if (-not $text) { return '' }
    if ($text -ieq 'none') { return 'None' }
    $entry = Get-LabelLookupEntry -Lookup $Lookup -Reference $text
    if ($null -ne $entry) { return $entry.Reference }
    if ($Lookup.Ambiguous.ContainsKey($text.ToLowerInvariant())) { return ('Ambiguous label name ({0})' -f $text) }
    return ('Unknown label ({0})' -f $text)
}

#endregion

#region Labels and label policies

function ConvertTo-LabelRow {
    <#
    .SYNOPSIS
        Builds Labels.csv rows, sorted by priority.
    .PARAMETER Labels
        Get-Label objects.
    .PARAMETER Lookup
        Output of Get-LabelLookup for the same labels.
    .EXAMPLE
        ConvertTo-LabelRow -Labels $labels -Lookup $lookup
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()][AllowEmptyCollection()][object[]]$Labels,
        [Parameter(Mandatory = $true)]$Lookup
    )
    $parentKeys = @{}
    foreach ($entry in $Lookup.Entries) {
        if ($entry.ParentId) {
            $parent = Get-LabelLookupEntry -Lookup $Lookup -Reference $entry.ParentId
            if ($null -ne $parent) { $parentKeys[$parent.Guid] = $true }
        }
    }

    $rows = foreach ($label in @($Labels | Where-Object { $null -ne $_ })) {
        $guid = ConvertTo-LabelKey -Id (Get-PropertyValue -InputObject $label -Name 'Guid')
        if (-not $guid) { $guid = ConvertTo-LabelKey -Id (Get-PropertyValue -InputObject $label -Name 'ImmutableId') }
        if (-not $guid) { continue }
        $entry = $Lookup.Map[$guid]
        $labelSettings = ConvertTo-SettingTable -InputObject (Get-PropertyValue -InputObject $label -Name 'Settings')
        $isParent = $parentKeys.ContainsKey($entry.Guid) -or ((ConvertTo-BoolValue -Value $labelSettings['isparent']) -eq $true)
        $parentPath = ''
        if ($entry.ParentId) { $parentPath = ConvertTo-LabelReferenceText -Lookup $Lookup -Reference $entry.ParentId }
        $encryption = Get-LabelEncryption -Label $label
        $marking = Get-LabelMarking -Label $label
        $actionTypes = @(ConvertFrom-LabelAction -InputObject (Get-PropertyValue -InputObject $label -Name 'LabelActions') | ForEach-Object { $_.Type } | Sort-Object -Unique)
        $priorityValue = Get-PropertyValue -InputObject $label -Name 'Priority'
        $priority = $null
        $number = 0
        if ($null -ne $priorityValue -and [int]::TryParse([string]$priorityValue, [ref]$number)) { $priority = $number }

        [pscustomobject][ordered]@{
            Path                = $entry.Path
            DisplayName         = $entry.DisplayName
            Name                = $entry.Name
            Guid                = $entry.Guid
            ImmutableId         = $entry.ImmutableId
            ParentId            = $entry.ParentId
            ParentPath          = $parentPath
            Priority            = $priority
            ContentType         = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $label -Name 'ContentType')
            Disabled            = [bool](ConvertTo-BoolValue -Value (Get-PropertyValue -InputObject $label -Name 'Disabled'))
            IsParent            = [bool]$isParent
            IsSubLabel          = $entry.IsSubLabel
            HasEncryption       = $encryption.HasEncryption
            EncryptionType      = $encryption.EncryptionType
            RemovesProtection   = $encryption.RemovesProtection
            RightsDefinitions   = $encryption.RightsDefinitions
            RightsIdentities    = $encryption.RightsIdentities
            OfflineAccessDays   = $encryption.OfflineAccessDays
            ContentExpiration   = $encryption.ContentExpiration
            TemplateId          = $encryption.TemplateId
            HeaderText          = $marking.HeaderText
            FooterText          = $marking.FooterText
            WatermarkText       = $marking.WatermarkText
            HasLegacyOwnerEntry = $encryption.HasLegacyOwnerEntry
            LabelActionTypes    = ($actionTypes -join '; ')
            Reference           = $entry.Reference
        }
    }
    $rows | Sort-Object -Property @{ Expression = { if ($null -eq $_.Priority) { [int]::MaxValue } else { $_.Priority } } }, Path
}

function ConvertTo-LabelPolicyRow {
    <#
    .SYNOPSIS
        Builds LabelPolicies.csv rows. Labels are written as 'Path (guid)'.
    .DESCRIPTION
        # VERIFY: Get-LabelPolicy Labels holds label names or GUIDs; both resolve. Mode and
        # Enabled property names.
    .PARAMETER Policies
        Get-LabelPolicy objects.
    .PARAMETER Lookup
        Output of Get-LabelLookup.
    .EXAMPLE
        ConvertTo-LabelPolicyRow -Policies $policies -Lookup $lookup
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()][AllowEmptyCollection()][object[]]$Policies,
        [Parameter(Mandatory = $true)]$Lookup
    )
    foreach ($policy in @($Policies | Where-Object { $null -ne $_ })) {
        $labels = @(Get-PropertyValue -InputObject $policy -Name 'Labels' -Default @() | Where-Object { $_ })
        [pscustomobject][ordered]@{
            Name                         = [string](Get-PropertyValue -InputObject $policy -Name 'Name')
            Guid                         = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $policy -Name 'Guid')
            Mode                         = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $policy -Name 'Mode')
            Enabled                      = ConvertTo-BoolValue -Value (Get-PropertyValue -InputObject $policy -Name 'Enabled')
            Priority                     = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $policy -Name 'Priority')
            LabelCount                   = $labels.Count
            Labels                       = (@($labels | ForEach-Object { ConvertTo-LabelReferenceText -Lookup $Lookup -Reference $_ }) -join '; ')
            ExchangeLocation             = ConvertTo-LocationText -Value (Get-PropertyValue -InputObject $policy -Name 'ExchangeLocation')
            ExchangeLocationException    = ConvertTo-LocationText -Value (Get-PropertyValue -InputObject $policy -Name 'ExchangeLocationException')
            ModernGroupLocation          = ConvertTo-LocationText -Value (Get-PropertyValue -InputObject $policy -Name 'ModernGroupLocation')
            ModernGroupLocationException = ConvertTo-LocationText -Value (Get-PropertyValue -InputObject $policy -Name 'ModernGroupLocationException')
        }
    }
}

function ConvertTo-LabelPolicySettingRow {
    <#
    .SYNOPSIS
        Builds LabelPolicySettings.csv: one row per policy setting.
    .DESCRIPTION
        Highlighted keys (mandatory, defaultlabelid, requiredowngradejustification,
        outlookdefaultlabel, teamworkdefaultlabelid, siteandgroupdefaultlabelid,
        disablemandatoryinoutlook) come first, and get a row with Present false when the
        policy does not set them. Label-valued keys are resolved to 'Path (guid)'.
    .PARAMETER Policies
        Get-LabelPolicy objects.
    .PARAMETER Lookup
        Output of Get-LabelLookup.
    .EXAMPLE
        ConvertTo-LabelPolicySettingRow -Policies $policies -Lookup $lookup
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()][AllowEmptyCollection()][object[]]$Policies,
        [Parameter(Mandatory = $true)]$Lookup
    )
    foreach ($policy in @($Policies | Where-Object { $null -ne $_ })) {
        $name = [string](Get-PropertyValue -InputObject $policy -Name 'Name')
        $settings = ConvertTo-SettingTable -InputObject (Get-PropertyValue -InputObject $policy -Name 'Settings')
        # VERIFY: whether advanced settings also appear in a separate property. Settings is read; AdvancedSettings is added when present.
        $advanced = ConvertTo-SettingTable -InputObject (Get-PropertyValue -InputObject $policy -Name 'AdvancedSettings')
        foreach ($key in @($advanced.Keys)) { if (-not $settings.Contains($key)) { $settings[$key] = $advanced[$key] } }

        $keys = @($script:HighlightedPolicySettings) + @($settings.Keys | Where-Object { $script:HighlightedPolicySettings -notcontains $_ } | Sort-Object)
        foreach ($key in $keys) {
            $present = $settings.Contains($key)
            $value = ''
            if ($present) { $value = [string]$settings[$key] }
            $resolved = ''
            if ($present -and ($script:LabelValuedSettings -contains $key)) {
                $resolved = ConvertTo-LabelReferenceText -Lookup $Lookup -Reference $value
            }
            [pscustomobject][ordered]@{
                Policy        = $name
                Key           = $key
                Value         = $value
                ResolvedLabel = $resolved
                Present       = $present
                IsHighlighted = ($script:HighlightedPolicySettings -contains $key)
            }
        }
    }
}

#endregion

#region Conditions

function Get-SensitiveTypeReference {
    <#
    .SYNOPSIS
        Finds every sensitive information type referenced in a rule condition.
    .DESCRIPTION
        Walks ContentContainsSensitiveInformation (flat list, or groups with sensitivetypes)
        and parsed AdvancedRule JSON. A node is a SIT when it has a name plus any of id,
        mincount, maxcount, confidencelevel, or minconfidence. Nodes under a 'labels' key, or
        with type Sensitivity, are labels and are skipped.
        # VERIFY: condition key names (name, id, mincount, maxcount, confidencelevel, groups,
        # sensitivetypes, labels) in ContentContainsSensitiveInformation and AdvancedRule.
    .PARAMETER InputObject
        Condition value: list, dictionary, object, or JSON string.
    .PARAMETER ParentKey
        Used in recursion: the key the value was found under.
    .PARAMETER Depth
        Used in recursion: nesting depth, capped at 40.
    .EXAMPLE
        Get-SensitiveTypeReference -InputObject $rule.ContentContainsSensitiveInformation
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()][object]$InputObject,
        [string]$ParentKey = '',
        [int]$Depth = 0
    )
    if ($null -eq $InputObject -or $Depth -gt 40) { return }
    if ($InputObject -is [string]) {
        $parsed = ConvertFrom-JsonText -Text $InputObject
        if ($null -ne $parsed) { Get-SensitiveTypeReference -InputObject $parsed -ParentKey $ParentKey -Depth ($Depth + 1) }
        return
    }
    if ($InputObject -is [System.Collections.IEnumerable] -and -not ($InputObject -is [System.Collections.IDictionary])) {
        foreach ($item in $InputObject) { Get-SensitiveTypeReference -InputObject $item -ParentKey $ParentKey -Depth ($Depth + 1) }
        return
    }
    if (-not (Test-ComplexValue -Value $InputObject)) { return }
    if ($ParentKey -ieq 'labels') { return }

    $entries = @(Get-ObjectEntry -InputObject $InputObject)
    $values = @{}
    foreach ($entry in $entries) { $values[$entry.Name.ToLowerInvariant()] = $entry.Value }

    $isLabel = $values.ContainsKey('type') -and ([string]$values['type'] -ieq 'Sensitivity')
    $hasSitKey = $false
    foreach ($key in @('id', 'mincount', 'maxcount', 'confidencelevel', 'minconfidence')) {
        if ($values.ContainsKey($key)) { $hasSitKey = $true }
    }
    $isContainer = $values.ContainsKey('groups') -or $values.ContainsKey('sensitivetypes')
    if (-not $isLabel -and -not $isContainer -and $values.ContainsKey('name') -and $hasSitKey) {
        $maxCount = ConvertTo-TextValue -Value $values['maxcount']
        if ($maxCount -eq '-1') { $maxCount = 'Any' }
        $confidence = ConvertTo-TextValue -Value $values['confidencelevel']
        if (-not $confidence) { $confidence = ConvertTo-TextValue -Value $values['minconfidence'] }
        [pscustomobject]@{
            Name            = ConvertTo-TextValue -Value $values['name']
            Id              = ConvertTo-TextValue -Value $values['id']
            MinCount        = ConvertTo-TextValue -Value $values['mincount']
            MaxCount        = $maxCount
            ConfidenceLevel = $confidence
        }
        return
    }
    foreach ($entry in $entries) {
        if (Test-ComplexValue -Value $entry.Value) {
            Get-SensitiveTypeReference -InputObject $entry.Value -ParentKey $entry.Name -Depth ($Depth + 1)
        }
        elseif ($entry.Value -is [System.Collections.IEnumerable] -and -not ($entry.Value -is [string])) {
            Get-SensitiveTypeReference -InputObject $entry.Value -ParentKey $entry.Name -Depth ($Depth + 1)
        }
        elseif ($entry.Value -is [string] -and $entry.Value.TrimStart().StartsWith('{')) {
            Get-SensitiveTypeReference -InputObject $entry.Value -ParentKey $entry.Name -Depth ($Depth + 1)
        }
    }
}

function Get-RuleSensitiveType {
    <#
    .SYNOPSIS
        Returns the unique SIT references in a DLP or auto-labeling rule, from both
        ContentContainsSensitiveInformation and AdvancedRule.
    .PARAMETER Rule
        Rule object.
    .EXAMPLE
        Get-RuleSensitiveType -Rule $rule
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][object]$Rule
    )
    $found = @(
        Get-SensitiveTypeReference -InputObject (Get-PropertyValue -InputObject $Rule -Name 'ContentContainsSensitiveInformation')
        Get-SensitiveTypeReference -InputObject ([string](Get-PropertyValue -InputObject $Rule -Name 'AdvancedRule'))
    )
    $seen = @{}
    foreach ($item in $found) {
        $key = '{0}|{1}|{2}|{3}' -f $item.Name, $item.MinCount, $item.MaxCount, $item.ConfidenceLevel
        if ($seen.ContainsKey($key)) { continue }
        $seen[$key] = $true
        $item
    }
}

function ConvertTo-SensitiveTypeText {
    <#
    .SYNOPSIS
        Formats SIT references as 'Name (min 1, max Any, High)' joined with '; '.
    .PARAMETER Reference
        Output of Get-RuleSensitiveType.
    .EXAMPLE
        ConvertTo-SensitiveTypeText -Reference (Get-RuleSensitiveType -Rule $rule)
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowNull()][AllowEmptyCollection()][object[]]$Reference
    )
    $parts = foreach ($item in @($Reference | Where-Object { $null -ne $_ })) {
        $details = @()
        if ($item.MinCount) { $details += ('min {0}' -f $item.MinCount) }
        if ($item.MaxCount) { $details += ('max {0}' -f $item.MaxCount) }
        if ($item.ConfidenceLevel) { $details += $item.ConfidenceLevel }
        $name = $item.Name
        if (-not $name) { $name = $item.Id }
        if ($details.Count -gt 0) { '{0} ({1})' -f $name, ($details -join ', ') } else { $name }
    }
    return (@($parts) -join '; ')
}

function Get-ReferencedLabel {
    <#
    .SYNOPSIS
        Returns the labels whose GUID or ImmutableId appears anywhere in an object.
    .DESCRIPTION
        Serializes the object to JSON (depth 20) and searches it for every label GUID and
        ImmutableId. This finds label references in conditions, AdvancedRule JSON, and any
        property added in later module versions, without parsing each shape.
    .PARAMETER InputObject
        Rule or policy object.
    .PARAMETER Lookup
        Output of Get-LabelLookup.
    .EXAMPLE
        Get-ReferencedLabel -InputObject $rule -Lookup $lookup
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()][object]$InputObject,
        [Parameter(Mandatory = $true)]$Lookup
    )
    if ($null -eq $InputObject) { return }
    $text = (ConvertTo-Json -InputObject $InputObject -Depth 20 -Compress).ToLowerInvariant()
    foreach ($entry in $Lookup.Entries) {
        $hit = $text.Contains($entry.Guid)
        if (-not $hit -and $entry.ImmutableId) { $hit = $text.Contains($entry.ImmutableId) }
        if ($hit) { $entry }
    }
}

#endregion

#region DLP

function Test-CopilotLocation {
    <#
    .SYNOPSIS
        True when a DLP policy appears to cover the Microsoft 365 Copilot location.
    .DESCRIPTION
        Searches the Locations property and every location property for the word Copilot.
        # VERIFY: how the Copilot location is represented on a DLP policy (Locations JSON,
        # workload name, or an application ID). If it is only an ID, this returns false and
        # DLP-006 fires; check DlpPolicies_Full.json for the policy.
    .PARAMETER Policy
        One Get-DlpCompliancePolicy object.
    .EXAMPLE
        Test-CopilotLocation -Policy $policy
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)][object]$Policy
    )
    foreach ($entry in @(Get-ObjectEntry -InputObject $Policy)) {
        if (($entry.Name -eq 'Locations') -or ($entry.Name -match $script:LocationPropertyPattern) -or ($entry.Name -eq 'Workload')) {
            if ($null -eq $entry.Value) { continue }
            $text = ''
            if ($entry.Value -is [string]) { $text = $entry.Value } else { $text = ConvertTo-Json -InputObject $entry.Value -Depth 10 -Compress }
            if ($text -match '(?i)copilot') { return $true }
        }
    }
    return $false
}

function ConvertTo-PolicyLocationColumn {
    <#
    .SYNOPSIS
        Adds one column per location property to a row, in the given order.
    .PARAMETER Row
        Ordered dictionary to add to.
    .PARAMETER Policy
        Policy object.
    .PARAMETER LocationName
        Location property names, from Get-LocationPropertyName.
    .EXAMPLE
        ConvertTo-PolicyLocationColumn -Row $row -Policy $policy -LocationName $names
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][System.Collections.IDictionary]$Row,
        [Parameter(Mandatory = $true)][object]$Policy,
        [AllowEmptyCollection()][string[]]$LocationName
    )
    foreach ($name in $LocationName) {
        $Row[$name] = ConvertTo-LocationText -Value (Get-PropertyValue -InputObject $Policy -Name $name)
    }
}

function ConvertTo-DlpPolicyRow {
    <#
    .SYNOPSIS
        Builds DlpPolicies.csv rows with every location property found on any policy.
    .PARAMETER Policies
        Get-DlpCompliancePolicy objects.
    .EXAMPLE
        ConvertTo-DlpPolicyRow -Policies $policies
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()][AllowEmptyCollection()][object[]]$Policies
    )
    $items = @($Policies | Where-Object { $null -ne $_ })
    $locationNames = @(Get-LocationPropertyName -InputObject $items)
    foreach ($policy in $items) {
        $row = [ordered]@{
            Name             = [string](Get-PropertyValue -InputObject $policy -Name 'Name')
            Guid             = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $policy -Name 'Guid')
            Mode             = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $policy -Name 'Mode')
            Enabled          = ConvertTo-BoolValue -Value (Get-PropertyValue -InputObject $policy -Name 'Enabled')
            Workload         = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $policy -Name 'Workload')
            Priority         = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $policy -Name 'Priority')
            AppliesToCopilot = Test-CopilotLocation -Policy $policy
            CreatedBy        = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $policy -Name 'CreatedBy')
            WhenCreated      = ConvertTo-DateText -Value (Get-PropertyValue -InputObject $policy -Name 'WhenCreatedUTC' -Default (Get-PropertyValue -InputObject $policy -Name 'WhenCreated'))
            LastModifiedBy   = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $policy -Name 'LastModifiedBy')
            Locations        = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $policy -Name 'Locations')
        }
        ConvertTo-PolicyLocationColumn -Row $row -Policy $policy -LocationName $locationNames
        [pscustomobject]$row
    }
}

function ConvertTo-DlpRuleRow {
    <#
    .SYNOPSIS
        Builds DlpRules.csv rows.
    .DESCRIPTION
        OverridesAllowed is true when NotifyAllowOverride lists any override type.
        # VERIFY: action property names (BlockAccess, BlockAccessScope, NotifyUser,
        # NotifyAllowOverride, GenerateIncidentReport, IncidentReportContent, RestrictAccess).
    .PARAMETER Rules
        Get-DlpComplianceRule objects.
    .EXAMPLE
        ConvertTo-DlpRuleRow -Rules $rules
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()][AllowEmptyCollection()][object[]]$Rules
    )
    foreach ($rule in @($Rules | Where-Object { $null -ne $_ })) {
        $sits = @(Get-RuleSensitiveType -Rule $rule)
        $override = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $rule -Name 'NotifyAllowOverride')
        [pscustomobject][ordered]@{
            ParentPolicyName          = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $rule -Name 'ParentPolicyName')
            Name                      = [string](Get-PropertyValue -InputObject $rule -Name 'Name')
            Guid                      = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $rule -Name 'Guid')
            Disabled                  = ConvertTo-BoolValue -Value (Get-PropertyValue -InputObject $rule -Name 'Disabled')
            Priority                  = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $rule -Name 'Priority')
            SensitiveInformationTypes = ConvertTo-SensitiveTypeText -Reference $sits
            SensitiveTypeCount        = $sits.Count
            UsesAdvancedRule          = [bool](Get-PropertyValue -InputObject $rule -Name 'AdvancedRule')
            AccessScope               = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $rule -Name 'AccessScope')
            BlockAccess               = ConvertTo-BoolValue -Value (Get-PropertyValue -InputObject $rule -Name 'BlockAccess')
            BlockAccessScope          = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $rule -Name 'BlockAccessScope')
            RestrictAccess            = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $rule -Name 'RestrictAccess')
            NotifyUser                = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $rule -Name 'NotifyUser')
            NotifyPolicyTipCustomText = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $rule -Name 'NotifyPolicyTipCustomText')
            GenerateIncidentReport    = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $rule -Name 'GenerateIncidentReport')
            IncidentReportContent     = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $rule -Name 'IncidentReportContent')
            ReportSeverityLevel       = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $rule -Name 'ReportSeverityLevel')
            GenerateAlert             = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $rule -Name 'GenerateAlert')
            NotifyAllowOverride       = $override
            OverridesAllowed          = [bool]$override
        }
    }
}

function ConvertTo-DlpRuleLabelCheckRow {
    <#
    .SYNOPSIS
        Builds DlpRules_LabelCheck.csv: whether each DLP rule references any label.
    .PARAMETER Rules
        Get-DlpComplianceRule objects.
    .PARAMETER Lookup
        Output of Get-LabelLookup.
    .EXAMPLE
        ConvertTo-DlpRuleLabelCheckRow -Rules $rules -Lookup $lookup
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()][AllowEmptyCollection()][object[]]$Rules,
        [Parameter(Mandatory = $true)]$Lookup
    )
    foreach ($rule in @($Rules | Where-Object { $null -ne $_ })) {
        $labels = @(Get-ReferencedLabel -InputObject $rule -Lookup $Lookup | Sort-Object -Property Path)
        [pscustomobject][ordered]@{
            ParentPolicyName   = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $rule -Name 'ParentPolicyName')
            Rule               = [string](Get-PropertyValue -InputObject $rule -Name 'Name')
            ReferencesLabels   = ($labels.Count -gt 0)
            ReferencedLabelCount = $labels.Count
            ReferencedLabels   = (@($labels | ForEach-Object { $_.Reference }) -join '; ')
        }
    }
}

#endregion

#region Auto-labeling

function Get-RuleOtherCondition {
    <#
    .SYNOPSIS
        Lists the conditions other than sensitive information types that a rule sets, as 'Name=Value'.
    .DESCRIPTION
        # VERIFY: the condition property names. Properties whose names start with a known
        # condition prefix and hold a value are listed.
    .PARAMETER Rule
        Rule object.
    .EXAMPLE
        Get-RuleOtherCondition -Rule $rule
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][object]$Rule
    )
    $pattern = '^(?i)(Content|Document|Header|From|Sender|Recipient|Subject|Attachment|AnyOfRecipient|SentTo|ExceptIf|ProcessingLimitExceeded|MessageSize)'
    $parts = foreach ($entry in @(Get-ObjectEntry -InputObject $Rule | Sort-Object -Property Name)) {
        if ($entry.Name -notmatch $pattern) { continue }
        if ($entry.Name -eq 'ContentContainsSensitiveInformation') { continue }
        $text = ConvertTo-TextValue -Value $entry.Value
        if (-not $text -or $text -ieq 'false') { continue }
        '{0}={1}' -f $entry.Name, $text
    }
    return (@($parts) -join '; ')
}

function ConvertTo-AutoLabelPolicyRow {
    <#
    .SYNOPSIS
        Builds AutoLabelPolicies.csv rows. The applied label is written as 'Path (guid)'.
    .PARAMETER Policies
        Get-AutoSensitivityLabelPolicy objects.
    .PARAMETER Lookup
        Output of Get-LabelLookup.
    .EXAMPLE
        ConvertTo-AutoLabelPolicyRow -Policies $policies -Lookup $lookup
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()][AllowEmptyCollection()][object[]]$Policies,
        [Parameter(Mandatory = $true)]$Lookup
    )
    $items = @($Policies | Where-Object { $null -ne $_ })
    $locationNames = @(Get-LocationPropertyName -InputObject $items)
    foreach ($policy in $items) {
        $row = [ordered]@{
            Name         = [string](Get-PropertyValue -InputObject $policy -Name 'Name')
            Guid         = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $policy -Name 'Guid')
            Mode         = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $policy -Name 'Mode')
            Enabled      = ConvertTo-BoolValue -Value (Get-PropertyValue -InputObject $policy -Name 'Enabled')
            Workload     = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $policy -Name 'Workload')
            Priority     = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $policy -Name 'Priority')
            LabelApplied = ConvertTo-LabelReferenceText -Lookup $Lookup -Reference (Get-PropertyValue -InputObject $policy -Name 'ApplySensitivityLabel')
        }
        ConvertTo-PolicyLocationColumn -Row $row -Policy $policy -LocationName $locationNames
        [pscustomobject]$row
    }
}

function ConvertTo-AutoLabelRuleRow {
    <#
    .SYNOPSIS
        Builds AutoLabelRules.csv rows.
    .PARAMETER Rules
        Get-AutoSensitivityLabelRule objects.
    .EXAMPLE
        ConvertTo-AutoLabelRuleRow -Rules $rules
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()][AllowEmptyCollection()][object[]]$Rules
    )
    foreach ($rule in @($Rules | Where-Object { $null -ne $_ })) {
        $sits = @(Get-RuleSensitiveType -Rule $rule)
        $parent = Get-PropertyValue -InputObject $rule -Name 'ParentPolicyName'
        if (-not $parent) { $parent = Get-PropertyValue -InputObject $rule -Name 'Policy' }
        [pscustomobject][ordered]@{
            ParentPolicyName          = ConvertTo-TextValue -Value $parent
            Name                      = [string](Get-PropertyValue -InputObject $rule -Name 'Name')
            Guid                      = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $rule -Name 'Guid')
            Disabled                  = ConvertTo-BoolValue -Value (Get-PropertyValue -InputObject $rule -Name 'Disabled')
            Priority                  = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $rule -Name 'Priority')
            Workload                  = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $rule -Name 'Workload')
            SensitiveInformationTypes = ConvertTo-SensitiveTypeText -Reference $sits
            SensitiveTypeCount        = $sits.Count
            UsesAdvancedRule          = [bool](Get-PropertyValue -InputObject $rule -Name 'AdvancedRule')
            OtherConditions           = Get-RuleOtherCondition -Rule $rule
        }
    }
}

#endregion

#region Sensitive information types, retention, audit, IRM, groups

function Select-CustomSensitiveType {
    <#
    .SYNOPSIS
        Keeps the sensitive information types not published by Microsoft Corporation.
    .PARAMETER SensitiveTypes
        Get-DlpSensitiveInformationType objects.
    .EXAMPLE
        Select-CustomSensitiveType -SensitiveTypes (Get-DlpSensitiveInformationType)
    #>
    [CmdletBinding()]
    param(
        [AllowNull()][AllowEmptyCollection()][object[]]$SensitiveTypes
    )
    foreach ($item in @($SensitiveTypes | Where-Object { $null -ne $_ })) {
        $publisher = [string](Get-PropertyValue -InputObject $item -Name 'Publisher')
        if ($publisher -ne 'Microsoft Corporation') { $item }
    }
}

function ConvertTo-CustomSitRow {
    <#
    .SYNOPSIS
        Builds CustomSITs.csv rows.
    .PARAMETER SensitiveTypes
        Custom Get-DlpSensitiveInformationType objects.
    .EXAMPLE
        ConvertTo-CustomSitRow -SensitiveTypes $custom
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()][AllowEmptyCollection()][object[]]$SensitiveTypes
    )
    foreach ($item in @($SensitiveTypes | Where-Object { $null -ne $_ })) {
        [pscustomobject][ordered]@{
            Name                  = [string](Get-PropertyValue -InputObject $item -Name 'Name')
            Id                    = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $item -Name 'Id')
            Publisher             = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $item -Name 'Publisher')
            Type                  = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $item -Name 'Type')
            RecommendedConfidence = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $item -Name 'RecommendedConfidence')
            RulePackId            = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $item -Name 'RulePackId')
            Description           = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $item -Name 'Description')
        }
    }
}

function ConvertTo-RetentionPolicyRow {
    <#
    .SYNOPSIS
        Builds RetentionPolicies.csv rows with every location property found on any policy.
    .PARAMETER Policies
        Get-RetentionCompliancePolicy objects.
    .EXAMPLE
        ConvertTo-RetentionPolicyRow -Policies $policies
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()][AllowEmptyCollection()][object[]]$Policies
    )
    $items = @($Policies | Where-Object { $null -ne $_ })
    $locationNames = @(Get-LocationPropertyName -InputObject $items)
    foreach ($policy in $items) {
        $row = [ordered]@{
            Name               = [string](Get-PropertyValue -InputObject $policy -Name 'Name')
            Guid               = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $policy -Name 'Guid')
            Enabled            = ConvertTo-BoolValue -Value (Get-PropertyValue -InputObject $policy -Name 'Enabled')
            Mode               = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $policy -Name 'Mode')
            Workload           = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $policy -Name 'Workload')
            DistributionStatus = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $policy -Name 'DistributionStatus')
        }
        ConvertTo-PolicyLocationColumn -Row $row -Policy $policy -LocationName $locationNames
        [pscustomobject]$row
    }
}

function ConvertTo-RetentionRuleRow {
    <#
    .SYNOPSIS
        Builds RetentionRules.csv rows. The parent policy GUID is resolved to its name.
    .DESCRIPTION
        # VERIFY: the parent policy property (Policy, holding the policy GUID) and the
        # duration and action property names.
    .PARAMETER Rules
        Get-RetentionComplianceRule objects.
    .PARAMETER Policies
        Get-RetentionCompliancePolicy objects, to resolve the policy name.
    .EXAMPLE
        ConvertTo-RetentionRuleRow -Rules $rules -Policies $policies
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()][AllowEmptyCollection()][object[]]$Rules,
        [AllowNull()][AllowEmptyCollection()][object[]]$Policies
    )
    $policyNames = @{}
    foreach ($policy in @($Policies | Where-Object { $null -ne $_ })) {
        $name = [string](Get-PropertyValue -InputObject $policy -Name 'Name')
        foreach ($id in @((Get-PropertyValue -InputObject $policy -Name 'Guid'), (Get-PropertyValue -InputObject $policy -Name 'Identity'), (Get-PropertyValue -InputObject $policy -Name 'Id'))) {
            $key = ConvertTo-LabelKey -Id $id
            if ($key) { $policyNames[$key] = $name }
        }
    }
    foreach ($rule in @($Rules | Where-Object { $null -ne $_ })) {
        $policyRef = Get-PropertyValue -InputObject $rule -Name 'Policy'
        $policyName = ''
        $policyKey = ConvertTo-LabelKey -Id $policyRef
        if ($policyKey -and $policyNames.ContainsKey($policyKey)) { $policyName = $policyNames[$policyKey] }
        elseif ($policyRef) { $policyName = [string]$policyRef }
        [pscustomobject][ordered]@{
            Policy                       = $policyName
            Name                         = [string](Get-PropertyValue -InputObject $rule -Name 'Name')
            Guid                         = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $rule -Name 'Guid')
            Mode                         = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $rule -Name 'Mode')
            Disabled                     = ConvertTo-BoolValue -Value (Get-PropertyValue -InputObject $rule -Name 'Disabled')
            Workload                     = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $rule -Name 'Workload')
            RetentionDuration            = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $rule -Name 'RetentionDuration')
            RetentionDurationDisplayHint = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $rule -Name 'RetentionDurationDisplayHint')
            RetentionComplianceAction    = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $rule -Name 'RetentionComplianceAction')
            ExpirationDateOption         = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $rule -Name 'ExpirationDateOption')
            ApplyComplianceTag           = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $rule -Name 'ApplyComplianceTag')
            PublishComplianceTag         = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $rule -Name 'PublishComplianceTag')
        }
    }
}

function ConvertTo-AuditConfigRow {
    <#
    .SYNOPSIS
        Builds AuditConfig.csv from Get-AdminAuditLogConfig, read in the Exchange Online session.
    .PARAMETER Config
        Get-AdminAuditLogConfig output.
    .EXAMPLE
        ConvertTo-AuditConfigRow -Config $config
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()][AllowEmptyCollection()][object[]]$Config
    )
    $item = @($Config | Where-Object { $null -ne $_ }) | Select-Object -First 1
    if ($null -eq $item) { throw 'Get-AdminAuditLogConfig returned nothing.' }
    [pscustomobject][ordered]@{
        UnifiedAuditLogIngestionEnabled = ConvertTo-BoolValue -Value (Get-PropertyValue -InputObject $item -Name 'UnifiedAuditLogIngestionEnabled')
        AdminAuditLogEnabled            = ConvertTo-BoolValue -Value (Get-PropertyValue -InputObject $item -Name 'AdminAuditLogEnabled')
        Source                          = 'Exchange Online'
    }
}

function ConvertTo-IrmConfigRow {
    <#
    .SYNOPSIS
        Builds IRMConfig.csv from Get-IRMConfiguration.
    .PARAMETER Config
        Get-IRMConfiguration output.
    .EXAMPLE
        ConvertTo-IrmConfigRow -Config $config
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()][AllowEmptyCollection()][object[]]$Config
    )
    $item = @($Config | Where-Object { $null -ne $_ }) | Select-Object -First 1
    if ($null -eq $item) { throw 'Get-IRMConfiguration returned nothing.' }
    [pscustomobject][ordered]@{
        AzureRMSLicensingEnabled         = ConvertTo-BoolValue -Value (Get-PropertyValue -InputObject $item -Name 'AzureRMSLicensingEnabled')
        SimplifiedClientAccessEnabled    = ConvertTo-BoolValue -Value (Get-PropertyValue -InputObject $item -Name 'SimplifiedClientAccessEnabled')
        DecryptAttachmentsForEncryptOnly = ConvertTo-BoolValue -Value (Get-PropertyValue -InputObject $item -Name 'DecryptAttachmentsForEncryptOnly')
        InternalLicensingEnabled         = ConvertTo-BoolValue -Value (Get-PropertyValue -InputObject $item -Name 'InternalLicensingEnabled')
    }
}

function ConvertTo-MailSecurityGroupRow {
    <#
    .SYNOPSIS
        Builds MailEnabledSecurityGroups.csv rows.
    .PARAMETER Groups
        Get-DistributionGroup -RecipientTypeDetails MailUniversalSecurityGroup objects.
    .PARAMETER MemberCount
        Map of group key (ExternalDirectoryObjectId, Guid, or PrimarySmtpAddress) to a
        member count, or to an error message string when the count failed.
    .EXAMPLE
        ConvertTo-MailSecurityGroupRow -Groups $groups -MemberCount $counts
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()][AllowEmptyCollection()][object[]]$Groups,
        [hashtable]$MemberCount = @{}
    )
    $rows = foreach ($group in @($Groups | Where-Object { $null -ne $_ })) {
        $key = Get-MailGroupKey -Group $group
        $count = $null
        $countError = ''
        if ($MemberCount.ContainsKey($key)) {
            if ($MemberCount[$key] -is [int]) { $count = $MemberCount[$key] } else { $countError = [string]$MemberCount[$key] }
        }
        [pscustomobject][ordered]@{
            Name                          = [string](Get-PropertyValue -InputObject $group -Name 'Name')
            DisplayName                   = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $group -Name 'DisplayName')
            PrimarySmtpAddress            = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $group -Name 'PrimarySmtpAddress')
            ExternalDirectoryObjectId     = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $group -Name 'ExternalDirectoryObjectId')
            HiddenFromAddressListsEnabled = ConvertTo-BoolValue -Value (Get-PropertyValue -InputObject $group -Name 'HiddenFromAddressListsEnabled')
            MemberJoinRestriction         = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $group -Name 'MemberJoinRestriction')
            ManagedBy                     = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $group -Name 'ManagedBy')
            MemberCount                   = $count
            MemberCountError              = $countError
        }
    }
    $rows | Sort-Object -Property Name
}

function Get-MailGroupKey {
    <#
    .SYNOPSIS
        Returns the identity used for a mail-enabled group: ExternalDirectoryObjectId, then Guid, then PrimarySmtpAddress.
    .PARAMETER Group
        Get-DistributionGroup object.
    .EXAMPLE
        Get-MailGroupKey -Group $group
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][object]$Group
    )
    foreach ($name in @('ExternalDirectoryObjectId', 'Guid', 'PrimarySmtpAddress', 'Identity', 'Name')) {
        $value = Get-PropertyValue -InputObject $Group -Name $name
        if ($value) { return [string]$value }
    }
    return ''
}

#endregion

Export-ModuleMember -Function @(
    'Get-PurviewColumn',
    'ConvertTo-BoolValue',
    'ConvertTo-TextValue',
    'ConvertTo-DateText',
    'Get-ObjectEntry',
    'Test-ComplexValue',
    'ConvertFrom-JsonText',
    'ConvertTo-LocationText',
    'Get-LocationPropertyName',
    'ConvertTo-SettingTable',
    'ConvertFrom-LabelAction',
    'ConvertFrom-RightsDefinition',
    'Get-LabelEncryption',
    'Get-LabelMarking',
    'Get-LabelLookup',
    'Get-LabelLookupEntry',
    'ConvertTo-LabelReferenceText',
    'ConvertTo-LabelRow',
    'ConvertTo-LabelPolicyRow',
    'ConvertTo-LabelPolicySettingRow',
    'Get-SensitiveTypeReference',
    'Get-RuleSensitiveType',
    'ConvertTo-SensitiveTypeText',
    'Get-ReferencedLabel',
    'Test-CopilotLocation',
    'ConvertTo-PolicyLocationColumn',
    'ConvertTo-DlpPolicyRow',
    'ConvertTo-DlpRuleRow',
    'ConvertTo-DlpRuleLabelCheckRow',
    'Get-RuleOtherCondition',
    'ConvertTo-AutoLabelPolicyRow',
    'ConvertTo-AutoLabelRuleRow',
    'Select-CustomSensitiveType',
    'ConvertTo-CustomSitRow',
    'ConvertTo-RetentionPolicyRow',
    'ConvertTo-RetentionRuleRow',
    'ConvertTo-AuditConfigRow',
    'ConvertTo-IrmConfigRow',
    'ConvertTo-MailSecurityGroupRow',
    'Get-MailGroupKey'
)
