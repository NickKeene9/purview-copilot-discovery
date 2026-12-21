#Requires -Version 5.1
<#
.SYNOPSIS
    Shared helpers for the orchestrator and every collector.

.DESCRIPTION
    Console output, data point capture, CSV, JSON, and text writers, section status
    files, run folder layout, safe property access, and the label GUID to path map.

    Nothing in this module talks to a tenant. Collectors pass their tenant reads to
    Invoke-DataPoint as script blocks, and Invoke-DataPoint runs each one in its own
    try/catch so one failure never stops the run.

    Collectors should set $ErrorActionPreference = 'Stop' at the top of the script, so
    that a non-terminating error from a tenant cmdlet fails its data point instead of
    passing silently. Invoke-DataPoint runs the block in the caller's scope, so it
    follows the caller's preference.
#>

Set-StrictMode -Version 2.0

$script:SectionNames = @('Licensing', 'Purview', 'SharePoint', 'ContentExplorer', 'ActivityExplorer')
$script:RunSubfolders = @('status', 'logs', 'Imports')
$script:Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$script:Utf8Bom = New-Object System.Text.UTF8Encoding($true)
$script:OutputColumnPath = Join-Path -Path $PSScriptRoot -ChildPath 'OutputColumns.json'
$script:OutputColumnCache = $null
$script:LicenseMapPath = Join-Path -Path (Join-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -ChildPath 'rules') -ChildPath 'license-map.json'
$script:LicenseMapCache = $null

# Error text that means a feature is not licensed or not available in the tenant, rather
# than a failure. A data point whose error matches one of these wildcard patterns is
# recorded as NotLicensed, with the raw error kept in the status file. Add a pattern here
# when a new message is seen on a live tenant.
# VERIFY: these patterns against the messages Exchange Online and IPPS return in a tenant
# without the license. The first run without auto-labeling returned an error for the
# auto-labeling cmdlets; record its exact text here.
$script:NotLicensedPatterns = @(
    '*not licensed*',
    '*isn''t licensed*',
    '*is not licensed*',
    '*does not have a license*',
    '*doesn''t have a license*',
    '*license is required*',
    '*requires a license*',
    '*requires an E5*',
    '*not available for your organization*',
    '*isn''t available for your organization*',
    '*not enabled for your organization*',
    '*not provisioned*',
    '*the term ''*'' is not recognized as the name of a cmdlet*'
)

#region Console output

function Write-Section {
    <#
    .SYNOPSIS
        Writes a section banner to the console.
    .PARAMETER Title
        Banner text.
    .EXAMPLE
        Write-Section -Title 'Purview collector'
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification = 'Operator console output. In 5.1 Write-Host writes to the information stream, so transcripts capture it.')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Title
    )
    $rule = '=' * 72
    Write-Host ''
    Write-Host $rule -ForegroundColor Cyan
    Write-Host ('  {0}' -f $Title) -ForegroundColor Cyan
    Write-Host $rule -ForegroundColor Cyan
}

function Write-Step {
    <#
    .SYNOPSIS
        Writes one progress line to the console.
    .PARAMETER Message
        Line text.
    .PARAMETER Level
        Info (default), Ok, or Detail. Controls the color only.
    .EXAMPLE
        Write-Step -Message 'Reading sensitivity labels' -Level Info
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification = 'Operator console output. In 5.1 Write-Host writes to the information stream, so transcripts capture it.')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Message,
        [ValidateSet('Info', 'Ok', 'Detail')][string]$Level = 'Info'
    )
    switch ($Level) {
        'Ok' { Write-Host ('  [ok] {0}' -f $Message) -ForegroundColor Green }
        'Detail' { Write-Host ('       {0}' -f $Message) -ForegroundColor Gray }
        default { Write-Host ('  > {0}' -f $Message) }
    }
}

function Write-Warn {
    <#
    .SYNOPSIS
        Writes a warning. Used for every data point failure so the operator sees it and the transcript records it.
    .PARAMETER Message
        Warning text.
    .EXAMPLE
        Write-Warn -Message 'Labels failed. Get-Label: access denied'
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Message
    )
    Write-Warning -Message $Message
}

function Write-RerunHint {
    <#
    .SYNOPSIS
        Tells the operator how to recover after a sign-in failure, a timeout, or a failed section.
    .DESCRIPTION
        Prints the steps CLAUDE.md requires: close all PowerShell windows and sign-in tabs,
        open a fresh window, rerun only the section with -Section and -ResumeFolder, and add
        -BrowserAuth if WAM sign-in keeps failing.
    .PARAMETER Section
        Section name to rerun.
    .PARAMETER RunFolder
        Run folder to resume.
    .PARAMETER Reason
        Short reason, for example 'Sign-in failed' or 'Timed out after 30 minutes'.
    .PARAMETER TenantName
        Tenant name for the example command.
    .PARAMETER AdminUpn
        Admin UPN for the example command.
    .EXAMPLE
        Write-RerunHint -Section Purview -RunFolder 'C:\Output\contoso_20260101-0900' -Reason 'Sign-in failed' -TenantName contoso -AdminUpn admin@contoso.com
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification = 'Operator console output. In 5.1 Write-Host writes to the information stream, so transcripts capture it.')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Section,
        [Parameter(Mandatory = $true)][string]$RunFolder,
        [string]$Reason = 'The section did not finish.',
        [string]$TenantName = '<tenant>',
        [string]$AdminUpn = '<admin UPN>'
    )
    Write-Warn -Message ('{0}: {1}' -f $Section, $Reason)
    Write-Host '  To recover:' -ForegroundColor Yellow
    Write-Host '    1. Close all PowerShell windows and any browser sign-in tabs.' -ForegroundColor Yellow
    Write-Host '    2. Open a new Windows PowerShell 5.1 window and change to the repo folder.' -ForegroundColor Yellow
    Write-Host '    3. Rerun only this section into the same run folder:' -ForegroundColor Yellow
    Write-Host ('       .\Invoke-PurviewDiscovery.ps1 -TenantName {0} -AdminUpn {1} -Section {2} -ResumeFolder "{3}"' -f $TenantName, $AdminUpn, $Section, $RunFolder) -ForegroundColor Yellow
    Write-Host '    4. If the sign-in window keeps failing, add -BrowserAuth to that command.' -ForegroundColor Yellow
}

#endregion

#region Output columns and licensing

