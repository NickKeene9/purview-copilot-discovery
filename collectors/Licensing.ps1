#Requires -Version 5.1
<#
.SYNOPSIS
    Licensing collector: subscribed SKUs, service plans, Copilot and Purview Suite holders,
    Entra ID P1/P2, the dynamic group rule, and tenant details, read from Microsoft Graph.

.DESCRIPTION
    Read-only. Signs in to Microsoft Graph with read scopes only and sends GET requests only.
    The orchestrator runs this script in its own powershell.exe process.

    Writes to <OutputPath>\raw\Licensing\:
      Organization_Full.json, SubscribedSkus_Full.json, LicenseHolders_Full.json  (raw Graph objects)
      TenantInfo.csv, Licenses.csv, ServicePlans.csv, Capabilities.csv, EntraP1.csv,
      DynamicGroupRule.txt, LicenseGroups.csv, PurviewSuiteUsers.csv, CopilotUsers.csv,
      GroupOwners.csv (Microsoft 365 groups with owner, member, and guest counts),
      Guests.csv (guest users and whether they hold a license)

    Writes <OutputPath>\status\Licensing.json and appends to
    <OutputPath>\logs\Licensing.transcript.txt.

.PARAMETER OutputPath
    Run folder.
.PARAMETER TenantName
    Tenant prefix before .onmicrosoft.com.
.PARAMETER AdminUpn
    UPN of the signing-in admin. Connect-MgGraph has no parameter that preselects the
    account, so the collector checks the signed-in account against it after sign-in.
.PARAMETER BrowserAuth
    Accepted for the collector contract. Graph sign-in does not change with it.
.EXAMPLE
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\collectors\Licensing.ps1 -OutputPath C:\Runs\contoso_20260101-0900 -TenantName contoso -AdminUpn admin@contoso.com
#>
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Parameters are read inside data point script blocks, which the analyzer does not follow.')]
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$OutputPath,
    [Parameter(Mandatory = $true)][string]$TenantName,
    [Parameter(Mandatory = $true)][string]$AdminUpn,
    [switch]$BrowserAuth
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

$sectionName = 'Licensing'
$repoRoot = Split-Path -Path $PSScriptRoot -Parent
Import-Module -Name (Join-Path -Path $repoRoot -ChildPath 'lib/Common.psm1') -Force
Import-Module -Name (Join-Path -Path $repoRoot -ChildPath 'lib/Licensing.psm1') -Force

$OutputPath = Get-FullPath -Path $OutputPath
$rawFolder = Join-Path -Path (Join-Path -Path $OutputPath -ChildPath 'raw') -ChildPath $sectionName
if (-not (Test-Path -LiteralPath $rawFolder)) { New-Item -Path $rawFolder -ItemType Directory -Force | Out-Null }
$logFolder = Join-Path -Path $OutputPath -ChildPath 'logs'
if (-not (Test-Path -LiteralPath $logFolder)) { New-Item -Path $logFolder -ItemType Directory -Force | Out-Null }
$transcript = Join-Path -Path $logFolder -ChildPath ($sectionName + '.transcript.txt')
Start-Transcript -Path $transcript -Append | Out-Null

# Read-only delegated scopes. CLAUDE.md lists exactly these four.
$graphScopes = @('Organization.Read.All', 'User.Read.All', 'Group.Read.All', 'Directory.Read.All')
$tenantDomain = '{0}.onmicrosoft.com' -f $TenantName

Write-Section -Title 'Licensing (Microsoft Graph)'
$status = New-SectionStatus -Section $sectionName -OutputPath $OutputPath
$forcedResult = $null
$connected = $false

function Test-DataPointSucceeded {
    <#
    .SYNOPSIS
        True when the named data point in the section status succeeded.
    .PARAMETER Name
        Data point name.
    .EXAMPLE
        Test-DataPointSucceeded -Name 'Subscribed SKUs (raw)'
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)][string]$Name
    )
    $entry = @($status.DataPoints | Where-Object { $_.Name -eq $Name }) | Select-Object -Last 1
    return (($null -ne $entry) -and ($entry.Result -eq 'Success'))
}

