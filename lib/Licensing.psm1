#Requires -Version 5.1
<#
.SYNOPSIS
    Graph reads and data shaping for the Licensing collector.

.DESCRIPTION
    Get-GraphCollection and Get-GraphObject are the only functions here that call a
    tenant, and they only send GET requests through Invoke-MgGraphRequest. Every other
    function turns the raw Graph v1.0 objects into the rows the CSV files need, so it
    can be tested with the contoso fixtures and no connection.

    Property names follow the Graph v1.0 REST shape (subscribedSku, organization, user),
    which Invoke-MgGraphRequest -OutputType PSObject returns as is.

    Requires lib\Common.psm1.
#>

Set-StrictMode -Version 2.0

# The Purview Suite plans (MIP_S_CLP2 in the shipped map) come from the CopilotDlp entry in
# rules\license-map.json, so LIC-003, LIC-004, and the dynamic group rule follow the map.
$script:SuiteCapability = 'CopilotDlp'
$script:EntraPlanNames = @('AAD_PREMIUM', 'AAD_PREMIUM_P2')
# VERIFY: the Copilot match list. A SKU matches on SkuPartNumber, a user matches on an enabled
# service plan whose name matches. Check Licenses.csv (IsCopilotSku, HasCopilotPlan) and
# ServicePlans.csv (IsCopilotPlan) on the first run: a non-Copilot SKU that carries a plan with
# COPILOT in its name (for example a chat plan) would make all of its users count as Copilot users.
$script:CopilotSkuPatterns = @('*COPILOT*')
$script:CopilotPlanPatterns = @('*COPILOT*')
$script:UserSelect = 'id,userPrincipalName,displayName,accountEnabled,userType,assignedLicenses,assignedPlans,licenseAssignmentStates'


#region Graph reads

function Get-GraphPageValue {
    <#
    .SYNOPSIS
        Returns the items of one Graph response: the 'value' list, or the object itself.
    .PARAMETER Response
        One Invoke-MgGraphRequest response (PSObject or dictionary).
    .EXAMPLE
        Get-GraphPageValue -Response $response
    #>
    [CmdletBinding()]
    param(
        [AllowNull()][object]$Response
    )
    if ($null -eq $Response) { return }
    $hasValue = $false
    $value = $null
    if ($Response -is [System.Collections.IDictionary]) {
        if ($Response.Contains('value')) { $hasValue = $true; $value = $Response['value'] }
    }
    elseif ($Response.PSObject.Properties['value']) {
        $hasValue = $true
        $value = $Response.value
    }
    if (-not $hasValue) { return $Response }
    foreach ($item in @($value)) {
        if ($null -ne $item) { $item }
    }
}

function Get-GraphNextLink {
    <#
    .SYNOPSIS
        Returns the @odata.nextLink of one Graph response, or null.
    .PARAMETER Response
        One Invoke-MgGraphRequest response.
    .EXAMPLE
        Get-GraphNextLink -Response $response
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowNull()][object]$Response
    )
    if ($null -eq $Response) { return $null }
    $name = '@odata.nextLink'
    if ($Response -is [System.Collections.IDictionary]) {
        if ($Response.Contains($name)) { return [string]$Response[$name] }
        return $null
    }
    $property = $Response.PSObject.Properties[$name]
    if ($property -and $property.Value) { return [string]$property.Value }
    return $null
}

function Get-GraphCollection {
    <#
    .SYNOPSIS
        Reads every page of a Graph collection with GET requests.
    .PARAMETER Uri
        Relative (v1.0/...) or absolute Graph URI.
    .PARAMETER MaxPages
        Safety stop. Default 5000.
    .EXAMPLE
        Get-GraphCollection -Uri 'v1.0/subscribedSkus'
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Uri,
        [ValidateRange(1, 100000)][int]$MaxPages = 5000
    )
    $next = $Uri
    $page = 0
    while ($next) {
        $page++
        if ($page -gt $MaxPages) { throw ('Stopped after {0} pages of {1}.' -f $MaxPages, $Uri) }
        $response = Invoke-MgGraphRequest -Method GET -Uri $next -OutputType PSObject
        Get-GraphPageValue -Response $response
        $next = Get-GraphNextLink -Response $response
    }
}

function Get-GraphObject {
    <#
    .SYNOPSIS
        Reads one Graph object with a GET request.
    .PARAMETER Uri
        Relative (v1.0/...) or absolute Graph URI.
    .EXAMPLE
        Get-GraphObject -Uri 'v1.0/groups/<id>?$select=id,displayName'
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Uri
    )
    Invoke-MgGraphRequest -Method GET -Uri $Uri -OutputType PSObject
}

function Get-UserLicenseQueryUri {
    <#
    .SYNOPSIS
        Builds the users query for one SKU: users who hold it, with license and plan details.
    .PARAMETER SkuId
        SKU GUID.
    .EXAMPLE
        Get-UserLicenseQueryUri -SkuId $skuId
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][string]$SkuId
    )
    # VERIFY: assignedLicenses/any() filtering on users works without advanced query headers.
    $filter = [uri]::EscapeDataString(('assignedLicenses/any(x:x/skuId eq {0})' -f $SkuId))
    'v1.0/users?$filter={0}&$select={1}&$top=999' -f $filter, $script:UserSelect
}

#endregion

#region Helpers