function Get-OutputColumn {
    <#
    .SYNOPSIS
        Returns the fixed columns of one output CSV file, from lib\OutputColumns.json.
    .DESCRIPTION
        lib\OutputColumns.json is the one place every CSV's columns are defined. A file with
        no rows is written with these columns as its header, so "read succeeded, nothing
        found" is never confused with "read failed". Throws for a file that is not listed.
    .PARAMETER Section
        Folder under raw\, for example Purview or Joined.
    .PARAMETER File
        File name, for example Labels.csv.
    .EXAMPLE
        Get-OutputColumn -Section Purview -File 'Labels.csv'
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory = $true)][string]$Section,
        [Parameter(Mandatory = $true)][string]$File
    )
    $definition = Get-OutputColumnDefinition -Section $Section -File $File
    if ($null -eq $definition) { throw ('lib\OutputColumns.json has no columns for {0}/{1}.' -f $Section, $File) }
    [string[]]@($definition.columns)
}

function Get-OutputColumnDefinition {
    <#
    .SYNOPSIS
        Returns the OutputColumns.json entry for one file (columns, and extraColumns when
        the file adds columns found on the objects), or null when the file is not listed.
    .PARAMETER Section
        Folder under raw\.
    .PARAMETER File
        File name.
    .PARAMETER All
        Return every entry, keyed by '<Section>/<File>'.
    .EXAMPLE
        Get-OutputColumnDefinition -Section Purview -File 'DlpPolicies.csv'
    #>
    [CmdletBinding()]
    [OutputType([object])]
    param(
        [string]$Section,
        [string]$File,
        [switch]$All
    )
    if ($null -eq $script:OutputColumnCache) {
        $parsed = Get-Content -LiteralPath $script:OutputColumnPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $table = @{}
        foreach ($property in $parsed.files.PSObject.Properties) { $table[$property.Name] = $property.Value }
        $script:OutputColumnCache = $table
    }
    if ($All) { return $script:OutputColumnCache }
    $key = '{0}/{1}' -f $Section, $File
    if ($script:OutputColumnCache.ContainsKey($key)) { return $script:OutputColumnCache[$key] }
    return $null
}

function Test-NotLicensedError {
    <#
    .SYNOPSIS
        True when an error message says a feature is not licensed or not available, rather
        than that the read failed.
    .DESCRIPTION
        Matches the message against the wildcard list at the top of this module. Add new
        messages there.
    .PARAMETER Message
        Error message.
    .EXAMPLE
        Test-NotLicensedError -Message $_.Exception.Message
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [AllowNull()][AllowEmptyString()][string]$Message
    )
    if (-not $Message) { return $false }
    foreach ($pattern in $script:NotLicensedPatterns) {
        if ($Message -like $pattern) { return $true }
    }
    return $false
}

function Get-NotLicensedPattern {
    <#
    .SYNOPSIS
        Returns the error text patterns that mean "not licensed".
    .EXAMPLE
        Get-NotLicensedPattern
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param()
    [string[]]$script:NotLicensedPatterns
}

function Get-DataPointForFile {
    <#
    .SYNOPSIS
        Returns the latest data point in a section status that wrote (or was meant to write)
        a given file, or null.
    .DESCRIPTION
        Matches on the data point's OutputFile. Status files from before 0.2.0 have no
        OutputFile on a failed data point, so a data point named after the file is also
        accepted when it has no OutputFile.
    .PARAMETER Status
        Section status, from Read-SectionStatus.
    .PARAMETER Section
        Folder under raw\.
    .PARAMETER File
        File name.
    .EXAMPLE
        Get-DataPointForFile -Status $status -Section Purview -File 'Labels.csv'
    #>
    [CmdletBinding()]
    [OutputType([object])]
    param(
        [AllowNull()]$Status,
        [Parameter(Mandatory = $true)][string]$Section,
        [Parameter(Mandatory = $true)][string]$File
    )
    if ($null -eq $Status) { return $null }
    $relative = 'raw/{0}/{1}' -f $Section, $File
    $point = $null
    foreach ($candidate in @(Get-PropertyValue -InputObject $Status -Name 'DataPoints' -Default @() | Where-Object { $null -ne $_ })) {
        $outFile = ([string](Get-PropertyValue -InputObject $candidate -Name 'OutputFile')) -replace '\\', '/'
        $pointName = [string](Get-PropertyValue -InputObject $candidate -Name 'Name')
        $matchesFile = $outFile -and (($outFile -eq $relative) -or $outFile.EndsWith('/' + $relative, [System.StringComparison]::OrdinalIgnoreCase))
        $matchesName = (-not $outFile) -and ($pointName -eq [System.IO.Path]::GetFileNameWithoutExtension($File))
        if ($matchesFile -or $matchesName) { $point = $candidate }
    }
    return $point
}

function Get-LicenseMap {
    <#
    .SYNOPSIS
        Returns the capability entries of rules\license-map.json, in file order.
    .DESCRIPTION
        Each entry has Name, Description, Plans (service plan names), Verified, and Source.
    .PARAMETER Path
        Map file. Default: rules\license-map.json in the repo.
    .EXAMPLE
        Get-LicenseMap | Where-Object { $_.Name -eq 'CopilotDlp' }
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [string]$Path
    )
    $usePath = $script:LicenseMapPath
    if ($Path) { $usePath = Get-FullPath -Path $Path }
    if (($usePath -eq $script:LicenseMapPath) -and ($null -ne $script:LicenseMapCache)) {
        foreach ($cached in $script:LicenseMapCache) { $cached }
        return
    }
    $parsed = Get-Content -LiteralPath $usePath -Raw -Encoding UTF8 | ConvertFrom-Json
    $entries = foreach ($property in $parsed.capabilities.PSObject.Properties) {
        $value = $property.Value
        [pscustomobject]@{
            Name        = $property.Name
            Description = [string](Get-PropertyValue -InputObject $value -Name 'description')
            Plans       = [string[]]@(Get-PropertyValue -InputObject $value -Name 'plans' -Default @() | ForEach-Object { [string]$_ })
            Verified    = ((Get-PropertyValue -InputObject $value -Name 'verified') -eq $true)
            Source      = [string](Get-PropertyValue -InputObject $value -Name 'source')
        }
    }
    $entries = @($entries)
    if ($usePath -eq $script:LicenseMapPath) { $script:LicenseMapCache = $entries }
    foreach ($entry in $entries) { $entry }
}

function Get-LicenseCapabilityPlan {
    <#
    .SYNOPSIS
        Returns the service plan names that unlock one capability in rules\license-map.json.
    .PARAMETER Capability
        Capability name, for example CopilotDlp.
    .EXAMPLE
        Get-LicenseCapabilityPlan -Capability 'CopilotDlp'
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory = $true)][string]$Capability
    )
    $entry = @(Get-LicenseMap | Where-Object { $_.Name -eq $Capability }) | Select-Object -First 1
    if ($null -eq $entry) { throw ('rules\license-map.json has no capability {0}.' -f $Capability) }
    [string[]]$entry.Plans
}

