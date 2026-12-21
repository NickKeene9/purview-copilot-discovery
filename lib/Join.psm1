#Requires -Version 5.1
<#
.SYNOPSIS
    Post-collection join step: combines SharePoint sites with their Microsoft 365 groups and
    writes raw\Joined\Sites.csv.

.DESCRIPTION
    Reads local files only and changes nothing in the tenant. The orchestrator runs this after
    every collector and before the findings engine, and again with -ReportOnly.

    raw\Joined\Sites.csv holds every SPOSites.csv row plus:
      IsGroupSite       the site has a Microsoft 365 group (a GroupId that is not empty or all zeros)
      GroupFound        the group is in raw\Licensing\GroupOwners.csv
      GroupVisibility, GroupOwnerCount, GroupOwnerUPNs, GroupMemberCount, GroupGuestCount
      IsSystemSite      the template is in rules\system-sites.json (the root site never is)
      EffectiveOwner    the site owner if it names a person, else the group owners, else blank
      NoEffectiveOwner  not a system site, and EffectiveOwner is blank or the group has 0 owners

    The step records its result in status\Joined.json like a collector, so a missing
    SPOSites.csv shows up as a failed data point instead of a silent gap.

    Requires lib\Common.psm1.
#>

Set-StrictMode -Version 2.0

$script:SystemSitePath = Join-Path -Path (Join-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -ChildPath 'rules') -ChildPath 'system-sites.json'
$script:GuidLike = '^\{?[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}\}?(_o)?$'

function Get-SystemSiteTemplate {
    <#
    .SYNOPSIS
        Returns the system site templates from rules\system-sites.json.
    .PARAMETER Path
        Templates file. Default: rules\system-sites.json in the repo.
    .EXAMPLE
        Get-SystemSiteTemplate
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [string]$Path = $script:SystemSitePath
    )
    $parsed = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
    [string[]]@($parsed.templates | ForEach-Object { [string]$_ } | Where-Object { $_ })
}

function Test-RootSiteUrl {
    <#
    .SYNOPSIS
        True for a tenant root site URL (https://<tenant>.sharepoint.com/ with no path).
    .PARAMETER Url
        Site URL.
    .EXAMPLE
        Test-RootSiteUrl -Url 'https://contoso.sharepoint.com/'
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [AllowEmptyString()][string]$Url
    )
    return ($Url -match '^https://[^/]+\.sharepoint\.com/?$')
}

function Test-PersonOwner {
    <#
    .SYNOPSIS
        True when a site's Owner value names a person or a mailbox, not a group ID claim.
    .DESCRIPTION
        Group sites often carry the group's ID (sometimes with an _o suffix) as the site
        owner. That is not a person, so the group's owners are used instead.
        # VERIFY: the Owner value Get-SPOSite returns for group-connected sites.
    .PARAMETER Owner
        Site Owner value.
    .EXAMPLE
        Test-PersonOwner -Owner 'megan.bowen@contoso.com'
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [AllowEmptyString()][string]$Owner
    )
    $text = $Owner.Trim()
    if (-not $text) { return $false }
    return ($text -notmatch $script:GuidLike)
}