function ConvertTo-IdKey {
    <#
    .SYNOPSIS
        Normalizes a GUID for lookups: string, no braces, lower case.
    .PARAMETER Id
        GUID as a string or [guid].
    .EXAMPLE
        ConvertTo-IdKey -Id $sku.skuId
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

function Test-NamePattern {
    <#
    .SYNOPSIS
        True when a name matches any of the wildcard patterns.
    .PARAMETER Name
        Name to test.
    .PARAMETER Pattern
        Wildcard patterns.
    .EXAMPLE
        Test-NamePattern -Name 'Microsoft_365_Copilot' -Pattern '*COPILOT*'
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [AllowNull()][AllowEmptyString()][string]$Name,
        [string[]]$Pattern
    )
    if (-not $Name) { return $false }
    foreach ($item in $Pattern) {
        if ($Name -like $item) { return $true }
    }
    return $false
}

function Select-UniqueGraphObject {
    <#
    .SYNOPSIS
        Removes duplicate Graph objects by id, keeping the first.
    .PARAMETER InputObject
        Graph objects.
    .EXAMPLE
        Select-UniqueGraphObject -InputObject $users
    #>
    [CmdletBinding()]
    param(
        [AllowNull()][AllowEmptyCollection()][object[]]$InputObject
    )
    $seen = @{}
    foreach ($item in @($InputObject | Where-Object { $null -ne $_ })) {
        $key = ConvertTo-IdKey -Id (Get-PropertyValue -InputObject $item -Name 'id')
        if (-not $key) { $item; continue }
        if ($seen.ContainsKey($key)) { continue }
        $seen[$key] = $true
        $item
    }
}

function Get-HolderColumn {
    <#
    .SYNOPSIS
        Returns the column list for CopilotUsers.csv and PurviewSuiteUsers.csv.
    .PARAMETER WithPurviewSuite
        Add the HasPurviewSuite column (CopilotUsers.csv).
    .EXAMPLE
        Get-HolderColumn -WithPurviewSuite
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [switch]$WithPurviewSuite
    )
    if ($WithPurviewSuite) { return [string[]](Get-OutputColumn -Section 'Licensing' -File 'CopilotUsers.csv') }
    [string[]](Get-OutputColumn -Section 'Licensing' -File 'PurviewSuiteUsers.csv')
}

#endregion

#region SKU index

function Get-SkuIndex {
    <#
    .SYNOPSIS
        Indexes subscribed SKUs and their service plans for the other functions.
    .DESCRIPTION
        Finds the Copilot SKUs and plans (see the match list at the top of this module), the
        MIP_S_CLP2 (Purview Suite) plan ID and the SKUs that carry it, and the SKUs that carry
        AAD_PREMIUM (Entra ID P1) and AAD_PREMIUM_P2. Plan IDs come from the tenant's own
        SKUs. None are hardcoded.
    .PARAMETER Skus
        subscribedSku objects.
    .PARAMETER CopilotSkuPattern
        Wildcards for Copilot SKU part numbers.
    .PARAMETER CopilotPlanPattern
        Wildcards for Copilot service plan names.
    .PARAMETER SuitePlanName
        Purview Suite service plan names. Default: the CopilotDlp plans in rules\license-map.json.
    .EXAMPLE
        $index = Get-SkuIndex -Skus $skus
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]]$Skus,
        [string[]]$CopilotSkuPattern = $script:CopilotSkuPatterns,
        [string[]]$CopilotPlanPattern = $script:CopilotPlanPatterns,
        [string[]]$SuitePlanName = (Get-LicenseCapabilityPlan -Capability $script:SuiteCapability)
    )
    $bySkuId = @{}
    $order = New-Object System.Collections.Generic.List[string]
    $planNameById = @{}
    $copilotSkuIds = New-Object System.Collections.Generic.List[string]
    $copilotPlanIds = New-Object System.Collections.Generic.List[string]
    $purviewPlanIds = New-Object System.Collections.Generic.List[string]
    $purviewSkuIds = New-Object System.Collections.Generic.List[string]
    $entraSkus = @{}
    foreach ($name in $script:EntraPlanNames) { $entraSkus[$name] = New-Object System.Collections.Generic.List[string] }

    foreach ($sku in @($Skus | Where-Object { $null -ne $_ })) {
        $skuId = ConvertTo-IdKey -Id (Get-PropertyValue -InputObject $sku -Name 'skuId')
        if (-not $skuId) { continue }
        $partNumber = [string](Get-PropertyValue -InputObject $sku -Name 'skuPartNumber')
        $plans = @(Get-PropertyValue -InputObject $sku -Name 'servicePlans' -Default @())
        $planIds = @{}
        $hasCopilotPlan = $false
        foreach ($plan in $plans) {
            $planId = ConvertTo-IdKey -Id (Get-PropertyValue -InputObject $plan -Name 'servicePlanId')
            if (-not $planId) { continue }
            $planName = [string](Get-PropertyValue -InputObject $plan -Name 'servicePlanName')
            $planIds[$planId] = $planName
            $planNameById[$planId] = $planName
            if (Test-NamePattern -Name $planName -Pattern $CopilotPlanPattern) {
                $hasCopilotPlan = $true
                if (-not $copilotPlanIds.Contains($planId)) { $copilotPlanIds.Add($planId) }
            }
            if ($SuitePlanName -contains $planName) {
                if (-not $purviewPlanIds.Contains($planId)) { $purviewPlanIds.Add($planId) }
                if (-not $purviewSkuIds.Contains($skuId)) { $purviewSkuIds.Add($skuId) }
            }
            if ($entraSkus.ContainsKey($planName) -and -not $entraSkus[$planName].Contains($skuId)) {
                $entraSkus[$planName].Add($skuId)
            }
        }
        $isCopilotSku = Test-NamePattern -Name $partNumber -Pattern $CopilotSkuPattern
        if ($isCopilotSku -and -not $copilotSkuIds.Contains($skuId)) { $copilotSkuIds.Add($skuId) }

        $bySkuId[$skuId] = [pscustomobject]@{
            SkuId            = $skuId
            SkuPartNumber    = $partNumber
            CapabilityStatus = [string](Get-PropertyValue -InputObject $sku -Name 'capabilityStatus')
            ConsumedUnits    = [int](Get-PropertyValue -InputObject $sku -Name 'consumedUnits' -Default 0)
            PrepaidEnabled   = [int](Get-PropertyValue -InputObject $sku -Name 'prepaidUnits.enabled' -Default 0)
            PrepaidSuspended = [int](Get-PropertyValue -InputObject $sku -Name 'prepaidUnits.suspended' -Default 0)
            PrepaidWarning   = [int](Get-PropertyValue -InputObject $sku -Name 'prepaidUnits.warning' -Default 0)
            PrepaidLockedOut = [int](Get-PropertyValue -InputObject $sku -Name 'prepaidUnits.lockedOut' -Default 0)
            AppliesTo        = [string](Get-PropertyValue -InputObject $sku -Name 'appliesTo')
            PlanIds          = $planIds
            Plans            = $plans
            IsCopilotSku     = $isCopilotSku
            HasCopilotPlan   = $hasCopilotPlan
        }
        if (-not $order.Contains($skuId)) { $order.Add($skuId) }
    }

    [pscustomobject]@{
        SkuIds         = $order.ToArray()
        BySkuId        = $bySkuId
        PlanNameById   = $planNameById
        CopilotSkuIds  = $copilotSkuIds.ToArray()
        CopilotPlanIds = $copilotPlanIds.ToArray()
        PurviewPlanIds = $purviewPlanIds.ToArray()
        PurviewSkuIds  = $purviewSkuIds.ToArray()
        SuitePlanNames = [string[]]@($SuitePlanName)
        EntraSkus      = $entraSkus
    }
}