function Get-CapabilityState {
    <#
    .SYNOPSIS
        Reads one capability from a run folder's raw\Licensing\Capabilities.csv: true when
        available, false when not, null when unknown (no file, no row, or no Available value).
    .DESCRIPTION
        Unknown never blocks anything: callers treat null as "go ahead and read".
    .PARAMETER RunFolder
        Run folder.
    .PARAMETER Capability
        Capability name.
    .EXAMPLE
        Get-CapabilityState -RunFolder $runFolder -Capability 'AutoLabeling'
    #>
    [CmdletBinding()]
    [OutputType([object])]
    param(
        [Parameter(Mandatory = $true)][string]$RunFolder,
        [Parameter(Mandatory = $true)][string]$Capability
    )
    $path = Join-Path -Path (Join-Path -Path (Join-Path -Path $RunFolder -ChildPath 'raw') -ChildPath 'Licensing') -ChildPath 'Capabilities.csv'
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
    try {
        $row = @(Import-Csv -LiteralPath $path -Encoding UTF8 | Where-Object { $_.Capability -eq $Capability }) | Select-Object -First 1
    }
    catch {
        return $null
    }
    if ($null -eq $row) { return $null }
    return (ConvertTo-BoolValue -Value $row.Available)
}

#endregion

#region Small utilities

function Get-SectionName {
    <#
    .SYNOPSIS
        Returns the collector section names in run order.
    .EXAMPLE
        Get-SectionName
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param()
    [string[]]$script:SectionNames
}

function Get-UtcTimestamp {
    <#
    .SYNOPSIS
        Returns the current UTC time, or a given time, as an ISO 8601 round-trip string.
    .PARAMETER Value
        Optional DateTime or string to convert. Strings are parsed as round-trip values.
    .EXAMPLE
        Get-UtcTimestamp
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowNull()][object]$Value
    )
    if ($PSBoundParameters.ContainsKey('Value')) {
        if ($null -eq $Value) { return $null }
        $date = ConvertTo-UtcDateTime -Value $Value
        if ($null -eq $date) { return [string]$Value }
        return $date.ToString('o', [System.Globalization.CultureInfo]::InvariantCulture)
    }
    [DateTime]::UtcNow.ToString('o', [System.Globalization.CultureInfo]::InvariantCulture)
}

function ConvertTo-UtcDateTime {
    <#
    .SYNOPSIS
        Converts a DateTime or an ISO 8601 string to a UTC DateTime. Returns null when it cannot.
    .DESCRIPTION
        Windows PowerShell 5.1 ConvertFrom-Json leaves ISO strings as strings, while
        PowerShell 7 turns them into DateTime. This accepts both.
    .PARAMETER Value
        DateTime or string.
    .EXAMPLE
        ConvertTo-UtcDateTime -Value '2026-01-01T09:00:00.0000000Z'
    #>
    [CmdletBinding()]
    [OutputType([DateTime])]
    param(
        [AllowNull()][object]$Value
    )
    if ($null -eq $Value) { return $null }
    if ($Value -is [DateTime]) { return $Value.ToUniversalTime() }
    $parsed = [DateTime]::MinValue
    $styles = [System.Globalization.DateTimeStyles]::RoundtripKind
    if ([DateTime]::TryParse([string]$Value, [System.Globalization.CultureInfo]::InvariantCulture, $styles, [ref]$parsed)) {
        return $parsed.ToUniversalTime()
    }
    return $null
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

function Get-FullPath {
    <#
    .SYNOPSIS
        Resolves a path (existing or not) to a full file system path.
    .DESCRIPTION
        The System.IO file methods resolve relative paths against the process directory,
        not the PowerShell location, so every path is resolved here first.
    .PARAMETER Path
        Relative or absolute path.
    .EXAMPLE
        Get-FullPath -Path '.\Output'
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][string]$Path
    )
    $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
}

function Get-PropertyValue {
    <#
    .SYNOPSIS
        Reads a property without failing when it does not exist.
    .DESCRIPTION
        Strict mode makes a missing property an error, and many Purview objects carry
        properties only in some cases. Works on objects and dictionaries. Supports a
        dotted path such as 'Settings.Count'.
    .PARAMETER InputObject
        Object or dictionary to read.
    .PARAMETER Name
        Property name, or a dotted path.
    .PARAMETER Default
        Value returned when the property is missing or null.
    .EXAMPLE
        Get-PropertyValue -InputObject $label -Name 'ParentId'
    #>
    [CmdletBinding()]
    param(
        [AllowNull()][object]$InputObject,
        [Parameter(Mandatory = $true)][string]$Name,
        [AllowNull()][object]$Default = $null
    )
    $current = $InputObject
    foreach ($part in ($Name -split '\.')) {
        if ($null -eq $current) { return $Default }
        if ($current -is [System.Collections.IDictionary]) {
            if (-not $current.Contains($part)) { return $Default }
            $current = $current[$part]
            continue
        }
        $property = $current.PSObject.Properties[$part]
        if ($null -eq $property) { return $Default }
        try {
            $current = $property.Value
        }
        catch {
            return $Default
        }
    }
    if ($null -eq $current) { return $Default }
    return $current
}

#endregion

#region Writers

function ConvertTo-FlatValue {
    <#
    .SYNOPSIS
        Converts one value to something that fits in a CSV cell.
    .DESCRIPTION
        Strings and numbers pass through. Dates become ISO 8601. Lists of simple values are
        joined with the separator. Dictionaries, nested objects, and lists of objects become
        compact JSON, so nothing is lost as System.Object[].
    .PARAMETER Value
        Value to convert.
    .PARAMETER Separator
        Separator for lists of simple values. Default '; '.
    .EXAMPLE
        ConvertTo-FlatValue -Value @('a', 'b')
    #>
    [CmdletBinding()]
    [OutputType([string], [ValueType])]
    param(
        [AllowNull()][object]$Value,
        [string]$Separator = '; '
    )
    if ($null -eq $Value) { return $null }
    if ($Value -is [string]) { return $Value }
    if ($Value -is [DateTime]) { return $Value.ToString('o', [System.Globalization.CultureInfo]::InvariantCulture) }
    if ($Value -is [ValueType]) { return $Value }
    if ($Value -is [guid]) { return $Value.ToString() }
    if ($Value -is [System.Collections.IDictionary]) {
        return (ConvertTo-Json -InputObject $Value -Compress -Depth 6)
    }
    if ($Value -is [System.Collections.IEnumerable]) {
        $items = @($Value)
        if ($items.Count -eq 0) { return '' }
        $simple = @($items | Where-Object { ($null -eq $_) -or ($_ -is [string]) -or ($_ -is [ValueType]) -or ($_ -is [guid]) })
        if ($simple.Count -eq $items.Count) {
            return (($items | ForEach-Object { if ($_ -is [DateTime]) { $_.ToString('o', [System.Globalization.CultureInfo]::InvariantCulture) } else { [string]$_ } }) -join $Separator)
        }
        return (ConvertTo-Json -InputObject $items -Compress -Depth 6)
    }
    $properties = @($Value.PSObject.Properties | Where-Object { $_.MemberType -ne 'ScriptMethod' })
    if ($properties.Count -eq 0) { return [string]$Value }
    return (ConvertTo-Json -InputObject $Value -Compress -Depth 6)
}

