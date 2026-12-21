#Requires -Version 5.1
<#
.SYNOPSIS
    Data shaping for the SharePoint collector: tenant sharing settings, sites, and the site summary.

.DESCRIPTION
    No function here calls a tenant. The collector reads Get-SPOTenant and Get-SPOSite and these
    functions build the CSV rows, so they can be tested with the contoso fixtures.

    Site sensitivity labels are resolved to 'Path (guid)' with the label list the Purview
    collector saved in the same run folder (raw\Purview\Labels_Full.json). When that file is
    missing, the raw GUID is kept and the path column is left empty.

    Requires lib\Common.psm1 and lib\Purview.psm1 (for the label lookup).
#>

Set-StrictMode -Version 2.0

$script:ZeroGuid = '00000000-0000-0000-0000-000000000000'
$script:StaleDays = 180

# Get-SPOTenant properties written to SPOTenant.csv, in order.
# VERIFY: property names on the installed Microsoft.Online.SharePoint.PowerShell version. A name
# the tenant object does not have is listed in the MissingProperties column instead of failing.
$script:TenantSettingNames = @(
    'SharingCapability',
    'OneDriveSharingCapability',
    'DefaultSharingLinkType',
    'DefaultLinkPermission',
    'RequireAnonymousLinksExpireInDays',
    'FileAnonymousLinkType',
    'FolderAnonymousLinkType',
    'ExternalUserExpirationRequired',
    'ExternalUserExpireInDays',
    'PreventExternalUsersFromResharing',
    'ShowEveryoneClaim',
    'ShowEveryoneExceptExternalUsersClaim',
    'ShowAllUsersClaim',
    'ConditionalAccessPolicy',
    'EnableAIPIntegration',
    'EnableSensitivityLabelforPDF',
    'SharingDomainRestrictionMode',
    'SharingAllowedDomainList',
    'SharingBlockedDomainList',
    'EmailAttestationRequired',
    'EmailAttestationReAuthDays'
)

$script:SiteColumns = @(
    'Url', 'Title', 'Template', 'IsPersonalSite', 'Owner', 'IsOwnerless', 'IsTeamsConnected', 'IsTeamsChannelConnected', 'GroupId',
    'SharingCapability', 'AllowsExternalSharing', 'SensitivityLabel', 'SensitivityLabelPath', 'HasSensitivityLabel',
    'StorageUsageCurrent', 'LastContentModifiedDate', 'DaysSinceContentModified', 'IsStale', 'LockState',
    'ConditionalAccessPolicy', 'RestrictContentOrgWideSearch', 'RestrictedAccessControl', 'RestrictedAccessControlGroups'
)

function Get-SharePointColumn {
    <#
    .SYNOPSIS
        Returns the columns of one SharePoint CSV file, in order.
    .PARAMETER File
        SPOTenant.csv, SPOSites.csv, or SPOSites_Summary.csv.
    .EXAMPLE
        Get-SharePointColumn -File 'SPOSites.csv'
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory = $true)][ValidateSet('SPOTenant.csv', 'SPOSites.csv', 'SPOSites_Summary.csv')][string]$File
    )
    switch ($File) {
        'SPOTenant.csv' { return [string[]](@($script:TenantSettingNames) + 'MissingProperties') }
        'SPOSites.csv' { return [string[]]$script:SiteColumns }
        default { return [string[]]@('Category', 'Name', 'Count') }
    }
}

function Get-SpoAdminUrl {
    <#
    .SYNOPSIS
        Returns the SharePoint admin center URL for a tenant name.
    .PARAMETER TenantName
        Tenant prefix before .onmicrosoft.com.
    .EXAMPLE
        Get-SpoAdminUrl -TenantName contoso
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][string]$TenantName
    )
    'https://{0}-admin.sharepoint.com' -f $TenantName.ToLowerInvariant()
}

function Get-RunLabelLookup {
    <#
    .SYNOPSIS
        Builds a label lookup from the Purview collector's Labels_Full.json in the run folder, or returns null.
    .PARAMETER OutputPath
        Run folder.
    .EXAMPLE
        $lookup = Get-RunLabelLookup -OutputPath $OutputPath
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][string]$OutputPath
    )
    $path = Join-Path -Path (Join-Path -Path (Join-Path -Path $OutputPath -ChildPath 'raw') -ChildPath 'Purview') -ChildPath 'Labels_Full.json'
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    try {
        $labels = @(Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json)
        # A one-element array written by Windows PowerShell 5.1 reads back as the element itself; @() covers both.
        $labels = @($labels | ForEach-Object { $_ })
        if ($labels.Count -eq 0) { return $null }
        return (Get-LabelLookup -Labels $labels)
    }
    catch {
        Write-Warn -Message ('Could not read {0}: {1}' -f $path, $_.Exception.Message)
        return $null
    }
}