function Get-SkuPartNumber {
    <#
    .SYNOPSIS
        Returns sorted SKU part numbers for a list of SKU IDs.
    .PARAMETER Index
        Output of Get-SkuIndex.
    .PARAMETER SkuId
        SKU IDs.
    .EXAMPLE
        Get-SkuPartNumber -Index $index -SkuId $index.PurviewSkuIds
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory = $true)]$Index,
        [AllowNull()][AllowEmptyCollection()][string[]]$SkuId
    )
    $names = @(foreach ($id in @($SkuId)) {
            $key = ConvertTo-IdKey -Id $id
            if ($key -and $Index.BySkuId.ContainsKey($key)) { $Index.BySkuId[$key].SkuPartNumber } elseif ($key) { $key }
        })
    [string[]]@($names | Sort-Object -Unique)
}

function Get-LicenseQuerySkuId {
    <#
    .SYNOPSIS
        Returns the SKUs whose holders the collector reads: Copilot SKUs, SKUs with a Copilot
        plan, and SKUs with the MIP_S_CLP2 plan.
    .PARAMETER Index
        Output of Get-SkuIndex.
    .EXAMPLE
        Get-LicenseQuerySkuId -Index $index
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory = $true)]$Index
    )
    $ids = New-Object System.Collections.Generic.List[string]
    foreach ($skuId in $Index.SkuIds) {
        $sku = $Index.BySkuId[$skuId]
        $wanted = $sku.IsCopilotSku -or $sku.HasCopilotPlan -or ($Index.PurviewSkuIds -contains $skuId)
        if ($wanted -and -not $ids.Contains($skuId)) { $ids.Add($skuId) }
    }
    [string[]]$ids.ToArray()
}

#endregion

#region Rows

function ConvertTo-LicenseRow {
    <#
    .SYNOPSIS
        Builds Licenses.csv rows: one per subscribed SKU.
    .PARAMETER Index
        Output of Get-SkuIndex.
    .EXAMPLE
        ConvertTo-LicenseRow -Index $index
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()]$Index
    )
    if ($null -eq $Index) { throw 'Subscribed SKUs were not collected, so this file cannot be built.' }
    $rows = foreach ($skuId in $Index.SkuIds) {
        $sku = $Index.BySkuId[$skuId]
        $planNames = @($sku.PlanIds.Values)
        [pscustomobject][ordered]@{
            SkuPartNumber       = $sku.SkuPartNumber
            SkuId               = $sku.SkuId
            CapabilityStatus    = $sku.CapabilityStatus
            ConsumedUnits       = $sku.ConsumedUnits
            PrepaidEnabled      = $sku.PrepaidEnabled
            PrepaidSuspended    = $sku.PrepaidSuspended
            PrepaidWarning      = $sku.PrepaidWarning
            PrepaidLockedOut    = $sku.PrepaidLockedOut
            AppliesTo           = $sku.AppliesTo
            ServicePlanCount    = $planNames.Count
            IsCopilotSku        = $sku.IsCopilotSku
            HasCopilotPlan      = $sku.HasCopilotPlan
            HasPurviewSuitePlan = (@($planNames | Where-Object { $Index.SuitePlanNames -contains $_ }).Count -gt 0)
            HasEntraP1Plan      = ($planNames -contains 'AAD_PREMIUM')
            HasEntraP2Plan      = ($planNames -contains 'AAD_PREMIUM_P2')
        }
    }
    $rows | Sort-Object -Property SkuPartNumber, SkuId
}