function ConvertTo-FlatObject {
    <#
    .SYNOPSIS
        Converts an object so every property value fits in a CSV cell.
    .PARAMETER InputObject
        Object or dictionary to flatten. A scalar becomes an object with one Value property.
    .PARAMETER Separator
        Separator for lists of simple values. Default '; '.
    .EXAMPLE
        Get-Label | ForEach-Object { ConvertTo-FlatObject -InputObject $_ }
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()][object]$InputObject,
        [string]$Separator = '; '
    )
    if ($null -eq $InputObject) { return }
    if (($InputObject -is [string]) -or ($InputObject -is [ValueType])) {
        return [pscustomobject]@{ Value = (ConvertTo-FlatValue -Value $InputObject -Separator $Separator) }
    }
    $ordered = [ordered]@{}
    if ($InputObject -is [System.Collections.IDictionary]) {
        foreach ($key in $InputObject.Keys) {
            $ordered[[string]$key] = ConvertTo-FlatValue -Value $InputObject[$key] -Separator $Separator
        }
    }
    else {
        foreach ($property in $InputObject.PSObject.Properties) {
            if ($property.MemberType -like '*Method*') { continue }
            $value = $null
            try { $value = $property.Value } catch { $value = '<unreadable>' }
            $ordered[$property.Name] = ConvertTo-FlatValue -Value $value -Separator $Separator
        }
    }
    [pscustomobject]$ordered
}

function Save-Csv {
    <#
    .SYNOPSIS
        Writes objects to a UTF-8 CSV file and returns the row count.
    .DESCRIPTION
        Flattens nested values (see ConvertTo-FlatObject) unless -NoFlatten is set, and uses
        the union of every row's property names as the columns, so rows with extra
        properties keep them. With no rows it writes a header-only file when -Columns is
        given, or an empty file otherwise, so later steps can tell "no data" from "not run".
    .PARAMETER InputObject
        Rows to write.
    .PARAMETER Path
        Output file. Parent folders are created.
    .PARAMETER Columns
        Optional column list and order, and the header when there are no rows. Properties
        not in the list are kept and appended after it, so a column is never dropped.
    .PARAMETER NoFlatten
        Write values as they are.
    .OUTPUTS
        System.Int32 row count.
    .EXAMPLE
        Save-Csv -InputObject $rows -Path (Join-Path $raw 'Labels.csv')
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Mandatory = $true)][AllowNull()][AllowEmptyCollection()][object[]]$InputObject,
        [Parameter(Mandatory = $true)][string]$Path,
        [string[]]$Columns,
        [switch]$NoFlatten
    )
    $fullPath = Get-FullPath -Path $Path
    $parent = Split-Path -Path $fullPath -Parent
    if (-not (Test-Path -LiteralPath $parent -PathType Container)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }

    $rows = @($InputObject | Where-Object { $null -ne $_ })
    if (-not $NoFlatten) {
        $rows = @($rows | ForEach-Object { ConvertTo-FlatObject -InputObject $_ })
    }

    if ($rows.Count -eq 0) {
        $header = ''
        if ($Columns) {
            $header = (($Columns | ForEach-Object { '"' + ($_ -replace '"', '""') + '"' }) -join ',') + [Environment]::NewLine
        }
        [System.IO.File]::WriteAllText($fullPath, $header, $script:Utf8Bom)
        return 0
    }

    $names = New-Object System.Collections.Generic.List[string]
    foreach ($column in @($Columns)) {
        if ($column -and -not $names.Contains($column)) { $names.Add($column) }
    }
    foreach ($row in $rows) {
        foreach ($property in $row.PSObject.Properties) {
            if (-not $names.Contains($property.Name)) { $names.Add($property.Name) }
        }
    }
    $selected = $names.ToArray()

    # -NoTypeInformation is required on 5.1 and obsolete (a warning) on 7, where it is the default.
    $csvParameters = @{ LiteralPath = $fullPath; Encoding = 'UTF8' }
    if ($PSVersionTable.PSVersion.Major -lt 6) { $csvParameters['NoTypeInformation'] = $true }
    $rows | Select-Object -Property $selected | Export-Csv @csvParameters
    return $rows.Count
}

function Save-Json {
    <#
    .SYNOPSIS
        Writes an object or a list to a UTF-8 JSON file (depth 20 by default).
    .DESCRIPTION
        A list is always written as a JSON array, even with one or zero items. A single
        object is written as an object unless -AsArray is set.
    .PARAMETER InputObject
        Object or list to write.
    .PARAMETER Path
        Output file. Parent folders are created.
    .PARAMETER Depth
        Serialization depth. Default 20.
    .PARAMETER AsArray
        Always write a JSON array.
    .EXAMPLE
        Save-Json -InputObject $labels -Path (Join-Path $raw 'Labels_Full.json')
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][AllowNull()][object]$InputObject,
        [Parameter(Mandatory = $true)][string]$Path,
        [ValidateRange(1, 100)][int]$Depth = 20,
        [switch]$AsArray
    )
    $fullPath = Get-FullPath -Path $Path
    $parent = Split-Path -Path $fullPath -Parent
    if (-not (Test-Path -LiteralPath $parent -PathType Container)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }

    $isList = ($InputObject -is [System.Collections.IEnumerable]) -and
        -not ($InputObject -is [string]) -and
        -not ($InputObject -is [System.Collections.IDictionary])

    if ($null -eq $InputObject) {
        $json = 'null'
        if ($AsArray) { $json = '[]' }
    }
    elseif ($isList -or $AsArray) {
        $items = [object[]]@($InputObject | Where-Object { $null -ne $_ })
        if ($items.Count -eq 0) {
            $json = '[]'
        }
        else {
            $json = ConvertTo-Json -InputObject $items -Depth $Depth
            # Windows PowerShell 5.1 writes a one-item array as a bare object.
            if (-not $json.TrimStart().StartsWith('[')) { $json = '[' + $json + ']' }
        }
    }
    else {
        $json = ConvertTo-Json -InputObject $InputObject -Depth $Depth
    }
    [System.IO.File]::WriteAllText($fullPath, $json, $script:Utf8NoBom)
}