function ConvertTo-SpoTenantRow {
    <#
    .SYNOPSIS
        Builds the one-row SPOTenant.csv from Get-SPOTenant.
    .PARAMETER Tenant
        Get-SPOTenant output.
    .EXAMPLE
        ConvertTo-SpoTenantRow -Tenant $tenant
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()][AllowEmptyCollection()][object[]]$Tenant
    )
    $item = @($Tenant | Where-Object { $null -ne $_ }) | Select-Object -First 1
    if ($null -eq $item) { throw 'Get-SPOTenant returned nothing.' }
    $row = [ordered]@{}
    $missing = New-Object System.Collections.Generic.List[string]
    foreach ($name in $script:TenantSettingNames) {
        if ($null -eq $item.PSObject.Properties[$name]) {
            $missing.Add($name)
            $row[$name] = ''
            continue
        }
        $row[$name] = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $item -Name $name)
    }
    $row['MissingProperties'] = ($missing -join '; ')
    [pscustomobject]$row
}

function Test-PersonalSite {
    <#
    .SYNOPSIS
        True when a site is a OneDrive personal site.
    .PARAMETER Site
        Get-SPOSite object.
    .EXAMPLE
        Test-PersonalSite -Site $site
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)][object]$Site
    )
    $template = [string](Get-PropertyValue -InputObject $Site -Name 'Template')
    $url = [string](Get-PropertyValue -InputObject $Site -Name 'Url')
    return (($template -like 'SPSPERS*') -or ($url -match '(?i)-my\.sharepoint\.com/personal/'))
}

function ConvertTo-SpoSiteRow {
    <#
    .SYNOPSIS
        Builds SPOSites.csv rows.
    .DESCRIPTION
        IsOwnerless is true when Owner is empty. # VERIFY: group-connected sites report the group
        owners claim in Owner, so an empty Owner on them also means no owner. Check against
        the site's group in Entra when this flags a group site.
        IsStale is true when the last content change is 180 or more days before -ReferenceDate.
        AllowsExternalSharing is true when SharingCapability is anything but Disabled.
        # VERIFY: Restricted Content Discovery (RestrictContentOrgWideSearch) and Restricted
        # Access Control (RestrictedAccessControl, RestrictedAccessControlGroups) property names.
    .PARAMETER Sites
        Get-SPOSite objects.
    .PARAMETER Lookup
        Label lookup from Get-RunLabelLookup, or null.
    .PARAMETER ReferenceDate
        Date the staleness is measured from (the run time).
    .EXAMPLE
        ConvertTo-SpoSiteRow -Sites $sites -Lookup $lookup -ReferenceDate ([DateTime]::UtcNow)
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()][AllowEmptyCollection()][object[]]$Sites,
        [AllowNull()]$Lookup,
        [Parameter(Mandatory = $true)][DateTime]$ReferenceDate
    )
    $reference = $ReferenceDate.ToUniversalTime()
    $rows = foreach ($site in @($Sites | Where-Object { $null -ne $_ })) {
        $groupId = [string](ConvertTo-LabelKey -Id (Get-PropertyValue -InputObject $site -Name 'GroupId'))
        if ($groupId -eq $script:ZeroGuid) { $groupId = '' }

        $label = [string](ConvertTo-LabelKey -Id (Get-PropertyValue -InputObject $site -Name 'SensitivityLabel'))
        if ($label -eq $script:ZeroGuid) { $label = '' }
        $labelPath = ''
        if ($label -and ($null -ne $Lookup)) { $labelPath = ConvertTo-LabelReferenceText -Lookup $Lookup -Reference $label }

        $modified = ConvertTo-UtcDateTime -Value (Get-PropertyValue -InputObject $site -Name 'LastContentModifiedDate')
        $days = $null
        $stale = $false
        if ($null -ne $modified) {
            $days = [int][Math]::Floor(($reference - $modified).TotalDays)
            $stale = ($days -ge $script:StaleDays)
        }

        $sharing = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $site -Name 'SharingCapability')
        $owner = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $site -Name 'Owner')

        [pscustomobject][ordered]@{
            Url                           = [string](Get-PropertyValue -InputObject $site -Name 'Url')
            Title                         = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $site -Name 'Title')
            Template                      = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $site -Name 'Template')
            IsPersonalSite                = Test-PersonalSite -Site $site
            Owner                         = $owner
            IsOwnerless                   = (-not $owner)
            IsTeamsConnected              = ConvertTo-BoolValue -Value (Get-PropertyValue -InputObject $site -Name 'IsTeamsConnected')
            IsTeamsChannelConnected       = ConvertTo-BoolValue -Value (Get-PropertyValue -InputObject $site -Name 'IsTeamsChannelConnected')
            GroupId                       = $groupId
            SharingCapability             = $sharing
            AllowsExternalSharing         = [bool]($sharing -and ($sharing -ne 'Disabled'))
            SensitivityLabel              = $label
            SensitivityLabelPath          = $labelPath
            HasSensitivityLabel           = [bool]$label
            StorageUsageCurrent           = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $site -Name 'StorageUsageCurrent')
            LastContentModifiedDate       = ConvertTo-DateText -Value $modified
            DaysSinceContentModified      = $days
            IsStale                       = $stale
            LockState                     = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $site -Name 'LockState')
            ConditionalAccessPolicy       = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $site -Name 'ConditionalAccessPolicy')
            RestrictContentOrgWideSearch  = ConvertTo-BoolValue -Value (Get-PropertyValue -InputObject $site -Name 'RestrictContentOrgWideSearch')
            RestrictedAccessControl       = ConvertTo-BoolValue -Value (Get-PropertyValue -InputObject $site -Name 'RestrictedAccessControl')
            RestrictedAccessControlGroups = ConvertTo-TextValue -Value (Get-PropertyValue -InputObject $site -Name 'RestrictedAccessControlGroups')
        }
    }
    $rows | Sort-Object -Property Url
}