function ConvertTo-ServicePlanRow {
    <#
    .SYNOPSIS
        Builds ServicePlans.csv rows: one per service plan in every SKU.
    .PARAMETER Index
        Output of Get-SkuIndex.
    .EXAMPLE
        ConvertTo-ServicePlanRow -Index $index
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()]$Index
    )
    if ($null -eq $Index) { throw 'Subscribed SKUs were not collected, so this file cannot be built.' }
    $rows = foreach ($skuId in $Index.SkuIds) {
        $sku = $Index.BySkuId[$skuId]
        foreach ($plan in $sku.Plans) {
            $planId = ConvertTo-IdKey -Id (Get-PropertyValue -InputObject $plan -Name 'servicePlanId')
            if (-not $planId) { continue }
            [pscustomobject][ordered]@{
                SkuPartNumber      = $sku.SkuPartNumber
                SkuId              = $sku.SkuId
                ServicePlanName    = [string](Get-PropertyValue -InputObject $plan -Name 'servicePlanName')
                ServicePlanId      = $planId
                ProvisioningStatus = [string](Get-PropertyValue -InputObject $plan -Name 'provisioningStatus')
                AppliesTo          = [string](Get-PropertyValue -InputObject $plan -Name 'appliesTo')
                IsCopilotPlan      = ($Index.CopilotPlanIds -contains $planId)
                IsPurviewSuitePlan = ($Index.PurviewPlanIds -contains $planId)
            }
        }
    }
    $rows | Sort-Object -Property SkuPartNumber, ServicePlanName, ServicePlanId
}

function ConvertTo-EntraPremiumRow {
    <#
    .SYNOPSIS
        Builds EntraP1.csv rows: whether AAD_PREMIUM (P1) and AAD_PREMIUM_P2 exist, and seat counts.
    .DESCRIPTION
        A plan is present when an enabled (or warning) SKU carries it. Seat counts add up
        every SKU that carries the plan, so a user with two such SKUs is counted twice.
    .PARAMETER Index
        Output of Get-SkuIndex.
    .EXAMPLE
        ConvertTo-EntraPremiumRow -Index $index
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()]$Index
    )
    if ($null -eq $Index) { throw 'Subscribed SKUs were not collected, so this file cannot be built.' }
    foreach ($planName in $script:EntraPlanNames) {
        $skuIds = @($Index.EntraSkus[$planName])
        $active = @($skuIds | Where-Object { @('Enabled', 'Warning') -contains $Index.BySkuId[$_].CapabilityStatus })
        $enabledSeats = 0
        $consumedSeats = 0
        foreach ($id in $active) {
            $enabledSeats += $Index.BySkuId[$id].PrepaidEnabled
            $consumedSeats += $Index.BySkuId[$id].ConsumedUnits
        }
        [pscustomobject][ordered]@{
            Plan          = $planName
            Present       = ($active.Count -gt 0)
            Skus          = ((Get-SkuPartNumber -Index $Index -SkuId $active) -join '; ')
            EnabledSeats  = $enabledSeats
            ConsumedSeats = $consumedSeats
        }
    }
}

function ConvertTo-TenantInfoRow {
    <#
    .SYNOPSIS
        Builds TenantInfo.csv: tenant ID, display name, default, initial, and verified domains.
    .PARAMETER Organization
        organization objects (the first one is used).
    .EXAMPLE
        ConvertTo-TenantInfoRow -Organization $organization
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()][AllowEmptyCollection()][object[]]$Organization
    )
    $org = @($Organization | Where-Object { $null -ne $_ }) | Select-Object -First 1
    if ($null -eq $org) { throw 'The organization object was not collected, so this file cannot be built.' }
    $domains = @(Get-PropertyValue -InputObject $org -Name 'verifiedDomains' -Default @())
    $default = @($domains | Where-Object { (Get-PropertyValue -InputObject $_ -Name 'isDefault') -eq $true } | ForEach-Object { Get-PropertyValue -InputObject $_ -Name 'name' })
    $initial = @($domains | Where-Object { (Get-PropertyValue -InputObject $_ -Name 'isInitial') -eq $true } | ForEach-Object { Get-PropertyValue -InputObject $_ -Name 'name' })
    $all = @($domains | ForEach-Object { [string](Get-PropertyValue -InputObject $_ -Name 'name') } | Where-Object { $_ } | Sort-Object)
    [pscustomobject][ordered]@{
        TenantId        = ConvertTo-IdKey -Id (Get-PropertyValue -InputObject $org -Name 'id')
        DisplayName     = [string](Get-PropertyValue -InputObject $org -Name 'displayName')
        DefaultDomain   = ($default -join '; ')
        InitialDomain   = ($initial -join '; ')
        VerifiedDomains = ($all -join '; ')
    }
}