function Save-Text {
    <#
    .SYNOPSIS
        Writes lines of text to a UTF-8 file and returns the line count.
    .PARAMETER InputObject
        Lines to write. Non-string values are converted with ToString.
    .PARAMETER Path
        Output file. Parent folders are created.
    .OUTPUTS
        System.Int32 line count.
    .EXAMPLE
        Save-Text -InputObject $ruleLines -Path (Join-Path $raw 'DynamicGroupRule.txt')
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Mandatory = $true)][AllowNull()][AllowEmptyCollection()][object[]]$InputObject,
        [Parameter(Mandatory = $true)][string]$Path
    )
    $fullPath = Get-FullPath -Path $Path
    $parent = Split-Path -Path $fullPath -Parent
    if (-not (Test-Path -LiteralPath $parent -PathType Container)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    $lines = @($InputObject | Where-Object { $null -ne $_ } | ForEach-Object { [string]$_ })
    $text = ''
    if ($lines.Count -gt 0) { $text = ($lines -join [Environment]::NewLine) + [Environment]::NewLine }
    [System.IO.File]::WriteAllText($fullPath, $text, $script:Utf8NoBom)
    return $lines.Count
}

#endregion

#region Section status

function New-SectionStatus {
    <#
    .SYNOPSIS
        Creates the in-memory status record for one section.
    .DESCRIPTION
        Invoke-DataPoint adds one entry per data point and saves the file after each one
        (with Result 'Running'), so a timeout or crash still leaves a record of what was
        collected. Write-SectionStatus -Final sets the end time and overall result.
    .PARAMETER Section
        Section name.
    .PARAMETER OutputPath
        Run folder.
    .EXAMPLE
        $status = New-SectionStatus -Section Purview -OutputPath $OutputPath
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Builds an in-memory object only. Nothing is written.')]
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][string]$Section,
        [Parameter(Mandatory = $true)][string]$OutputPath
    )
    [pscustomobject]@{
        Section      = $Section
        Result       = 'Running'
        StartTimeUtc = Get-UtcTimestamp
        EndTimeUtc   = $null
        Error        = $null
        DataPoints   = New-Object System.Collections.Generic.List[object]
        RunFolder    = (Get-FullPath -Path $OutputPath).TrimEnd('\', '/')
    }
}

function Get-SectionStatusPath {
    <#
    .SYNOPSIS
        Returns the path of status\<Section>.json in a run folder.
    .PARAMETER OutputPath
        Run folder.
    .PARAMETER Section
        Section name.
    .EXAMPLE
        Get-SectionStatusPath -OutputPath $runFolder -Section Licensing
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][string]$OutputPath,
        [Parameter(Mandatory = $true)][string]$Section
    )
    Join-Path -Path (Join-Path -Path (Get-FullPath -Path $OutputPath) -ChildPath 'status') -ChildPath ($Section + '.json')
}

function Get-SectionResult {
    <#
    .SYNOPSIS
        Works out a section's overall result from its data points.
    .DESCRIPTION
        No failed data points: Success. NotLicensed data points are not failures, so a
        section with only Success and NotLicensed data points is Success. Every data point
        failed, or none ran: Failed. Otherwise: Partial.
    .PARAMETER DataPoints
        Data point entries.
    .EXAMPLE
        Get-SectionResult -DataPoints $status.DataPoints
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowNull()][AllowEmptyCollection()][object[]]$DataPoints
    )
    $points = @($DataPoints | Where-Object { $null -ne $_ })
    if ($points.Count -eq 0) { return 'Failed' }
    $failed = @($points | Where-Object { (Get-PropertyValue -InputObject $_ -Name 'Result') -eq 'Failed' }).Count
    if ($failed -eq 0) { return 'Success' }
    if ($failed -eq $points.Count) { return 'Failed' }
    return 'Partial'
}

function Write-SectionStatus {
    <#
    .SYNOPSIS
        Saves a section status to status\<Section>.json.
    .DESCRIPTION
        Without -Final it saves progress with Result 'Running'. With -Final it sets the end
        time and the overall result: the -Result value if given, otherwise the result
        worked out from the data points. Accepts records from New-SectionStatus and records
        read back with Read-SectionStatus.
    .PARAMETER Status
        Status record.
    .PARAMETER OutputPath
        Run folder. Required when the record did not come from New-SectionStatus.
    .PARAMETER Final
        Set the end time and the overall result.
    .PARAMETER Result
        Override the overall result: Success, Partial, Failed, or TimedOut.
    .PARAMETER ErrorMessage
        Section-level error, for example a sign-in failure.
    .EXAMPLE
        Write-SectionStatus -Status $status -Final
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Status,
        [string]$OutputPath,
        [switch]$Final,
        [ValidateSet('Success', 'Partial', 'Failed', 'TimedOut')][string]$Result,
        [string]$ErrorMessage
    )
    $runFolder = Get-PropertyValue -InputObject $Status -Name 'RunFolder'
    if ($OutputPath) { $runFolder = $OutputPath }
    if (-not $runFolder) { throw 'Write-SectionStatus needs -OutputPath for a status record that was read from disk.' }

    $points = @(Get-PropertyValue -InputObject $Status -Name 'DataPoints' -Default @())
    $errorText = Get-PropertyValue -InputObject $Status -Name 'Error'
    if ($ErrorMessage) { $errorText = $ErrorMessage }

    $overall = 'Running'
    $endTime = Get-PropertyValue -InputObject $Status -Name 'EndTimeUtc'
    if ($Final) {
        $endTime = Get-UtcTimestamp
        if ($Result) { $overall = $Result } else { $overall = Get-SectionResult -DataPoints $points }
        if (($overall -eq 'Failed') -and ($points.Count -eq 0) -and -not $errorText) {
            $errorText = 'No data points were collected.'
        }
    }

    $record = [ordered]@{
        Section      = [string](Get-PropertyValue -InputObject $Status -Name 'Section')
        Result       = $overall
        StartTimeUtc = Get-UtcTimestamp -Value (Get-PropertyValue -InputObject $Status -Name 'StartTimeUtc')
        EndTimeUtc   = Get-UtcTimestamp -Value $endTime
        Error        = $errorText
        DataPoints   = [object[]]$points
    }

    if ($Status.PSObject.Properties['Result']) { $Status.Result = $overall }
    if ($Status.PSObject.Properties['EndTimeUtc']) { $Status.EndTimeUtc = $record.EndTimeUtc }
    if ($Status.PSObject.Properties['Error']) { $Status.Error = $errorText }

    $path = Get-SectionStatusPath -OutputPath $runFolder -Section $record.Section
    Save-Json -InputObject ([pscustomobject]$record) -Path $path -Depth 6
}

