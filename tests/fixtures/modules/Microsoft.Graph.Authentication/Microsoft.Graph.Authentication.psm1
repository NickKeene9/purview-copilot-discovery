#Requires -Version 5.1
<#
.SYNOPSIS
    Test double for Microsoft.Graph.Authentication. Serves Graph responses from fixture files.

.DESCRIPTION
    tests\Licensing.Tests.ps1 puts this folder first on PSModulePath so the Licensing
    collector imports it instead of the real module. It never connects to anything.

    Environment variables:
      PURVIEW_DISCOVERY_FAKE_GRAPH_DATA     Folder with organization.json, subscribedSkus.json, users.json, groups.json.
      PURVIEW_DISCOVERY_FAKE_GRAPH_LOG      File that receives one JSON line per call.
      PURVIEW_DISCOVERY_FAKE_GRAPH_FAIL     Comma-separated failures: Connect, organization, subscribedSkus, users, groups,
                                            guests, unifiedGroups, groupowners:<id>, groupmembers:<id>.
      PURVIEW_DISCOVERY_FAKE_GRAPH_ACCOUNT  Account returned by Get-MgContext. Default admin@contoso.com.

    Users are served two per page with @odata.nextLink, to exercise paging.
#>

Set-StrictMode -Version 2.0

$script:Connected = $false
$script:PageSize = 2

function Write-FakeGraphLog {
    <#
    .SYNOPSIS
        Appends one call record to the fake's log file.
    .PARAMETER Record
        Call details.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][hashtable]$Record)
    if ($env:PURVIEW_DISCOVERY_FAKE_GRAPH_LOG) {
        Add-Content -LiteralPath $env:PURVIEW_DISCOVERY_FAKE_GRAPH_LOG -Value (ConvertTo-Json -InputObject $Record -Compress -Depth 5)
    }
}

function Test-FakeGraphFailure {
    <#
    .SYNOPSIS
        True when the named failure is switched on.
    .PARAMETER Name
        Failure name.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory = $true)][string]$Name)
    $list = @([string]$env:PURVIEW_DISCOVERY_FAKE_GRAPH_FAIL -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    return ($list -contains $Name)
}

function Get-FakeGraphData {
    <#
    .SYNOPSIS
        Reads one fixture file and returns its 'value' list.
    .PARAMETER Name
        File name without extension.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory = $true)][string]$Name)
    $path = Join-Path -Path $env:PURVIEW_DISCOVERY_FAKE_GRAPH_DATA -ChildPath ($Name + '.json')
    $data = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($item in @($data.value)) { $item }
}

function Connect-MgGraph {
    <#
    .SYNOPSIS
        Fake Connect-MgGraph. Records its parameters.
    .PARAMETER Scopes
        Scopes.
    .PARAMETER TenantId
        Tenant.
    .PARAMETER ContextScope
        Context scope.
    .PARAMETER NoWelcome
        Ignored.
    #>
    [CmdletBinding()]
    param([string[]]$Scopes, [string]$TenantId, [string]$ContextScope, [switch]$NoWelcome)
    Write-FakeGraphLog -Record @{ Command = 'Connect-MgGraph'; Scopes = @($Scopes); TenantId = $TenantId; ContextScope = $ContextScope; NoWelcome = [bool]$NoWelcome }
    if (Test-FakeGraphFailure -Name 'Connect') { throw 'Fake sign-in failure.' }
    $script:Connected = $true
}

function Disconnect-MgGraph {
    <#
    .SYNOPSIS
        Fake Disconnect-MgGraph.
    #>
    [CmdletBinding()]
    param()
    Write-FakeGraphLog -Record @{ Command = 'Disconnect-MgGraph' }
    $script:Connected = $false
}

function Get-MgContext {
    <#
    .SYNOPSIS
        Fake Get-MgContext.
    #>
    [CmdletBinding()]
    param()
    $account = 'admin@contoso.com'
    if ($env:PURVIEW_DISCOVERY_FAKE_GRAPH_ACCOUNT) { $account = $env:PURVIEW_DISCOVERY_FAKE_GRAPH_ACCOUNT }
    [pscustomobject]@{ Account = $account; TenantId = '7e57c0de-0000-4000-8000-000000000001' }
}