function Get-AssignmentGroupId {
    <#
    .SYNOPSIS
        Returns the IDs of groups that assign any of the given SKUs to the given users.
    .PARAMETER Users
        user objects with licenseAssignmentStates.
    .PARAMETER SkuId
        SKU IDs to consider.
    .EXAMPLE
        Get-AssignmentGroupId -Users $users -SkuId (Get-LicenseQuerySkuId -Index $index)
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [AllowNull()][AllowEmptyCollection()][object[]]$Users,
        [AllowNull()][AllowEmptyCollection()][string[]]$SkuId
    )
    $wanted = @($SkuId | ForEach-Object { ConvertTo-IdKey -Id $_ })
    $ids = @(foreach ($user in @($Users | Where-Object { $null -ne $_ })) {
            foreach ($state in @(Get-PropertyValue -InputObject $user -Name 'licenseAssignmentStates' -Default @())) {
                $stateSku = ConvertTo-IdKey -Id (Get-PropertyValue -InputObject $state -Name 'skuId')
                $group = ConvertTo-IdKey -Id (Get-PropertyValue -InputObject $state -Name 'assignedByGroup')
                if ($group -and ($wanted -contains $stateSku)) { $group }
            }
        })
    [string[]]@($ids | Sort-Object -Unique)
}

function ConvertTo-PlanHolderRow {
    <#
    .SYNOPSIS
        Builds CopilotUsers.csv or PurviewSuiteUsers.csv rows.
    .DESCRIPTION
        A user is a holder when they are assigned one of -SkuId, or have one of -PlanId with
        capabilityStatus Enabled in assignedPlans. MatchedSkus lists the SKUs that grant the match. The assignment source comes from
        licenseAssignmentStates for the SKUs that grant the match: 'Direct' when assignedByGroup
        is empty, otherwise 'Group: <name>'. A SKU whose state lists the matched plan in
        disabledPlans does not count as a source.
    .PARAMETER Users
        user objects.
    .PARAMETER Index
        Output of Get-SkuIndex.
    .PARAMETER SkuId
        SKU IDs that make a user a holder.
    .PARAMETER PlanId
        Service plan IDs that make a user a holder when enabled.
    .PARAMETER GroupName
        Map of group ID to display name.
    .PARAMETER PurviewHolderId
        User IDs that hold Purview Suite. When given, adds the HasPurviewSuite column.
    .EXAMPLE
        ConvertTo-PlanHolderRow -Users $users -Index $index -PlanId $index.PurviewPlanIds -GroupName $groups
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()][AllowEmptyCollection()][object[]]$Users,
        [AllowNull()]$Index,
        [AllowNull()][AllowEmptyCollection()][string[]]$SkuId,
        [AllowNull()][AllowEmptyCollection()][string[]]$PlanId,
        [hashtable]$GroupName = @{},
        [AllowNull()][string[]]$PurviewHolderId
    )
    if ($null -eq $Index) { throw 'Subscribed SKUs were not collected, so this file cannot be built.' }
    $skuSet = @($SkuId | ForEach-Object { ConvertTo-IdKey -Id $_ } | Where-Object { $_ })
    $planSet = @($PlanId | ForEach-Object { ConvertTo-IdKey -Id $_ } | Where-Object { $_ })
    $withPurview = $PSBoundParameters.ContainsKey('PurviewHolderId')
    $purviewSet = @($PurviewHolderId | ForEach-Object { ConvertTo-IdKey -Id $_ })

    $rows = foreach ($user in @($Users | Where-Object { $null -ne $_ })) {
        $assignedSkus = @(Get-PropertyValue -InputObject $user -Name 'assignedLicenses' -Default @() |
                ForEach-Object { ConvertTo-IdKey -Id (Get-PropertyValue -InputObject $_ -Name 'skuId') } | Where-Object { $_ })
        $enabledPlans = @(Get-PropertyValue -InputObject $user -Name 'assignedPlans' -Default @() |
                Where-Object { (Get-PropertyValue -InputObject $_ -Name 'capabilityStatus') -eq 'Enabled' } |
                ForEach-Object { ConvertTo-IdKey -Id (Get-PropertyValue -InputObject $_ -Name 'servicePlanId') } | Where-Object { $_ })

        $matchedSkus = @($assignedSkus | Where-Object { $skuSet -contains $_ } | Sort-Object -Unique)
        $matchedPlans = @($enabledPlans | Where-Object { $planSet -contains $_ } | Sort-Object -Unique)
        if (($matchedSkus.Count -eq 0) -and ($matchedPlans.Count -eq 0)) { continue }

        $direct = $false
        $groups = New-Object System.Collections.Generic.List[string]
        $stateText = New-Object System.Collections.Generic.List[string]
        $grantSkus = New-Object System.Collections.Generic.List[string]
        $states = @(Get-PropertyValue -InputObject $user -Name 'licenseAssignmentStates' -Default @())
        foreach ($state in $states) {
            $stateSku = ConvertTo-IdKey -Id (Get-PropertyValue -InputObject $state -Name 'skuId')
            if (-not $stateSku) { continue }
            $grants = $matchedSkus -contains $stateSku
            if (-not $grants -and $Index.BySkuId.ContainsKey($stateSku)) {
                $disabled = @(Get-PropertyValue -InputObject $state -Name 'disabledPlans' -Default @() | ForEach-Object { ConvertTo-IdKey -Id $_ })
                $skuPlans = $Index.BySkuId[$stateSku].PlanIds
                foreach ($planKey in $matchedPlans) {
                    if ($skuPlans.ContainsKey($planKey) -and -not ($disabled -contains $planKey)) { $grants = $true }
                }
            }
            if (-not $grants) { continue }
            if (-not $grantSkus.Contains($stateSku)) { $grantSkus.Add($stateSku) }

            $group = ConvertTo-IdKey -Id (Get-PropertyValue -InputObject $state -Name 'assignedByGroup')
            if ($group) {
                $label = $group
                if ($GroupName.ContainsKey($group) -and $GroupName[$group]) { $label = $GroupName[$group] }
                if (-not $groups.Contains($label)) { $groups.Add($label) }
            }
            else {
                $direct = $true
            }
            $value = [string](Get-PropertyValue -InputObject $state -Name 'state')
            $errorValue = [string](Get-PropertyValue -InputObject $state -Name 'error')
            if ($errorValue -and $errorValue -ne 'None') { $value = '{0} ({1})' -f $value, $errorValue }
            if ($value -and -not $stateText.Contains($value)) { $stateText.Add($value) }
        }

        $sourceParts = @()
        if ($direct) { $sourceParts += 'Direct' }
        foreach ($label in ($groups | Sort-Object)) { $sourceParts += ('Group: {0}' -f $label) }
        # VERIFY: licenseAssignmentStates is returned for every user with $select. If it is empty, the source shows as Unknown.
        $source = 'Unknown'
        if ($sourceParts.Count -gt 0) { $source = $sourceParts -join '; ' }

        if ($grantSkus.Count -eq 0) {
            # No assignment state for the match: list the assigned SKUs that carry it.
            foreach ($assigned in $assignedSkus) {
                $carries = $matchedSkus -contains $assigned
                if (-not $carries -and $Index.BySkuId.ContainsKey($assigned)) {
                    foreach ($planKey in $matchedPlans) {
                        if ($Index.BySkuId[$assigned].PlanIds.ContainsKey($planKey)) { $carries = $true }
                    }
                }
                if ($carries -and -not $grantSkus.Contains($assigned)) { $grantSkus.Add($assigned) }
            }
        }

        $planNames = @($matchedPlans | ForEach-Object {
                if ($Index.PlanNameById.ContainsKey($_)) { $Index.PlanNameById[$_] } else { $_ }
            } | Sort-Object -Unique)

        $userId = ConvertTo-IdKey -Id (Get-PropertyValue -InputObject $user -Name 'id')
        $row = [ordered]@{
            UserPrincipalName = [string](Get-PropertyValue -InputObject $user -Name 'userPrincipalName')
            DisplayName       = [string](Get-PropertyValue -InputObject $user -Name 'displayName')
            UserId            = $userId
            AccountEnabled    = [bool](Get-PropertyValue -InputObject $user -Name 'accountEnabled' -Default $false)
            UserType          = [string](Get-PropertyValue -InputObject $user -Name 'userType')
            MatchedSkus       = ((Get-SkuPartNumber -Index $Index -SkuId $grantSkus.ToArray()) -join '; ')
            MatchedPlans      = ($planNames -join '; ')
            AssignmentSource  = $source
            AssignedDirect    = $direct
            AssignedByGroups  = (($groups | Sort-Object) -join '; ')
            AssignmentStates  = ($stateText -join '; ')
        }
        if ($withPurview) { $row['HasPurviewSuite'] = ($purviewSet -contains $userId) }
        [pscustomobject]$row
    }
    $rows | Sort-Object -Property UserPrincipalName
}