function Read-SectionStatus {
    <#
    .SYNOPSIS
        Reads status\<Section>.json from a run folder. Returns null when it is missing or unreadable.
    .PARAMETER OutputPath
        Run folder.
    .PARAMETER Section
        Section name.
    .PARAMETER NotBeforeUtc
        Ignore a status file whose StartTimeUtc is earlier than this, for example one left by
        an earlier run of the same section in a resumed folder.
    .EXAMPLE
        Read-SectionStatus -OutputPath $runFolder -Section Purview
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$OutputPath,
        [Parameter(Mandatory = $true)][string]$Section,
        [AllowNull()][object]$NotBeforeUtc
    )
    $path = Get-SectionStatusPath -OutputPath $OutputPath -Section $Section
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
    try {
        $status = [System.IO.File]::ReadAllText($path) | ConvertFrom-Json
    }
    catch {
        Write-Warn -Message ('Could not read {0}: {1}' -f $path, $_.Exception.Message)
        return $null
    }
    if ($null -ne $NotBeforeUtc) {
        $limit = ConvertTo-UtcDateTime -Value $NotBeforeUtc
        $started = ConvertTo-UtcDateTime -Value (Get-PropertyValue -InputObject $status -Name 'StartTimeUtc')
        if (($null -eq $started) -or ($started -lt $limit)) { return $null }
    }
    return $status
}

#endregion

#region Data points

function Get-RunRelativePath {
    <#
    .SYNOPSIS
        Returns a path relative to the run folder when it is inside it, otherwise the full path.
    .PARAMETER Path
        Full path.
    .PARAMETER RunFolder
        Run folder.
    .EXAMPLE
        Get-RunRelativePath -Path $file -RunFolder $runFolder
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [AllowNull()][string]$RunFolder
    )
    if (-not $RunFolder) { return $Path }
    $root = $RunFolder.TrimEnd('\', '/')
    if ($Path.StartsWith($root + [System.IO.Path]::DirectorySeparatorChar, [System.StringComparison]::OrdinalIgnoreCase) -or
        $Path.StartsWith($root + '/', [System.StringComparison]::OrdinalIgnoreCase)) {
        return $Path.Substring($root.Length + 1)
    }
    return $Path
}

function Invoke-DataPoint {
    <#
    .SYNOPSIS
        Collects one data point in its own try/catch, saves it, and records its status. Never throws.
    .DESCRIPTION
        Runs the script block, then saves what it returns to -OutFile. The format follows
        the extension: .csv (default, flattened), .json (raw, depth 20), or .txt (lines).
        With -Raw it also saves the unflattened result as JSON, to -RawOutFile or to
        <OutFile name>_Full.json.

        A CSV with no rows is written with its header (from -Columns, or else from
        lib\OutputColumns.json for <section folder>/<file name>), and the data point is
        Success with 0 rows. So a header-only file means "read, nothing found", and a
        missing file means "not read". The intended output file is recorded in the status
        even when the read fails, so later steps can find the data point for a file.

        On failure it writes a warning with the data point name, the failing cmdlet, and
        the error message, records them in the section status, and returns nothing. When
        the error says the feature is not licensed or not available in the tenant (see
        Test-NotLicensedError), the result is NotLicensed instead of Failed, with the raw
        error kept, and no file is written. On success with -PassThru it returns the
        collected objects so later data points can reuse them.
    .PARAMETER Name
        Data point name, as shown in the status file.
    .PARAMETER ScriptBlock
        The read to run. It runs in the caller's scope.
    .PARAMETER OutFile
        Output file path.
    .PARAMETER Raw
        Also save the unflattened result as JSON.
    .PARAMETER RawOutFile
        Path for the -Raw JSON file.
    .PARAMETER Columns
        Column list for CSV output. Also used for the header when there are no rows.
        Default: the file's entry in lib\OutputColumns.json.
    .PARAMETER Status
        Section status record from New-SectionStatus.
    .PARAMETER PassThru
        Return the collected objects.
    .PARAMETER Capability
        A capability in rules\license-map.json that this read needs. When the run folder's
        raw\Licensing\Capabilities.csv says it is not available, the read is not run and the
        data point is recorded as NotLicensed. When the state is unknown, the read runs.
    .EXAMPLE
        $labels = Invoke-DataPoint -Name 'Labels (raw)' -OutFile (Join-Path $raw 'Labels_Full.json') -Status $status -PassThru -ScriptBlock { Get-Label }
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][scriptblock]$ScriptBlock,
        [Parameter(Mandatory = $true)][string]$OutFile,
        [switch]$Raw,
        [string]$RawOutFile,
        [string[]]$Columns,
        $Status,
        [switch]$PassThru,
        [string]$Capability
    )

    $started = [DateTime]::UtcNow
    $runFolder = $null
    if ($null -ne $Status) { $runFolder = Get-PropertyValue -InputObject $Status -Name 'RunFolder' }
    $skipReason = $null
    if ($Capability -and $runFolder) {
        if ((Get-CapabilityState -RunFolder $runFolder -Capability $Capability) -eq $false) {
            $skipReason = 'Not read: no subscribed SKU has a service plan that unlocks {0} (raw\Licensing\Capabilities.csv, from rules\license-map.json).' -f $Capability
        }
    }

    $intendedOut = Get-FullPath -Path $OutFile
    $intendedExtension = [System.IO.Path]::GetExtension($intendedOut).ToLowerInvariant()
    if (($intendedExtension -ne '.json') -and ($intendedExtension -ne '.txt') -and (-not $PSBoundParameters.ContainsKey('Columns'))) {
        $folderName = Split-Path -Path (Split-Path -Path $intendedOut -Parent) -Leaf
        $definition = Get-OutputColumnDefinition -Section $folderName -File ([System.IO.Path]::GetFileName($intendedOut))
        if ($null -ne $definition) { $Columns = [string[]]@($definition.columns) }
    }

    $entry = [ordered]@{
        Name            = $Name
        Result          = 'Failed'
        RowCount        = 0
        OutputFile      = (Get-RunRelativePath -Path $intendedOut -RunFolder $runFolder)
        RawOutputFile   = $null
        Cmdlet          = $null
        Error           = $null
        DurationSeconds = 0
    }
    $data = @()
    $succeeded = $false

    try {
        if ($null -ne $skipReason) {
            $entry.Result = 'NotLicensed'
            $entry.Error = $skipReason
            Write-Step -Message ('{0}: not licensed in this tenant ({1}), so it was not read.' -f $Name, $Capability) -Level Detail
            return
        }
        $data = @(& $ScriptBlock | Where-Object { $null -ne $_ })

        $fullOut = Get-FullPath -Path $OutFile
        $extension = [System.IO.Path]::GetExtension($fullOut).ToLowerInvariant()
        switch ($extension) {
            '.json' {
                Save-Json -InputObject $data -Path $fullOut -AsArray
                $entry.RowCount = $data.Count
            }
            '.txt' {
                $entry.RowCount = Save-Text -InputObject $data -Path $fullOut
            }
            default {
                $entry.RowCount = Save-Csv -InputObject $data -Path $fullOut -Columns $Columns
            }
        }
        $entry.OutputFile = Get-RunRelativePath -Path $fullOut -RunFolder $runFolder

        if ($Raw) {
            $rawPath = $RawOutFile
            if (-not $rawPath) {
                $rawPath = Join-Path -Path (Split-Path -Path $fullOut -Parent) -ChildPath ([System.IO.Path]::GetFileNameWithoutExtension($fullOut) + '_Full.json')
            }
            $rawFull = Get-FullPath -Path $rawPath
            Save-Json -InputObject $data -Path $rawFull -AsArray
            $entry.RawOutputFile = Get-RunRelativePath -Path $rawFull -RunFolder $runFolder
        }

        $entry.Result = 'Success'
        $succeeded = $true
    }
    catch {
        $errorRecord = $_
        $entry.Error = $errorRecord.Exception.Message
        $command = $null
        if ($errorRecord.InvocationInfo -and $errorRecord.InvocationInfo.MyCommand) {
            $command = $errorRecord.InvocationInfo.MyCommand.Name
        }
        $entry.Cmdlet = $command
        $source = 'error'
        if ($command) { $source = $command }
        if (Test-NotLicensedError -Message $entry.Error) {
            $entry.Result = 'NotLicensed'
            Write-Step -Message ('{0}: not licensed or not available in this tenant ({1}).' -f $Name, $source) -Level Detail
        }
        else {
            Write-Warn -Message ('{0} failed. {1}: {2}' -f $Name, $source, $entry.Error)
        }
    }
    finally {
        $entry.DurationSeconds = [Math]::Round(([DateTime]::UtcNow - $started).TotalSeconds, 2)
        if ($null -ne $Status) {
            try {
                $Status.DataPoints.Add([pscustomobject]$entry)
                Write-SectionStatus -Status $Status
            }
            catch {
                Write-Warn -Message ('Could not record status for {0}: {1}' -f $Name, $_.Exception.Message)
            }
        }
    }

    if ($succeeded) {
        Write-Step -Message ('{0}: {1} row(s)' -f $Name, $entry.RowCount) -Level Ok
        if ($PassThru) { $data }
    }
}