function ConvertTo-JoinedSiteRow {
    <#
    .SYNOPSIS
        Builds raw\Joined\Sites.csv rows from SPOSites.csv rows and GroupOwners.csv rows.
    .PARAMETER Sites
        SPOSites.csv rows.
    .PARAMETER Groups
        GroupOwners.csv rows, or none when the file is missing.
    .PARAMETER SystemTemplates
        Output of Get-SystemSiteTemplate.
    .PARAMETER Columns
        Output columns, in order. Default: Joined/Sites.csv in lib\OutputColumns.json.
    .EXAMPLE
        ConvertTo-JoinedSiteRow -Sites $sites -Groups $groups -SystemTemplates (Get-SystemSiteTemplate)
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()][AllowEmptyCollection()][object[]]$Sites,
        [AllowNull()][AllowEmptyCollection()][object[]]$Groups,
        [AllowNull()][AllowEmptyCollection()][string[]]$SystemTemplates,
        [string[]]$Columns = (Get-OutputColumn -Section 'Joined' -File 'Sites.csv')
    )
    $groupIndex = @{}
    foreach ($group in @($Groups | Where-Object { $null -ne $_ })) {
        $id = ([string]$group.GroupId).Trim('{', '}', ' ').ToLowerInvariant()
        if ($id) { $groupIndex[$id] = $group }
    }
    $templates = @($SystemTemplates | ForEach-Object { ([string]$_).ToUpperInvariant() })

    foreach ($site in @($Sites | Where-Object { $null -ne $_ })) {
        $row = [ordered]@{}
        foreach ($column in $Columns) {
            $property = $site.PSObject.Properties[$column]
            if ($null -ne $property) { $row[$column] = $property.Value } else { $row[$column] = '' }
        }

        $groupId = ([string](Get-PropertyValue -InputObject $site -Name 'GroupId')).Trim('{', '}', ' ').ToLowerInvariant()
        $isGroupSite = [bool]($groupId -and ($groupId -ne '00000000-0000-0000-0000-000000000000'))
        $group = $null
        if ($isGroupSite -and $groupIndex.ContainsKey($groupId)) { $group = $groupIndex[$groupId] }

        $ownerCount = $null
        $row['IsGroupSite'] = $isGroupSite
        $row['GroupFound'] = ($null -ne $group)
        $row['GroupVisibility'] = ''
        $row['GroupOwnerCount'] = ''
        $row['GroupOwnerUPNs'] = ''
        $row['GroupMemberCount'] = ''
        $row['GroupGuestCount'] = ''
        if ($null -ne $group) {
            $row['GroupVisibility'] = [string]$group.Visibility
            $row['GroupOwnerCount'] = [string]$group.OwnerCount
            $row['GroupOwnerUPNs'] = [string]$group.OwnerUPNs
            $row['GroupMemberCount'] = [string]$group.MemberCount
            $row['GroupGuestCount'] = [string]$group.GuestMemberCount
            $parsed = 0
            if ([int]::TryParse(([string]$group.OwnerCount).Trim(), [ref]$parsed)) { $ownerCount = $parsed }
        }

        $url = [string](Get-PropertyValue -InputObject $site -Name 'Url')
        $template = ([string](Get-PropertyValue -InputObject $site -Name 'Template')).ToUpperInvariant()
        $isSystem = ($templates -contains $template) -and (-not (Test-RootSiteUrl -Url $url))
        $row['IsSystemSite'] = $isSystem

        $siteOwner = [string](Get-PropertyValue -InputObject $site -Name 'Owner')
        $effective = ''
        if (Test-PersonOwner -Owner $siteOwner) { $effective = $siteOwner.Trim() }
        elseif ($null -ne $group) { $effective = [string]$group.OwnerUPNs }
        $row['EffectiveOwner'] = $effective

        $groupHasNoOwner = $isGroupSite -and ($null -ne $ownerCount) -and ($ownerCount -eq 0)
        $row['NoEffectiveOwner'] = (-not $isSystem) -and ((-not $effective) -or $groupHasNoOwner)
        [pscustomobject]$row
    }
}

function Export-JoinedData {
    <#
    .SYNOPSIS
        Runs the join step for a run folder: writes raw\Joined\Sites.csv and status\Joined.json.
    .DESCRIPTION
        Never throws for missing inputs: a missing SPOSites.csv fails the data point (and so
        the Joined section), and a missing GroupOwners.csv leaves the group columns blank
        with a warning. Rerunning replaces the earlier output.
    .PARAMETER RunFolder
        Run folder.
    .EXAMPLE
        Export-JoinedData -RunFolder 'C:\Output\contoso_20261201-0900'
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][string]$RunFolder
    )
    $full = Get-FullPath -Path $RunFolder
    $raw = Join-Path -Path $full -ChildPath 'raw'
    $sitesPath = Join-Path -Path (Join-Path -Path $raw -ChildPath 'SharePoint') -ChildPath 'SPOSites.csv'
    $groupsPath = Join-Path -Path (Join-Path -Path $raw -ChildPath 'Licensing') -ChildPath 'GroupOwners.csv'
    $outFolder = Join-Path -Path $raw -ChildPath 'Joined'
    if (-not (Test-Path -LiteralPath $outFolder)) { New-Item -Path $outFolder -ItemType Directory -Force | Out-Null }

    Write-Section -Title 'Joining collected data'
    $status = New-SectionStatus -Section 'Joined' -OutputPath $full
    $haveGroups = Test-Path -LiteralPath $groupsPath -PathType Leaf
    if (-not $haveGroups) {
        Write-Warn -Message 'raw\Licensing\GroupOwners.csv was not found, so group owners, visibility, and guests are blank in raw\Joined\Sites.csv. Rerun the Licensing section to fill them in.'
    }
    $outFile = Join-Path -Path $outFolder -ChildPath 'Sites.csv'
    # A stale file from an earlier run must not survive a failed join.
    if (Test-Path -LiteralPath $outFile -PathType Leaf) { [System.IO.File]::Delete($outFile) }
    Invoke-DataPoint -Name 'Sites' -OutFile $outFile -Status $status -ScriptBlock {
        if (-not (Test-Path -LiteralPath $sitesPath -PathType Leaf)) {
            throw 'raw\SharePoint\SPOSites.csv was not found, so sites cannot be joined. Rerun the SharePoint section.'
        }
        $groups = @()
        if ($haveGroups) { $groups = @(Import-Csv -LiteralPath $groupsPath -Encoding UTF8) }
        ConvertTo-JoinedSiteRow -Sites @(Import-Csv -LiteralPath $sitesPath -Encoding UTF8) -Groups $groups -SystemTemplates (Get-SystemSiteTemplate)
    }
    Write-SectionStatus -Status $status -Final
    return (Read-SectionStatus -OutputPath $full -Section 'Joined')
}

Export-ModuleMember -Function @(
    'Get-SystemSiteTemplate',
    'Test-RootSiteUrl',
    'Test-PersonOwner',
    'ConvertTo-JoinedSiteRow',
    'Export-JoinedData'
)