function ConvertTo-CapabilityRow {
    <#
    .SYNOPSIS
        Builds Capabilities.csv: one row per capability in rules\license-map.json, saying
        whether the tenant has a plan that unlocks it.
    .DESCRIPTION
        A capability is available when any of its plans is in a subscribed SKU with enabled
        or warning seats. LicensedUserCount is the sum of assigned seats (consumedUnits) of
        those SKUs, so a user who holds two such SKUs is counted twice: it is a size guide,
        not an exact user count.
    .PARAMETER Index
        Output of Get-SkuIndex.
    .PARAMETER Map
        Output of Get-LicenseMap. Default: rules\license-map.json.
    .EXAMPLE
        ConvertTo-CapabilityRow -Index $index
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()]$Index,
        [object[]]$Map = @(Get-LicenseMap)
    )
    if ($null -eq $Index) { throw 'Subscribed SKUs were not collected, so this file cannot be built.' }
    foreach ($capability in @($Map)) {
        $plansFound = New-Object System.Collections.Generic.List[string]
        $skusFound = New-Object System.Collections.Generic.List[string]
        $seats = 0
        foreach ($skuId in $Index.SkuIds) {
            $sku = $Index.BySkuId[$skuId]
            if (($sku.PrepaidEnabled + $sku.PrepaidWarning) -le 0) { continue }
            $hits = @($sku.PlanIds.Values | Where-Object { @($capability.Plans) -contains $_ })
            if ($hits.Count -eq 0) { continue }
            foreach ($hit in $hits) { if (-not $plansFound.Contains($hit)) { $plansFound.Add($hit) } }
            if (-not $skusFound.Contains($sku.SkuPartNumber)) { $skusFound.Add($sku.SkuPartNumber) }
            $seats += $sku.ConsumedUnits
        }
        $plansFound.Sort([System.StringComparer]::Ordinal)
        $skusFound.Sort([System.StringComparer]::Ordinal)
        [pscustomobject][ordered]@{
            Capability          = $capability.Name
            Available           = ($plansFound.Count -gt 0)
            UnlockingPlansFound = ($plansFound.ToArray() -join '; ')
            Skus                = ($skusFound.ToArray() -join '; ')
            LicensedUserCount   = $seats
            PlansInMap          = (@($capability.Plans) -join '; ')
            Verified            = $capability.Verified
            Description         = $capability.Description
        }
    }
}