try {
    Import-Module -Name 'Microsoft.Graph.Authentication' -MinimumVersion '2.0.0'

    if ($BrowserAuth) {
        Write-Step -Message 'BrowserAuth was set. It applies to Exchange, IPPS and SharePoint; Graph sign-in is unchanged.' -Level Detail
    }
    Write-Step -Message ('Signing in to Microsoft Graph as {0} (tenant {1}) with read-only scopes: {2}' -f $AdminUpn, $tenantDomain, ($graphScopes -join ', '))
    Write-Warn -Message 'If a consent prompt appears, do NOT check "Consent on behalf of your organization". Accept for yourself only, so no tenant-wide grant is left behind in the client tenant.'

    # -ContextScope Process keeps the Graph token in this process only, so it is not cached on this machine after the run.
    # VERIFY: -ContextScope Process with WAM sign-in on Microsoft.Graph.Authentication 2.x.
    Connect-MgGraph -Scopes $graphScopes -TenantId $tenantDomain -ContextScope Process -NoWelcome
    $connected = $true

    $context = Get-MgContext
    $account = [string](Get-PropertyValue -InputObject $context -Name 'Account')
    if ($account -and ($account -ne $AdminUpn)) {
        Write-Warn -Message ('Signed in to Graph as {0}, not {1}. The data is still read-only; check this is the account you meant to use.' -f $account, $AdminUpn)
    }
    else {
        Write-Step -Message ('Signed in to Graph as {0}' -f $account) -Level Ok
    }

    # Raw objects first. Every flattened file below is built from these.
    $organization = Invoke-DataPoint -Name 'Organization (raw)' -OutFile (Join-Path -Path $rawFolder -ChildPath 'Organization_Full.json') -Status $status -PassThru -ScriptBlock {
        Get-GraphCollection -Uri 'v1.0/organization'
    }
    $skus = Invoke-DataPoint -Name 'Subscribed SKUs (raw)' -OutFile (Join-Path -Path $rawFolder -ChildPath 'SubscribedSkus_Full.json') -Status $status -PassThru -ScriptBlock {
        Get-GraphCollection -Uri 'v1.0/subscribedSkus'
    }
    $organizationOk = Test-DataPointSucceeded -Name 'Organization (raw)'
    $skusOk = Test-DataPointSucceeded -Name 'Subscribed SKUs (raw)'

    Invoke-DataPoint -Name 'Tenant info' -OutFile (Join-Path -Path $rawFolder -ChildPath 'TenantInfo.csv') -Status $status -ScriptBlock {
        if (-not $organizationOk) { throw 'The organization object was not collected, so this file cannot be built.' }
        ConvertTo-TenantInfoRow -Organization @($organization)
    }

    $index = $null
    if ($skusOk) { $index = Get-SkuIndex -Skus @($skus) }

    Invoke-DataPoint -Name 'Licenses' -OutFile (Join-Path -Path $rawFolder -ChildPath 'Licenses.csv') -Status $status -ScriptBlock {
        ConvertTo-LicenseRow -Index $index
    }
    Invoke-DataPoint -Name 'Service plans' -OutFile (Join-Path -Path $rawFolder -ChildPath 'ServicePlans.csv') -Status $status -ScriptBlock {
        ConvertTo-ServicePlanRow -Index $index
    }
    Invoke-DataPoint -Name 'Capabilities' -OutFile (Join-Path -Path $rawFolder -ChildPath 'Capabilities.csv') -Status $status -ScriptBlock {
        ConvertTo-CapabilityRow -Index $index
    }
    Invoke-DataPoint -Name 'Entra ID P1 and P2' -OutFile (Join-Path -Path $rawFolder -ChildPath 'EntraP1.csv') -Status $status -ScriptBlock {
        ConvertTo-EntraPremiumRow -Index $index
    }
    Invoke-DataPoint -Name 'Dynamic group rule' -OutFile (Join-Path -Path $rawFolder -ChildPath 'DynamicGroupRule.txt') -Status $status -ScriptBlock {
        Get-DynamicGroupRuleText -Index $index
    }

    # Users who hold a Copilot SKU, a SKU with a Copilot plan, or a SKU with MIP_S_CLP2. One query per SKU.
    $querySkuIds = @()
    if ($null -ne $index) { $querySkuIds = @(Get-LicenseQuerySkuId -Index $index) }
    $holders = Invoke-DataPoint -Name 'License holders (raw)' -OutFile (Join-Path -Path $rawFolder -ChildPath 'LicenseHolders_Full.json') -Status $status -PassThru -ScriptBlock {
        if ($null -eq $index) { throw 'Subscribed SKUs were not collected, so license holders cannot be read.' }
        $all = foreach ($skuId in $querySkuIds) {
            Get-GraphCollection -Uri (Get-UserLicenseQueryUri -SkuId $skuId)
        }
        Select-UniqueGraphObject -InputObject @($all)
    }
    $holdersOk = Test-DataPointSucceeded -Name 'License holders (raw)'

    # Names of the groups that assign those SKUs. A group that cannot be read keeps its ID.
    $groupIds = @(Get-AssignmentGroupId -Users @($holders) -SkuId $querySkuIds)
    $groupRows = Invoke-DataPoint -Name 'License assignment groups' -OutFile (Join-Path -Path $rawFolder -ChildPath 'LicenseGroups.csv') -Status $status -PassThru -ScriptBlock {
        if (-not $holdersOk) { throw 'License holders were not collected, so assignment groups cannot be read.' }
        foreach ($groupId in $groupIds) {
            $row = [ordered]@{ GroupId = $groupId; DisplayName = $null; Mail = $null; SecurityEnabled = $null; GroupTypes = $null; MembershipRule = $null; Error = $null }
            try {
                $group = Get-GraphObject -Uri ('v1.0/groups/{0}?$select=id,displayName,mail,securityEnabled,groupTypes,membershipRule' -f $groupId)
                $row.DisplayName = [string](Get-PropertyValue -InputObject $group -Name 'displayName')
                $row.Mail = [string](Get-PropertyValue -InputObject $group -Name 'mail')
                $row.SecurityEnabled = Get-PropertyValue -InputObject $group -Name 'securityEnabled'
                $row.GroupTypes = (@(Get-PropertyValue -InputObject $group -Name 'groupTypes' -Default @()) -join '; ')
                $row.MembershipRule = [string](Get-PropertyValue -InputObject $group -Name 'membershipRule')
            }
            catch {
                $row.Error = $_.Exception.Message
                Write-Warn -Message ('Could not read license group {0}: {1}' -f $groupId, $_.Exception.Message)
            }
            [pscustomobject]$row
        }
    }
    $groupNames = @{}
    foreach ($groupRow in @($groupRows)) {
        if ($groupRow.DisplayName) { $groupNames[[string]$groupRow.GroupId] = [string]$groupRow.DisplayName }
    }

    $purviewRows = Invoke-DataPoint -Name 'Purview Suite users' -OutFile (Join-Path -Path $rawFolder -ChildPath 'PurviewSuiteUsers.csv') -Status $status -PassThru `
        -Columns (Get-HolderColumn) -ScriptBlock {
        if (-not $holdersOk) { throw 'License holders were not collected, so this file cannot be built.' }
        if ($index.PurviewPlanIds.Count -eq 0) {
            Write-Step -Message 'No subscribed SKU includes the MIP_S_CLP2 plan, so there are no Purview Suite users.' -Level Detail
        }
        ConvertTo-PlanHolderRow -Users @($holders) -Index $index -PlanId $index.PurviewPlanIds -GroupName $groupNames
    }
    $purviewOk = Test-DataPointSucceeded -Name 'Purview Suite users'

    Invoke-DataPoint -Name 'Copilot users' -OutFile (Join-Path -Path $rawFolder -ChildPath 'CopilotUsers.csv') -Status $status `
        -Columns (Get-HolderColumn -WithPurviewSuite) -ScriptBlock {
        if (-not $holdersOk) { throw 'License holders were not collected, so this file cannot be built.' }
        if (-not $purviewOk) { throw 'Purview Suite users were not built, so HasPurviewSuite cannot be set.' }
        $purviewIds = [string[]]@($purviewRows | ForEach-Object { $_.UserId })
        ConvertTo-PlanHolderRow -Users @($holders) -Index $index -SkuId $index.CopilotSkuIds -PlanId $index.CopilotPlanIds -GroupName $groupNames -PurviewHolderId $purviewIds
    }

    # Microsoft 365 groups, for the join with SharePoint group sites (raw\Joined\Sites.csv).
    # A group whose owners or members cannot be read keeps its row, with the error.
    Invoke-DataPoint -Name 'Group owners' -OutFile (Join-Path -Path $rawFolder -ChildPath 'GroupOwners.csv') -Status $status -ScriptBlock {
        $groups = @(Get-GraphCollection -Uri (Get-UnifiedGroupQueryUri))
        foreach ($group in $groups) {
            $groupId = [string](Get-PropertyValue -InputObject $group -Name 'id')
            $owners = $null
            $members = $null
            $errors = New-Object System.Collections.Generic.List[string]
            try { $owners = @(Get-GraphCollection -Uri (Get-GroupRelationQueryUri -GroupId $groupId -Relation owners)) }
            catch { $errors.Add(('owners: {0}' -f $_.Exception.Message)) }
            try { $members = @(Get-GraphCollection -Uri (Get-GroupRelationQueryUri -GroupId $groupId -Relation members)) }
            catch { $errors.Add(('members: {0}' -f $_.Exception.Message)) }
            if ($errors.Count -gt 0) { Write-Warn -Message ('Could not fully read group {0}: {1}' -f $groupId, ($errors -join '; ')) }
            ConvertTo-GroupOwnerRow -Group $group -Owners $owners -Members $members -ErrorText ($errors -join '; ')
        }
    }

    Invoke-DataPoint -Name 'Guests' -OutFile (Join-Path -Path $rawFolder -ChildPath 'Guests.csv') -Status $status -ScriptBlock {
        ConvertTo-GuestRow -Users @(Get-GraphCollection -Uri (Get-GuestQueryUri)) -Index $index
    }
}
catch {
    $forcedResult = 'Failed'
    $status.Error = $_.Exception.Message
    Write-Warn -Message ('Licensing collector stopped: {0}' -f $_.Exception.Message)
    Write-RerunHint -Section $sectionName -RunFolder $OutputPath -Reason $_.Exception.Message -TenantName $TenantName -AdminUpn $AdminUpn
}
finally {
    if ($connected) {
        try {
            Disconnect-MgGraph | Out-Null
            Write-Step -Message 'Disconnected from Microsoft Graph.' -Level Detail
        }
        catch {
            Write-Warn -Message ('Disconnect-MgGraph: {0}' -f $_.Exception.Message)
        }
    }
    if ($forcedResult) {
        Write-SectionStatus -Status $status -Final -Result $forcedResult
    }
    else {
        # The orchestrator prints the rerun hint for a Partial or Failed result.
        Write-SectionStatus -Status $status -Final
    }
    Stop-Transcript | Out-Null
}