#endregion

#region Run folder

function Write-DataPointResult {
    <#
    .SYNOPSIS
        Records a status entry that has no output file, such as a sign-in or a skipped read.
    .DESCRIPTION
        Adds the entry to the section status and saves progress. Use it for a connect step,
        or for data points skipped because their sign-in failed, so the status file still
        lists every expected data point. Never throws.
    .PARAMETER Status
        Section status record from New-SectionStatus.
    .PARAMETER Name
        Data point name.
    .PARAMETER Result
        Success, Failed, or NotLicensed (the feature is not licensed in the tenant, so the
        read was not attempted or was refused for that reason).
    .PARAMETER ErrorMessage
        Error text for a failure, or the reason for NotLicensed.
    .PARAMETER Cmdlet
        Cmdlet that failed.
    .PARAMETER OutFile
        The file the skipped data point would have written, so later steps can find its
        status from the file name.
    .EXAMPLE
        Write-DataPointResult -Status $status -Name 'Labels' -Result Failed -ErrorMessage 'Skipped: IPPS sign-in failed.'
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Status,
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][ValidateSet('Success', 'Failed', 'NotLicensed')][string]$Result,
        [string]$ErrorMessage,
        [string]$Cmdlet,
        [string]$OutFile
    )
    try {
        $relativeOut = $null
        if ($OutFile) { $relativeOut = Get-RunRelativePath -Path (Get-FullPath -Path $OutFile) -RunFolder (Get-PropertyValue -InputObject $Status -Name 'RunFolder') }
        $Status.DataPoints.Add([pscustomobject][ordered]@{
                Name            = $Name
                Result          = $Result
                RowCount        = 0
                OutputFile      = $relativeOut
                RawOutputFile   = $null
                Cmdlet          = $Cmdlet
                Error           = $ErrorMessage
                DurationSeconds = 0
            })
        Write-SectionStatus -Status $Status
    }
    catch {
        Write-Warn -Message ('Could not record status for {0}: {1}' -f $Name, $_.Exception.Message)
    }
}

function New-RunFolder {
    <#
    .SYNOPSIS
        Creates a run folder with its standard layout, or completes the layout of an existing one.
    .DESCRIPTION
        New runs go to <OutputRoot>\<TenantName>_<yyyyMMdd-HHmm>. If that folder already
        exists (two runs in the same minute), a numeric suffix is added. With -ExistingPath
        the folder is kept and any missing subfolders are added. Layout:
        raw\<each section>, status, logs, Imports.
    .PARAMETER OutputRoot
        Parent folder for new runs.
    .PARAMETER TenantName
        Tenant name, used in the folder name.
    .PARAMETER ExistingPath
        Existing run folder to complete (used with -ResumeFolder).
    .PARAMETER Now
        Time to use in the folder name. Default: local now.
    .OUTPUTS
        System.String full path of the run folder.
    .EXAMPLE
        $runFolder = New-RunFolder -OutputRoot .\Output -TenantName contoso
    #>
    [CmdletBinding(SupportsShouldProcess = $true, DefaultParameterSetName = 'New')]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true, ParameterSetName = 'New')][string]$OutputRoot,
        [Parameter(Mandatory = $true, ParameterSetName = 'New')][string]$TenantName,
        [Parameter(Mandatory = $true, ParameterSetName = 'Existing')][string]$ExistingPath,
        [Parameter(ParameterSetName = 'New')][DateTime]$Now = (Get-Date)
    )

    if ($PSCmdlet.ParameterSetName -eq 'Existing') {
        $runFolder = (Get-FullPath -Path $ExistingPath).TrimEnd('\', '/')
    }
    else {
        $root = (Get-FullPath -Path $OutputRoot).TrimEnd('\', '/')
        $baseName = '{0}_{1}' -f $TenantName, $Now.ToString('yyyyMMdd-HHmm', [System.Globalization.CultureInfo]::InvariantCulture)
        $runFolder = Join-Path -Path $root -ChildPath $baseName
        $suffix = 2
        while (Test-Path -LiteralPath $runFolder) {
            $runFolder = Join-Path -Path $root -ChildPath ('{0}_{1}' -f $baseName, $suffix)
            $suffix++
        }
    }

    $folders = @($runFolder)
    foreach ($section in $script:SectionNames) { $folders += (Join-Path -Path (Join-Path -Path $runFolder -ChildPath 'raw') -ChildPath $section) }
    foreach ($name in $script:RunSubfolders) { $folders += (Join-Path -Path $runFolder -ChildPath $name) }

    foreach ($folder in $folders) {
        if (-not (Test-Path -LiteralPath $folder -PathType Container)) {
            if ($PSCmdlet.ShouldProcess($folder, 'Create folder')) {
                New-Item -ItemType Directory -Path $folder -Force | Out-Null
            }
        }
    }
    return $runFolder
}

#endregion

#region Labels

function ConvertTo-LabelKey {
    <#
    .SYNOPSIS
        Normalizes a label GUID for lookups: string, no braces, lower case.
    .PARAMETER Id
        GUID as a string or [guid].
    .EXAMPLE
        ConvertTo-LabelKey -Id '{11111111-AAAA-1111-1111-111111111111}'
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowNull()][object]$Id
    )
    if ($null -eq $Id) { return $null }
    $text = ([string]$Id).Trim().Trim('{', '}').ToLowerInvariant()
    if (-not $text) { return $null }
    return $text
}