function Get-UnifiedGroupQueryUri {
    <#
    .SYNOPSIS
        Builds the query for every Microsoft 365 (Unified) group, with visibility and creation date.
    .EXAMPLE
        Get-UnifiedGroupQueryUri
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    # VERIFY: groupTypes/any() filtering on groups works without advanced query headers.
    $filter = [uri]::EscapeDataString("groupTypes/any(c:c eq 'Unified')")
    'v1.0/groups?$filter={0}&$select=id,displayName,visibility,createdDateTime&$top=999' -f $filter
}

function Get-GroupRelationQueryUri {
    <#
    .SYNOPSIS
        Builds the owners or members query for one group.
    .PARAMETER GroupId
        Group GUID.
    .PARAMETER Relation
        owners or members.
    .EXAMPLE
        Get-GroupRelationQueryUri -GroupId $id -Relation owners
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][string]$GroupId,
        [Parameter(Mandatory = $true)][ValidateSet('owners', 'members')][string]$Relation
    )
    # VERIFY: userType is returned for members through $select on the directoryObject collection.
    'v1.0/groups/{0}/{1}?$select=id,userPrincipalName,userType&$top=999' -f $GroupId, $Relation
}

function ConvertTo-GroupOwnerRow {
    <#
    .SYNOPSIS
        Builds one GroupOwners.csv row from a group and its owners and members.
    .DESCRIPTION
        OwnerCount counts owners of any kind. OwnerUPNs lists the owners that have a UPN.
        GuestMemberCount counts members whose userType is Guest.
    .PARAMETER Group
        Graph group object (id, displayName, visibility, createdDateTime).
    .PARAMETER Owners
        Owner objects, or null when they could not be read.
    .PARAMETER Members
        Member objects, or null when they could not be read.
    .PARAMETER ErrorText
        Read errors for this group.
    .EXAMPLE
        ConvertTo-GroupOwnerRow -Group $group -Owners $owners -Members $members
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]$Group,
        [AllowNull()][AllowEmptyCollection()][object[]]$Owners,
        [AllowNull()][AllowEmptyCollection()][object[]]$Members,
        [string]$ErrorText = ''
    )
    $ownerCount = $null
    $ownerUpns = ''
    if ($null -ne $Owners) {
        $ownerList = @($Owners | Where-Object { $null -ne $_ })
        $ownerCount = $ownerList.Count
        $upns = @($ownerList | ForEach-Object { [string](Get-PropertyValue -InputObject $_ -Name 'userPrincipalName') } | Where-Object { $_ } | Sort-Object)
        $ownerUpns = $upns -join '; '
    }
    $memberCount = $null
    $guestCount = $null
    if ($null -ne $Members) {
        $memberList = @($Members | Where-Object { $null -ne $_ })
        $memberCount = $memberList.Count
        $guestCount = @($memberList | Where-Object { [string](Get-PropertyValue -InputObject $_ -Name 'userType') -eq 'Guest' }).Count
    }
    [pscustomobject][ordered]@{
        GroupId          = ConvertTo-IdKey -Id (Get-PropertyValue -InputObject $Group -Name 'id')
        DisplayName      = [string](Get-PropertyValue -InputObject $Group -Name 'displayName')
        Visibility       = [string](Get-PropertyValue -InputObject $Group -Name 'visibility')
        OwnerCount       = $ownerCount
        OwnerUPNs        = $ownerUpns
        MemberCount      = $memberCount
        GuestMemberCount = $guestCount
        CreatedDateTime  = ConvertTo-DateText -Value (Get-PropertyValue -InputObject $Group -Name 'createdDateTime')
        Error            = $ErrorText
    }
}

function Get-GuestQueryUri {
    <#
    .SYNOPSIS
        Builds the query for every guest user.
    .DESCRIPTION
        signInActivity (last sign-in) is not selected: it needs AuditLog.Read.All, which is
        outside the read scopes this tool asks for.
        # VERIFY: signInActivity needs AuditLog.Read.All in addition to User.Read.All.
    .EXAMPLE
        Get-GuestQueryUri
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    $filter = [uri]::EscapeDataString("userType eq 'Guest'")
    'v1.0/users?$filter={0}&$select=id,userPrincipalName,displayName,mail,accountEnabled,createdDateTime,assignedLicenses&$top=999' -f $filter
}