function ConvertTo-SpoSiteSummaryRow {
    <#
    .SYNOPSIS
        Builds SPOSites_Summary.csv: totals, then counts by template and by sharing capability.
    .PARAMETER SiteRows
        Output of ConvertTo-SpoSiteRow.
    .PARAMETER ReferenceDate
        Date the staleness was measured from, recorded in the summary.
    .EXAMPLE
        ConvertTo-SpoSiteSummaryRow -SiteRows $rows -ReferenceDate $now
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()][AllowEmptyCollection()][object[]]$SiteRows,
        [Parameter(Mandatory = $true)][DateTime]$ReferenceDate
    )
    $rows = @($SiteRows | Where-Object { $null -ne $_ })
    $totals = [ordered]@{
        'Sites'                                    = $rows.Count
        'Personal sites (OneDrive)'                = @($rows | Where-Object { $_.IsPersonalSite }).Count
        'Teams-connected sites'                    = @($rows | Where-Object { $_.IsTeamsConnected -eq $true }).Count
        'Sites with external sharing allowed'      = @($rows | Where-Object { $_.AllowsExternalSharing }).Count
        'Sites with no sensitivity label'          = @($rows | Where-Object { -not $_.HasSensitivityLabel }).Count
        'Ownerless sites'                          = @($rows | Where-Object { $_.IsOwnerless }).Count
        ('Sites with no content change in {0} or more days' -f $script:StaleDays) = @($rows | Where-Object { $_.IsStale }).Count
        'Sites with Restricted Content Discovery'  = @($rows | Where-Object { $_.RestrictContentOrgWideSearch -eq $true }).Count
        'Sites with Restricted Access Control'     = @($rows | Where-Object { $_.RestrictedAccessControl -eq $true }).Count
    }
    [pscustomobject][ordered]@{ Category = 'Reference date'; Name = (ConvertTo-DateText -Value $ReferenceDate); Count = '' }
    foreach ($key in $totals.Keys) {
        [pscustomobject][ordered]@{ Category = 'Total'; Name = $key; Count = $totals[$key] }
    }
    foreach ($group in @($rows | Group-Object -Property Template | Sort-Object -Property Name)) {
        $name = $group.Name
        if (-not $name) { $name = '(none)' }
        [pscustomobject][ordered]@{ Category = 'Template'; Name = $name; Count = $group.Count }
    }
    foreach ($group in @($rows | Group-Object -Property SharingCapability | Sort-Object -Property Name)) {
        $name = $group.Name
        if (-not $name) { $name = '(none)' }
        [pscustomobject][ordered]@{ Category = 'SharingCapability'; Name = $name; Count = $group.Count }
    }
}

Export-ModuleMember -Function @(
    'Get-SharePointColumn',
    'Get-SpoAdminUrl',
    'Get-RunLabelLookup',
    'ConvertTo-SpoTenantRow',
    'Test-PersonalSite',
    'ConvertTo-SpoSiteRow',
    'ConvertTo-SpoSiteSummaryRow'
)