function Get-LabelPathMap {
    <#
    .SYNOPSIS
        Builds a map from label GUID to its Parent/Child display path.
    .DESCRIPTION
        Sub-label names repeat across parents (for example 'All Employees' under both
        'Confidential' and 'Highly Confidential'), so every label reference in any output
        uses the path plus the GUID, never the display name alone.

        Each label is indexed by both Guid and ImmutableId. ParentId is resolved against
        both. The map values carry Guid, ImmutableId, DisplayName, Name, ParentId, Path,
        IsSubLabel, and Reference ('Path (guid)').
    .PARAMETER Labels
        Label objects, for example Get-Label output or Labels_Full.json read back.
    .OUTPUTS
        System.Collections.Hashtable keyed by normalized GUID.
    .EXAMPLE
        $map = Get-LabelPathMap -Labels (Get-Label)
        $map[(ConvertTo-LabelKey -Id $policyDefault)].Path
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory = $true)][AllowNull()][AllowEmptyCollection()][object[]]$Labels
    )

    # VERIFY: Get-Label returns Guid, ImmutableId, ParentId, DisplayName, and Name. Confirm on
    # first run that ParentId holds the parent's Guid (or ImmutableId) as a string. Both are indexed.
    $byKey = @{}
    $records = New-Object System.Collections.Generic.List[object]
    foreach ($label in @($Labels | Where-Object { $null -ne $_ })) {
        $guid = ConvertTo-LabelKey -Id (Get-PropertyValue -InputObject $label -Name 'Guid')
        $immutable = ConvertTo-LabelKey -Id (Get-PropertyValue -InputObject $label -Name 'ImmutableId')
        if (-not $guid) { $guid = $immutable }
        if (-not $guid) { continue }
        $display = [string](Get-PropertyValue -InputObject $label -Name 'DisplayName')
        $name = [string](Get-PropertyValue -InputObject $label -Name 'Name')
        if (-not $display) { $display = $name }
        if (-not $display) { $display = $guid }
        $record = [pscustomobject]@{
            Guid        = $guid
            ImmutableId = $immutable
            DisplayName = $display
            Name        = $name
            ParentId    = ConvertTo-LabelKey -Id (Get-PropertyValue -InputObject $label -Name 'ParentId')
        }
        $records.Add($record)
        $byKey[$guid] = $record
        if ($immutable -and -not $byKey.ContainsKey($immutable)) { $byKey[$immutable] = $record }
    }

    $map = @{}
    foreach ($record in $records) {
        $segments = New-Object System.Collections.Generic.List[string]
        $segments.Add($record.DisplayName)
        $seen = @{ $record.Guid = $true }
        $parentKey = $record.ParentId
        $depth = 0
        while ($parentKey -and $depth -lt 10) {
            if ($byKey.ContainsKey($parentKey)) {
                $parent = $byKey[$parentKey]
                if ($seen.ContainsKey($parent.Guid)) { break }
                $seen[$parent.Guid] = $true
                $segments.Insert(0, $parent.DisplayName)
                $parentKey = $parent.ParentId
            }
            else {
                $segments.Insert(0, ('(missing parent {0})' -f $parentKey))
                $parentKey = $null
            }
            $depth++
        }
        $path = $segments -join '/'
        $entry = [pscustomobject]@{
            Guid        = $record.Guid
            ImmutableId = $record.ImmutableId
            DisplayName = $record.DisplayName
            Name        = $record.Name
            ParentId    = $record.ParentId
            Path        = $path
            IsSubLabel  = [bool]$record.ParentId
            Reference   = ('{0} ({1})' -f $path, $record.Guid)
        }
        $map[$record.Guid] = $entry
        if ($record.ImmutableId -and -not $map.ContainsKey($record.ImmutableId)) { $map[$record.ImmutableId] = $entry }
    }
    return $map
}

function Get-LabelReference {
    <#
    .SYNOPSIS
        Returns the 'Path (guid)' text for a label GUID.
    .DESCRIPTION
        A GUID in the map returns its path and GUID. A GUID equal to the tenant ID means
        the item was encrypted directly, with no label. Any other GUID is unknown, which in
        Content Explorer data usually means another organization's label.
    .PARAMETER Map
        Output of Get-LabelPathMap.
    .PARAMETER Id
        Label GUID.
    .PARAMETER TenantId
        Tenant ID, to recognize direct encryption.
    .EXAMPLE
        Get-LabelReference -Map $map -Id $rule.LabelId -TenantId $tenantId
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][hashtable]$Map,
        [AllowNull()][object]$Id,
        [AllowNull()][object]$TenantId
    )
    $key = ConvertTo-LabelKey -Id $Id
    if (-not $key) { return '' }
    if ($Map.ContainsKey($key)) { return $Map[$key].Reference }
    $tenantKey = ConvertTo-LabelKey -Id $TenantId
    if ($tenantKey -and ($key -eq $tenantKey)) { return ('Direct encryption, no label ({0})' -f $key) }
    return ('Unknown label ({0})' -f $key)
}

#endregion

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

Export-ModuleMember -Function @(
    'ConvertTo-MarkdownText',
    'Write-Section',
    'Write-Step',
    'Write-Warn',
    'Write-RerunHint',
    'Get-SectionName',
    'Get-UtcTimestamp',
    'ConvertTo-UtcDateTime',
    'Get-FullPath',
    'Get-PropertyValue',
    'ConvertTo-BoolValue',
    'ConvertTo-TextValue',
    'ConvertTo-DateText',
    'ConvertTo-FlatValue',
    'ConvertTo-FlatObject',
    'Save-Csv',
    'Save-Json',
    'Save-Text',
    'New-SectionStatus',
    'Get-SectionStatusPath',
    'Get-SectionResult',
    'Write-SectionStatus',
    'Read-SectionStatus',
    'Get-RunRelativePath',
    'Get-OutputColumn',
    'Get-OutputColumnDefinition',
    'Test-NotLicensedError',
    'Get-NotLicensedPattern',
    'Get-DataPointForFile',
    'Get-LicenseMap',
    'Get-LicenseCapabilityPlan',
    'Get-CapabilityState',
    'Invoke-DataPoint',
    'Write-DataPointResult',
    'New-RunFolder',
    'ConvertTo-LabelKey',
    'Get-LabelPathMap',
    'Get-LabelReference'
)