function Invoke-MgGraphRequest {
    <#
    .SYNOPSIS
        Fake Invoke-MgGraphRequest. Accepts GET only and serves fixture data.
    .PARAMETER Method
        Must be GET.
    .PARAMETER Uri
        Relative or absolute Graph URI.
    .PARAMETER OutputType
        Must be PSObject.
    #>
    [CmdletBinding()]
    param([string]$Method, [string]$Uri, [string]$OutputType)
    Write-FakeGraphLog -Record @{ Command = 'Invoke-MgGraphRequest'; Method = $Method; Uri = $Uri; OutputType = $OutputType }
    if ($Method -ne 'GET') { throw ('The fake only answers GET, not {0}.' -f $Method) }
    if (-not $script:Connected) { throw 'Not connected.' }

    $path = [uri]::UnescapeDataString($Uri) -replace '^https://graph\.microsoft\.com/', ''
    $query = ''
    if ($path.Contains('?')) {
        $query = $path.Substring($path.IndexOf('?') + 1)
        $path = $path.Substring(0, $path.IndexOf('?'))
    }

    if ($path -eq 'v1.0/organization') {
        if (Test-FakeGraphFailure -Name 'organization') { throw 'Fake organization failure.' }
        return [pscustomobject]@{ value = @(Get-FakeGraphData -Name 'organization') }
    }
    if ($path -eq 'v1.0/subscribedSkus') {
        if (Test-FakeGraphFailure -Name 'subscribedSkus') { throw 'Fake subscribedSkus failure.' }
        return [pscustomobject]@{ value = @(Get-FakeGraphData -Name 'subscribedSkus') }
    }
    if (($path -eq 'v1.0/users') -and ($query -match "userType eq 'Guest'")) {
        if (Test-FakeGraphFailure -Name 'guests') { throw 'Fake guests failure.' }
        return [pscustomobject]@{ value = @(Get-FakeGraphData -Name 'users' | Where-Object { $_.userType -eq 'Guest' }) }
    }
    if ($path -eq 'v1.0/users') {
        if (Test-FakeGraphFailure -Name 'users') { throw 'Fake users failure.' }
        if ($query -notmatch 'skuId eq ([0-9a-fA-F-]{36})') { throw 'The fake expects a skuId filter.' }
        $skuId = $Matches[1]
        $skip = 0
        if ($query -match '(?:^|&)fakeSkip=(\d+)') { $skip = [int]$Matches[1] }
        $all = @(Get-FakeGraphData -Name 'users' | Where-Object { @($_.assignedLicenses | ForEach-Object { $_.skuId }) -contains $skuId })
        $page = @($all | Select-Object -Skip $skip -First $script:PageSize)
        $response = [ordered]@{ value = $page }
        if (($skip + $script:PageSize) -lt $all.Count) {
            $base = $Uri -replace '&fakeSkip=\d+', ''
            if (-not $base.StartsWith('https://')) { $base = 'https://graph.microsoft.com/' + $base }
            $response['@odata.nextLink'] = '{0}&fakeSkip={1}' -f $base, ($skip + $script:PageSize)
        }
        return [pscustomobject]$response
    }
    if ($path -eq 'v1.0/groups') {
        if (Test-FakeGraphFailure -Name 'unifiedGroups') { throw 'Fake unified groups failure.' }
        if ($query -notmatch "groupTypes/any\(c:c eq 'Unified'\)") { throw 'The fake expects the Unified group filter.' }
        $unified = @(Get-FakeGraphData -Name 'groups' | Where-Object { @($_.groupTypes) -contains 'Unified' } | ForEach-Object {
                [pscustomobject]@{ id = $_.id; displayName = $_.displayName; visibility = $_.visibility; createdDateTime = $_.createdDateTime }
            })
        return [pscustomobject]@{ value = $unified }
    }
    if ($path -match '^v1\.0/groups/([0-9a-fA-F-]{36})/(owners|members)$') {
        $groupId = $Matches[1]
        $relation = $Matches[2]
        if (Test-FakeGraphFailure -Name ('group' + $relation + ':' + $groupId)) { throw ('Fake {0} failure for {1}.' -f $relation, $groupId) }
        $group = @(Get-FakeGraphData -Name 'groups' | Where-Object { $_.id -eq $groupId }) | Select-Object -First 1
        if ($null -eq $group) { throw ('Resource {0} does not exist.' -f $groupId) }
        $ids = @($group.fakeOwners)
        if ($relation -eq 'members') { $ids = @($group.fakeMembers) }
        $people = @(Get-FakeGraphData -Name 'users' | Where-Object { $ids -contains $_.id } | ForEach-Object {
                [pscustomobject]@{ '@odata.type' = '#microsoft.graph.user'; id = $_.id; userPrincipalName = $_.userPrincipalName; userType = $_.userType }
            })
        return [pscustomobject]@{ value = $people }
    }
    if ($path -match '^v1\.0/groups/([0-9a-fA-F-]{36})$') {
        if (Test-FakeGraphFailure -Name 'groups') { throw 'Fake groups failure.' }
        $groupId = $Matches[1]
        $group = @(Get-FakeGraphData -Name 'groups' | Where-Object { $_.id -eq $groupId }) | Select-Object -First 1
        if ($null -eq $group) { throw ('Resource {0} does not exist or one of its queried reference-property objects are not present.' -f $groupId) }
        $copy = [ordered]@{}
        foreach ($property in $group.PSObject.Properties) {
            if ($property.Name -notlike 'fake*') { $copy[$property.Name] = $property.Value }
        }
        return [pscustomobject]$copy
    }
    throw ('The fake has no response for {0}' -f $Uri)
}

Export-ModuleMember -Function 'Connect-MgGraph', 'Disconnect-MgGraph', 'Get-MgContext', 'Invoke-MgGraphRequest'