function ConvertTo-GuestRow {
    <#
    .SYNOPSIS
        Builds Guests.csv rows: one per guest user, with whether the guest holds any license.
    .PARAMETER Users
        Guest user objects.
    .PARAMETER Index
        Output of Get-SkuIndex, to name the SKUs. Optional.
    .EXAMPLE
        ConvertTo-GuestRow -Users $guests -Index $index
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()][AllowEmptyCollection()][object[]]$Users,
        [AllowNull()]$Index
    )
    $rows = foreach ($user in @($Users | Where-Object { $null -ne $_ })) {
        $skuIds = @(@(Get-PropertyValue -InputObject $user -Name 'assignedLicenses' -Default @()) | ForEach-Object { ConvertTo-IdKey -Id (Get-PropertyValue -InputObject $_ -Name 'skuId') } | Where-Object { $_ })
        $skuNames = @()
        if ($null -ne $Index) { $skuNames = @(Get-SkuPartNumber -Index $Index -SkuId $skuIds) }
        else { $skuNames = $skuIds }
        [pscustomobject][ordered]@{
            UserPrincipalName = [string](Get-PropertyValue -InputObject $user -Name 'userPrincipalName')
            DisplayName       = [string](Get-PropertyValue -InputObject $user -Name 'displayName')
            Mail              = [string](Get-PropertyValue -InputObject $user -Name 'mail')
            AccountEnabled    = Get-PropertyValue -InputObject $user -Name 'accountEnabled'
            CreatedDateTime   = ConvertTo-DateText -Value (Get-PropertyValue -InputObject $user -Name 'createdDateTime')
            HasLicense        = ($skuIds.Count -gt 0)
            AssignedSkus      = ($skuNames -join '; ')
        }
    }
    @($rows) | Sort-Object -Property UserPrincipalName
}

function Get-DynamicGroupRuleText {
    <#
    .SYNOPSIS
        Builds DynamicGroupRule.txt: a ready-to-paste dynamic membership rule for users with
        the MIP_S_CLP2 plan enabled, and the Entra ID P1 requirement.
    .PARAMETER Index
        Output of Get-SkuIndex.
    .EXAMPLE
        Get-DynamicGroupRuleText -Index $index
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [AllowNull()]$Index
    )
    if ($null -eq $Index) { throw 'Subscribed SKUs were not collected, so this file cannot be built.' }
    $entra = @(ConvertTo-EntraPremiumRow -Index $Index)
    $premium = @($entra | Where-Object { $_.Present })
    $lines = New-Object System.Collections.Generic.List[string]
    $suiteNames = $Index.SuitePlanNames -join ', '
    $lines.Add(('Dynamic membership rule: users with the Purview Suite service plan ({0}) enabled' -f $suiteNames))
    $lines.Add('')

    if ($Index.PurviewPlanIds.Count -eq 0) {
        $lines.Add(('The {0} service plan was not found in any subscribed SKU in this tenant, so no rule was generated.' -f $suiteNames))
        $lines.Add('Check Licenses.csv and ServicePlans.csv for the Purview licensing the tenant has.')
        return [string[]]$lines.ToArray()
    }

    $clauses = @($Index.PurviewPlanIds | ForEach-Object {
            'user.assignedPlans -any (assignedPlan.servicePlanId -eq "{0}" -and assignedPlan.capabilityStatus -eq "Enabled")' -f $_
        })
    $rule = $clauses[0]
    if ($clauses.Count -gt 1) {
        # VERIFY: more than one Purview Suite plan ID in one tenant has not been seen. Each ID gets its own -any clause.
        $rule = '({0})' -f ($clauses -join ') -or (')
    }

    $lines.Add('Paste this into the Entra admin center: Groups, New group, Membership type Dynamic User, Add dynamic query, Edit:')
    $lines.Add('')
    $lines.Add($rule)
    $lines.Add('')
    $lines.Add(('{0} service plan ID in this tenant: {1}' -f $suiteNames, ($Index.PurviewPlanIds -join ', ')))
    $lines.Add(('SKUs that include it: {0}' -f ((Get-SkuPartNumber -Index $Index -SkuId $Index.PurviewSkuIds) -join ', ')))
    $lines.Add('')
    $lines.Add('Requirement: dynamic membership groups need an Entra ID P1 (or P2) license for each member of the group.')
    if ($premium.Count -gt 0) {
        $found = @($premium | ForEach-Object { '{0} in {1}' -f $_.Plan, $_.Skus })
        $lines.Add(('Entra ID P1 or P2 found in this tenant: {0}.' -f ($found -join '; ')))
    }
    else {
        $lines.Add('Entra ID P1 or P2 was NOT found in this tenant, so a dynamic group is not possible.')
        $lines.Add('Use a static (assigned) security group instead, and keep its membership in step with Purview Suite license assignment.')
    }
    [string[]]$lines.ToArray()
}

#endregion

Export-ModuleMember -Function @(
    'Get-GraphPageValue',
    'Get-GraphNextLink',
    'Get-GraphCollection',
    'Get-GraphObject',
    'Get-UserLicenseQueryUri',
    'ConvertTo-IdKey',
    'Test-NamePattern',
    'Select-UniqueGraphObject',
    'Get-HolderColumn',
    'Get-SkuIndex',
    'Get-SkuPartNumber',
    'Get-LicenseQuerySkuId',
    'ConvertTo-LicenseRow',
    'ConvertTo-ServicePlanRow',
    'ConvertTo-EntraPremiumRow',
    'ConvertTo-TenantInfoRow',
    'Get-AssignmentGroupId',
    'ConvertTo-PlanHolderRow',
    'Get-DynamicGroupRuleText',
    'ConvertTo-CapabilityRow',
    'Get-UnifiedGroupQueryUri',
    'Get-GroupRelationQueryUri',
    'ConvertTo-GroupOwnerRow',
    'Get-GuestQueryUri',
    'ConvertTo-GuestRow'
)
