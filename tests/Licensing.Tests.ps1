#Requires -Version 5.1
<#
.SYNOPSIS
    Tests for lib\Licensing.psm1 and collectors\Licensing.ps1. No tenant connection.

.DESCRIPTION
    Unit tests build SKU and user objects in memory. Collector tests run the real collector
    script in this process against the fake Microsoft.Graph.Authentication module in
    tests\fixtures\modules, which serves tests\fixtures\graph\contoso. The collector's output
    must match the committed contoso fixtures in tests\fixtures\contoso\raw\Licensing.
#>

BeforeAll {
    $script:RepoRoot = Split-Path -Path $PSScriptRoot -Parent
    $script:GraphData = Join-Path -Path $PSScriptRoot -ChildPath 'fixtures/graph/contoso'
    $script:ExpectedFolder = Join-Path -Path $PSScriptRoot -ChildPath 'fixtures/contoso/raw/Licensing'
    $script:FakeModules = Join-Path -Path $PSScriptRoot -ChildPath 'fixtures/modules'

    $env:PSModulePath = $script:FakeModules + [System.IO.Path]::PathSeparator + $env:PSModulePath
    Import-Module -Name 'Microsoft.Graph.Authentication' -MinimumVersion '2.99.0' -Force
    Import-Module -Name (Join-Path -Path $script:RepoRoot -ChildPath 'lib/Common.psm1') -Force
    Import-Module -Name (Join-Path -Path $script:RepoRoot -ChildPath 'lib/Licensing.psm1') -Force

    function Get-FixtureValue {
        param([string]$Name)
        $data = Get-Content -LiteralPath (Join-Path -Path $script:GraphData -ChildPath ($Name + '.json')) -Raw | ConvertFrom-Json
        @($data.value)
    }

    function Get-TestSku {
        param([string]$PartNumber, [string]$SkuId, [object[]]$Plans, [string]$Capability = 'Enabled', [int]$Enabled = 10, [int]$Consumed = 1)
        [pscustomobject]@{
            skuPartNumber    = $PartNumber
            skuId            = $SkuId
            capabilityStatus = $Capability
            consumedUnits    = $Consumed
            appliesTo        = 'User'
            prepaidUnits     = [pscustomobject]@{ enabled = $Enabled; suspended = 0; warning = 0; lockedOut = 0 }
            servicePlans     = @($Plans | ForEach-Object { [pscustomobject]@{ servicePlanName = $_[0]; servicePlanId = $_[1]; provisioningStatus = 'Success'; appliesTo = 'User' } })
        }
    }

    function Get-LicensingRunResult {
        param([string]$Name, [string]$Fail = '', [string]$Account = '', [switch]$BrowserAuth)
        $runFolder = Join-Path -Path $TestDrive -ChildPath $Name
        $log = Join-Path -Path $TestDrive -ChildPath ($Name + '.graph.log')
        $env:PURVIEW_DISCOVERY_FAKE_GRAPH_DATA = $script:GraphData
        $env:PURVIEW_DISCOVERY_FAKE_GRAPH_LOG = $log
        $env:PURVIEW_DISCOVERY_FAKE_GRAPH_FAIL = $Fail
        $env:PURVIEW_DISCOVERY_FAKE_GRAPH_ACCOUNT = $Account
        $arguments = @{ OutputPath = $runFolder; TenantName = 'contoso'; AdminUpn = 'admin@contoso.com' }
        if ($BrowserAuth) { $arguments['BrowserAuth'] = $true }
        $output = & "$PSScriptRoot/../collectors/Licensing.ps1" @arguments *>&1 | Out-String
        $calls = @()
        if (Test-Path -LiteralPath $log) { $calls = @(Get-Content -LiteralPath $log | ForEach-Object { $_ | ConvertFrom-Json }) }
        $statusPath = Join-Path -Path $runFolder -ChildPath 'status/Licensing.json'
        [pscustomobject]@{
            RunFolder = $runFolder
            Raw       = Join-Path -Path $runFolder -ChildPath 'raw/Licensing'
            Output    = $output
            Calls     = $calls
            Status    = (Get-Content -LiteralPath $statusPath -Raw | ConvertFrom-Json)
        }
    }

    function Get-DataPointResult {
        param($Status, [string]$Name)
        (@($Status.DataPoints | Where-Object { $_.Name -eq $Name }) | Select-Object -First 1).Result
    }

    function Get-NormalizedText {
        # JSON is compared after a parse and a compact rewrite, because Windows PowerShell 5.1
        # and PowerShell 7 indent ConvertTo-Json output differently.
        param([string]$Path)
        $text = ([System.IO.File]::ReadAllText($Path)).TrimStart([char]0xFEFF) -replace "`r`n", "`n"
        if ($Path -like '*.json') { $text = ConvertTo-Json -InputObject @($text | ConvertFrom-Json) -Depth 20 -Compress }
        $text
    }

    $script:Skus = Get-FixtureValue -Name 'subscribedSkus'
    $script:Users = Get-FixtureValue -Name 'users'
    $script:Index = Get-SkuIndex -Skus $script:Skus
}

AfterAll {
    foreach ($name in @('PURVIEW_DISCOVERY_FAKE_GRAPH_DATA', 'PURVIEW_DISCOVERY_FAKE_GRAPH_LOG', 'PURVIEW_DISCOVERY_FAKE_GRAPH_FAIL', 'PURVIEW_DISCOVERY_FAKE_GRAPH_ACCOUNT')) {
        [Environment]::SetEnvironmentVariable($name, $null)
    }
}

Describe 'Graph reads' {
    It 'follows @odata.nextLink and sends GET only' {
        Mock -ModuleName Licensing -CommandName Invoke-MgGraphRequest -ParameterFilter { $Uri -eq 'v1.0/things' } -MockWith {
            [pscustomobject]@{ value = @([pscustomobject]@{ id = 1 }, [pscustomobject]@{ id = 2 }); '@odata.nextLink' = 'https://graph.microsoft.com/v1.0/things?page=2' }
        }
        Mock -ModuleName Licensing -CommandName Invoke-MgGraphRequest -ParameterFilter { $Uri -like '*page=2' } -MockWith {
            [pscustomobject]@{ value = @([pscustomobject]@{ id = 3 }) }
        }
        $items = @(Get-GraphCollection -Uri 'v1.0/things')
        $items.id | Should -Be @(1, 2, 3)
        Should -Invoke -ModuleName Licensing -CommandName Invoke-MgGraphRequest -Times 2 -Exactly -ParameterFilter { $Method -eq 'GET' }
        Should -Invoke -ModuleName Licensing -CommandName Invoke-MgGraphRequest -Times 0 -Exactly -ParameterFilter { $Method -ne 'GET' }
    }

    It 'stops at the page limit instead of looping forever' {
        Mock -ModuleName Licensing -CommandName Invoke-MgGraphRequest -MockWith {
            [pscustomobject]@{ value = @(1); '@odata.nextLink' = 'https://graph.microsoft.com/v1.0/loop' }
        }
        { Get-GraphCollection -Uri 'v1.0/loop' -MaxPages 3 | Out-Null } | Should -Throw '*Stopped after 3 pages*'
    }

    It 'reads value lists from objects and dictionaries, and passes single objects through' {
        @(Get-GraphPageValue -Response ([pscustomobject]@{ value = @('a', 'b') })) | Should -Be @('a', 'b')
        @(Get-GraphPageValue -Response @{ value = @('c') }) | Should -Be @('c')
        @(Get-GraphPageValue -Response ([pscustomobject]@{ value = @() })).Count | Should -Be 0
        (Get-GraphPageValue -Response ([pscustomobject]@{ id = 'x' })).id | Should -Be 'x'
        Get-GraphNextLink -Response @{ '@odata.nextLink' = 'n' } | Should -Be 'n'
        Get-GraphNextLink -Response ([pscustomobject]@{ value = @() }) | Should -BeNullOrEmpty
    }

    It 'builds an escaped users query for one SKU with the license properties' {
        $uri = Get-UserLicenseQueryUri -SkuId '7e57c0de-5c00-4000-8000-000000000002'
        $uri | Should -BeLike 'v1.0/users?$filter=assignedLicenses%2Fany*'
        [uri]::UnescapeDataString($uri) | Should -BeLike '*assignedLicenses/any(x:x/skuId eq 7e57c0de-5c00-4000-8000-000000000002)*'
        $uri | Should -BeLike '*licenseAssignmentStates*'
        $uri | Should -BeLike '*assignedPlans*'
    }
}

Describe 'SKU index' {
    It 'finds the Copilot SKU and plans, and the SKUs to query' {
        @($script:Index.CopilotSkuIds) | Should -Be @('7e57c0de-5c00-4000-8000-000000000002')
        @($script:Index.CopilotPlanIds).Count | Should -Be 3
        @(Get-LicenseQuerySkuId -Index $script:Index) | Should -Be @('7e57c0de-5c00-4000-8000-000000000002', '7e57c0de-5c00-4000-8000-000000000003')
    }

    It 'reads the MIP_S_CLP2 plan ID from the tenant SKUs instead of a hardcoded value' {
        @($script:Index.PurviewPlanIds) | Should -Be @('7e57c0de-9100-4000-8000-000000000020')
        $other = Get-TestSku -PartNumber 'SPE_E5' -SkuId '7e57c0de-5c00-4000-8000-0000000000e5' -Plans @(, @('MIP_S_CLP2', '7e57c0de-9100-4000-8000-0000000000aa'))
        $index = Get-SkuIndex -Skus @($other)
        @($index.PurviewPlanIds) | Should -Be @('7e57c0de-9100-4000-8000-0000000000aa')
        (Get-DynamicGroupRuleText -Index $index) -join "`n" | Should -BeLike '*7e57c0de-9100-4000-8000-0000000000aa*'
    }

    It 'normalizes braces and case in IDs' {
        ConvertTo-IdKey -Id '{7E57C0DE-5C00-4000-8000-000000000002}' | Should -Be '7e57c0de-5c00-4000-8000-000000000002'
        ConvertTo-IdKey -Id '' | Should -BeNullOrEmpty
    }

    It 'treats a SKU with an empty plan list without failing' {
        $index = Get-SkuIndex -Skus @([pscustomobject]@{ skuId = '7e57c0de-5c00-4000-8000-0000000000ff'; skuPartNumber = 'EMPTY' })
        @(ConvertTo-LicenseRow -Index $index).Count | Should -Be 1
        @(ConvertTo-ServicePlanRow -Index $index).Count | Should -Be 0
    }
}

Describe 'Capabilities, group owners, and guests' {
    It 'marks a capability available only when a SKU with enabled seats carries one of its plans' {
        $map = @(
            [pscustomobject]@{ Name = 'CopilotDlp'; Description = 'Copilot DLP.'; Plans = @('MIP_S_CLP2'); Verified = $false; Source = '' }
            [pscustomobject]@{ Name = 'AuditPremium'; Description = 'Audit (Premium).'; Plans = @('M365_ADVANCED_AUDITING'); Verified = $false; Source = '' }
            [pscustomobject]@{ Name = 'PowerBi'; Description = 'Suspended only.'; Plans = @('BI_AZURE_P0'); Verified = $true; Source = 'test' }
        )
        $rows = @(ConvertTo-CapabilityRow -Index $script:Index -Map $map)
        $rows.Count | Should -Be 3
        $rows[0].Capability | Should -Be 'CopilotDlp'
        $rows[0].Available | Should -BeTrue
        $rows[0].UnlockingPlansFound | Should -Be 'MIP_S_CLP2'
        $rows[0].Skus | Should -Be 'INFORMATION_PROTECTION_COMPLIANCE'
        $rows[0].LicensedUserCount | Should -Be 3
        $rows[1].Available | Should -BeFalse
        $rows[1].LicensedUserCount | Should -Be 0
        # POWER_BI_STANDARD has suspended seats only.
        $rows[2].Available | Should -BeFalse
    }

    It 'reads the Purview Suite plans from the license map, so a different plan name changes the index' {
        $index = Get-SkuIndex -Skus $script:Skus -SuitePlanName @('INFO_GOVERNANCE')
        @($index.PurviewPlanIds) | Should -Be @('7e57c0de-9100-4000-8000-000000000021')
        @($script:Index.SuitePlanNames) | Should -Be @(Get-LicenseCapabilityPlan -Capability 'CopilotDlp')
        (Get-DynamicGroupRuleText -Index $index) -join "`n" | Should -BeLike '*INFO_GOVERNANCE service plan ID in this tenant: 7e57c0de-9100-4000-8000-000000000021*'
    }

    It 'counts owners, members, and guests for a group, and leaves counts blank when they could not be read' {
        $group = [pscustomobject]@{ id = '7e57c0de-6a00-4000-8000-0000000000aa'; displayName = 'Sales'; visibility = 'Public'; createdDateTime = '2026-01-02T03:04:05Z' }
        $owners = @([pscustomobject]@{ id = '1'; userPrincipalName = 'megan.bowen@contoso.com' }, [pscustomobject]@{ id = '2'; userPrincipalName = $null })
        $members = @([pscustomobject]@{ id = '3'; userType = 'Member' }, [pscustomobject]@{ id = '4'; userType = 'Guest' }, [pscustomobject]@{ id = '5' })
        $row = ConvertTo-GroupOwnerRow -Group $group -Owners $owners -Members $members
        $row.OwnerCount | Should -Be 2
        $row.OwnerUPNs | Should -Be 'megan.bowen@contoso.com'
        $row.MemberCount | Should -Be 3
        $row.GuestMemberCount | Should -Be 1
        $row.Visibility | Should -Be 'Public'
        $blank = ConvertTo-GroupOwnerRow -Group $group -Owners $null -Members @() -ErrorText 'owners: denied'
        $blank.OwnerCount | Should -BeNullOrEmpty
        $blank.MemberCount | Should -Be 0
        $blank.Error | Should -Be 'owners: denied'
    }

    It 'lists guests with whether they hold a license, and never asks for sign-in activity' {
        $rows = @(ConvertTo-GuestRow -Users @($script:Users | Where-Object { $_.userType -eq 'Guest' }) -Index $script:Index)
        $rows.Count | Should -Be 2
        ($rows | Where-Object { $_.HasLicense }).AssignedSkus | Should -Be 'Microsoft_365_Copilot'
        Get-GuestQueryUri | Should -Not -BeLike '*signInActivity*'
        [uri]::UnescapeDataString((Get-GuestQueryUri)) | Should -BeLike "*userType eq 'Guest'*"
        [uri]::UnescapeDataString((Get-UnifiedGroupQueryUri)) | Should -BeLike "*groupTypes/any(c:c eq 'Unified')*"
    }
}

Describe 'Licenses, service plans, Entra ID, and tenant rows' {
    It 'writes one license row per SKU with prepaid units' {
        $rows = @(ConvertTo-LicenseRow -Index $script:Index)
        $rows.Count | Should -Be 5
        $bi = $rows | Where-Object { $_.SkuPartNumber -eq 'POWER_BI_STANDARD' }
        $bi.CapabilityStatus | Should -Be 'Suspended'
        $bi.PrepaidSuspended | Should -Be 100
        ($rows | Where-Object { $_.SkuPartNumber -eq 'VISIOCLIENT' }).PrepaidWarning | Should -Be 5
        ($rows | Where-Object { $_.SkuPartNumber -eq 'INFORMATION_PROTECTION_COMPLIANCE' }).HasPurviewSuitePlan | Should -BeTrue
    }

    It 'writes one service plan row per plan in every SKU' {
        $rows = @(ConvertTo-ServicePlanRow -Index $script:Index)
        $rows.Count | Should -Be 12
        ($rows | Where-Object { $_.ServicePlanName -eq 'MIP_S_CLP2' }).IsPurviewSuitePlan | Should -BeTrue
    }

    It 'reports Entra ID P1 with seat counts and P2 as absent' {
        $rows = @(ConvertTo-EntraPremiumRow -Index $script:Index)
        $p1 = $rows | Where-Object { $_.Plan -eq 'AAD_PREMIUM' }
        $p1.Present | Should -BeTrue
        $p1.EnabledSeats | Should -Be 50
        $p1.Skus | Should -Be 'SPE_E3'
        ($rows | Where-Object { $_.Plan -eq 'AAD_PREMIUM_P2' }).Present | Should -BeFalse
    }

    It 'does not count a suspended SKU as Entra ID P1' {
        $sku = Get-TestSku -PartNumber 'AAD_PREMIUM' -SkuId '7e57c0de-5c00-4000-8000-0000000000a1' -Plans @(, @('AAD_PREMIUM', '7e57c0de-9100-4000-8000-0000000000a1')) -Capability 'Suspended'
        $rows = @(ConvertTo-EntraPremiumRow -Index (Get-SkuIndex -Skus @($sku)))
        ($rows | Where-Object { $_.Plan -eq 'AAD_PREMIUM' }).Present | Should -BeFalse
    }

    It 'keeps the tenant ID and lists the default, initial, and verified domains' {
        $row = ConvertTo-TenantInfoRow -Organization (Get-FixtureValue -Name 'organization')
        $row.TenantId | Should -Be '7e57c0de-0000-4000-8000-000000000001'
        $row.DefaultDomain | Should -Be 'contoso.com'
        $row.InitialDomain | Should -Be 'contoso.onmicrosoft.com'
        $row.VerifiedDomains | Should -Be 'contoso.com; contoso.mail.onmicrosoft.com; contoso.onmicrosoft.com'
    }

    It 'throws when its input was not collected, so the data point is marked Failed' {
        { ConvertTo-LicenseRow -Index $null } | Should -Throw '*not collected*'
        { ConvertTo-TenantInfoRow -Organization @() } | Should -Throw '*not collected*'
        { Get-DynamicGroupRuleText -Index $null } | Should -Throw '*not collected*'
    }
}

Describe 'Plan holders and assignment source' {
    BeforeAll {
        $script:GroupNames = @{
            '7e57c0de-6000-4000-8000-000000000002' = 'Licensing - Copilot'
            '7e57c0de-6000-4000-8000-000000000003' = 'Licensing - Purview Suite'
        }
        $script:PurviewRows = @(ConvertTo-PlanHolderRow -Users $script:Users -Index $script:Index -PlanId $script:Index.PurviewPlanIds -GroupName $script:GroupNames)
        $purviewIds = [string[]]@($script:PurviewRows | ForEach-Object { $_.UserId })
        $script:CopilotRows = @(ConvertTo-PlanHolderRow -Users $script:Users -Index $script:Index -SkuId $script:Index.CopilotSkuIds -PlanId $script:Index.CopilotPlanIds -GroupName $script:GroupNames -PurviewHolderId $purviewIds)
    }

    It 'finds every Copilot user and no one else' {
        @($script:CopilotRows.UserPrincipalName) | Should -Be @('adele.vance_fabrikam.com#EXT#@contoso.onmicrosoft.com', 'alex.wilber@contoso.com', 'lee.gu@contoso.com', 'megan.bowen@contoso.com')
    }

    It 'records Direct, group, and both as the assignment source' {
        ($script:CopilotRows | Where-Object { $_.UserPrincipalName -eq 'megan.bowen@contoso.com' }).AssignmentSource | Should -Be 'Direct'
        ($script:CopilotRows | Where-Object { $_.UserPrincipalName -eq 'alex.wilber@contoso.com' }).AssignmentSource | Should -Be 'Group: Licensing - Copilot'
        $lee = $script:CopilotRows | Where-Object { $_.UserPrincipalName -eq 'lee.gu@contoso.com' }
        $lee.AssignmentSource | Should -Be 'Direct; Group: Licensing - Copilot'
        $lee.AssignedDirect | Should -BeTrue
    }

    It 'flags Copilot users without Purview Suite' {
        ($script:CopilotRows | Where-Object { -not $_.HasPurviewSuite }).UserPrincipalName | Should -Be @('adele.vance_fabrikam.com#EXT#@contoso.onmicrosoft.com', 'alex.wilber@contoso.com')
    }

    It 'keeps the user type and account state' {
        ($script:CopilotRows | Where-Object { $_.UserType -eq 'Guest' }).UserPrincipalName | Should -Be 'adele.vance_fabrikam.com#EXT#@contoso.onmicrosoft.com'
        ($script:PurviewRows | Where-Object { $_.UserPrincipalName -eq 'diego.siciliani@contoso.com' }).AccountEnabled | Should -BeFalse
    }

    It 'leaves out a user whose MIP_S_CLP2 plan is disabled in the SKU' {
        @($script:PurviewRows.UserPrincipalName) | Should -Be @('diego.siciliani@contoso.com', 'lee.gu@contoso.com', 'megan.bowen@contoso.com')
    }

    It 'shows the group ID when the group name could not be read' {
        ($script:PurviewRows | Where-Object { $_.UserPrincipalName -eq 'diego.siciliani@contoso.com' }).AssignmentSource | Should -Be 'Group: 7e57c0de-6000-4000-8000-000000000004'
    }

    It 'lists the SKU that grants the plan' {
        ($script:PurviewRows | Select-Object -First 1).MatchedSkus | Should -Be 'INFORMATION_PROTECTION_COMPLIANCE'
    }

    It 'marks the source Unknown when Graph returns no assignment states' {
        $user = [pscustomobject]@{
            id = '7e57c0de-0500-4000-8000-0000000000aa'; userPrincipalName = 'pradeep.gupta@contoso.com'; displayName = 'Pradeep Gupta'
            accountEnabled = $true; userType = 'Member'
            assignedLicenses = @([pscustomobject]@{ skuId = '7e57c0de-5c00-4000-8000-000000000002'; disabledPlans = @() })
            assignedPlans = @(); licenseAssignmentStates = @()
        }
        $row = ConvertTo-PlanHolderRow -Users @($user) -Index $script:Index -SkuId $script:Index.CopilotSkuIds -PlanId $script:Index.CopilotPlanIds
        $row.AssignmentSource | Should -Be 'Unknown'
        $row.MatchedSkus | Should -Be 'Microsoft_365_Copilot'
    }

    It 'returns the assignment group IDs for the queried SKUs only' {
        $ids = @(Get-AssignmentGroupId -Users $script:Users -SkuId (Get-LicenseQuerySkuId -Index $script:Index))
        $ids | Should -Be @('7e57c0de-6000-4000-8000-000000000002', '7e57c0de-6000-4000-8000-000000000003', '7e57c0de-6000-4000-8000-000000000004')
    }

    It 'removes duplicate users returned by more than one SKU query' {
        @(Select-UniqueGraphObject -InputObject @($script:Users + $script:Users)).Count | Should -Be $script:Users.Count
    }
}

Describe 'Dynamic group rule' {
    It 'writes a rule with the tenant plan ID and the P1 note' {
        $text = (Get-DynamicGroupRuleText -Index $script:Index) -join "`n"
        $text | Should -BeLike '*user.assignedPlans -any (assignedPlan.servicePlanId -eq "7e57c0de-9100-4000-8000-000000000020" -and assignedPlan.capabilityStatus -eq "Enabled")*'
        $text | Should -BeLike '*Entra ID P1 (or P2) license for each member*'
        $text | Should -BeLike '*AAD_PREMIUM in SPE_E3*'
    }

    It 'says a dynamic group is not possible and suggests a static group without P1' {
        $sku = Get-TestSku -PartNumber 'INFORMATION_PROTECTION_COMPLIANCE' -SkuId '7e57c0de-5c00-4000-8000-000000000003' -Plans @(, @('MIP_S_CLP2', '7e57c0de-9100-4000-8000-000000000020'))
        $text = (Get-DynamicGroupRuleText -Index (Get-SkuIndex -Skus @($sku))) -join "`n"
        $text | Should -BeLike '*NOT found*dynamic group is not possible*'
        $text | Should -BeLike '*static (assigned) security group*'
    }

    It 'says so when the tenant has no MIP_S_CLP2 plan' {
        $sku = Get-TestSku -PartNumber 'SPE_E3' -SkuId '7e57c0de-5c00-4000-8000-000000000001' -Plans @(, @('AAD_PREMIUM', '7e57c0de-9100-4000-8000-000000000002'))
        $text = (Get-DynamicGroupRuleText -Index (Get-SkuIndex -Skus @($sku))) -join "`n"
        $text | Should -BeLike '*no rule was generated*'
        $text | Should -Not -BeLike '*-any*'
    }

    It 'writes one -any clause per plan ID when there is more than one' {
        $a = Get-TestSku -PartNumber 'A' -SkuId '7e57c0de-5c00-4000-8000-0000000000a0' -Plans @(, @('MIP_S_CLP2', '7e57c0de-9100-4000-8000-0000000000b1'))
        $b = Get-TestSku -PartNumber 'B' -SkuId '7e57c0de-5c00-4000-8000-0000000000b0' -Plans @(, @('MIP_S_CLP2', '7e57c0de-9100-4000-8000-0000000000b2'))
        $rule = (Get-DynamicGroupRuleText -Index (Get-SkuIndex -Skus @($a, $b))) | Where-Object { $_ -like '*-any*' }
        $rule | Should -Be '(user.assignedPlans -any (assignedPlan.servicePlanId -eq "7e57c0de-9100-4000-8000-0000000000b1" -and assignedPlan.capabilityStatus -eq "Enabled")) -or (user.assignedPlans -any (assignedPlan.servicePlanId -eq "7e57c0de-9100-4000-8000-0000000000b2" -and assignedPlan.capabilityStatus -eq "Enabled"))'
    }
}

Describe 'Licensing collector against the fake Graph module' {
    BeforeAll {
        $script:Run = Get-LicensingRunResult -Name 'full'
        $script:ExpectedFiles = @(Get-ChildItem -LiteralPath $script:ExpectedFolder -File | Sort-Object -Property Name | ForEach-Object { $_.Name })
    }

    It 'finishes with Success and one successful entry per data point' {
        $script:Run.Status.Result | Should -Be 'Success'
        @($script:Run.Status.DataPoints | Where-Object { $_.Result -ne 'Success' }).Count | Should -Be 0
        @($script:Run.Status.DataPoints).Count | Should -Be 14
    }

    It 'writes exactly the committed contoso fixture files' {
        @(Get-ChildItem -LiteralPath $script:Run.Raw -File | Sort-Object -Property Name | ForEach-Object { $_.Name }) | Should -Be $script:ExpectedFiles
        foreach ($name in @('Licenses.csv', 'ServicePlans.csv', 'CopilotUsers.csv', 'PurviewSuiteUsers.csv', 'EntraP1.csv', 'DynamicGroupRule.txt', 'TenantInfo.csv', 'Capabilities.csv', 'GroupOwners.csv', 'Guests.csv')) {
            $script:ExpectedFiles | Should -Contain $name
        }
    }

    It 'matches the committed fixture <File>' -TestCases @(
        @{ File = 'CopilotUsers.csv' }, @{ File = 'DynamicGroupRule.txt' }, @{ File = 'EntraP1.csv' }, @{ File = 'LicenseGroups.csv' },
        @{ File = 'LicenseHolders_Full.json' }, @{ File = 'Licenses.csv' }, @{ File = 'Organization_Full.json' }, @{ File = 'PurviewSuiteUsers.csv' },
        @{ File = 'ServicePlans.csv' }, @{ File = 'SubscribedSkus_Full.json' }, @{ File = 'TenantInfo.csv' }, @{ File = 'Capabilities.csv' },
        @{ File = 'GroupOwners.csv' }, @{ File = 'Guests.csv' }
    ) {
        param($File)
        $actual = Get-NormalizedText -Path (Join-Path -Path $script:Run.Raw -ChildPath $File)
        $expected = Get-NormalizedText -Path (Join-Path -Path $script:ExpectedFolder -ChildPath $File)
        $actual | Should -BeExactly $expected
    }

    It 'connects with the four read scopes only, to the named tenant, without caching the token' {
        $connect = @($script:Run.Calls | Where-Object { $_.Command -eq 'Connect-MgGraph' })
        $connect.Count | Should -Be 1
        @($connect[0].Scopes) | Should -Be @('Organization.Read.All', 'User.Read.All', 'Group.Read.All', 'Directory.Read.All')
        $connect[0].TenantId | Should -Be 'contoso.onmicrosoft.com'
        $connect[0].ContextScope | Should -Be 'Process'
        $connect[0].NoWelcome | Should -BeTrue
    }

    It 'sends GET requests only' {
        $requests = @($script:Run.Calls | Where-Object { $_.Command -eq 'Invoke-MgGraphRequest' })
        $requests.Count | Should -BeGreaterThan 0
        @($requests | Where-Object { $_.Method -ne 'GET' }).Count | Should -Be 0
    }

    It 'follows paging for license holders' {
        @($script:Run.Calls | Where-Object { $_.Uri -like '*fakeSkip=*' }).Count | Should -BeGreaterThan 0
    }

    It 'disconnects at the end' {
        ($script:Run.Calls | Select-Object -Last 1).Command | Should -Be 'Disconnect-MgGraph'
    }

    It 'prints the consent warning before signing in' {
        $script:Run.Output | Should -BeLike '*do NOT check "Consent on behalf of your organization"*'
    }

    It 'appends to the section transcript' {
        Test-Path -LiteralPath (Join-Path -Path $script:Run.RunFolder -ChildPath 'logs/Licensing.transcript.txt') | Should -BeTrue
    }
}

Describe 'Licensing collector failures' {
    It 'marks the section Failed, prints the rerun steps, and skips Disconnect when sign-in fails' {
        $run = Get-LicensingRunResult -Name 'connect-fail' -Fail 'Connect'
        $run.Status.Result | Should -Be 'Failed'
        $run.Status.Error | Should -BeLike '*Fake sign-in failure*'
        $run.Output | Should -BeLike '*-Section Licensing -ResumeFolder*'
        @($run.Calls | Where-Object { $_.Command -eq 'Disconnect-MgGraph' }).Count | Should -Be 0
    }

    It 'continues past a failed SKU read and marks the dependent files Failed' {
        $run = Get-LicensingRunResult -Name 'sku-fail' -Fail 'subscribedSkus'
        $run.Status.Result | Should -Be 'Partial'
        Get-DataPointResult -Status $run.Status -Name 'Tenant info' | Should -Be 'Success'
        foreach ($name in @('Subscribed SKUs (raw)', 'Licenses', 'Service plans', 'Entra ID P1 and P2', 'Dynamic group rule', 'License holders (raw)', 'Copilot users', 'Purview Suite users')) {
            Get-DataPointResult -Status $run.Status -Name $name | Should -Be 'Failed'
        }
        Test-Path -LiteralPath (Join-Path -Path $run.Raw -ChildPath 'Licenses.csv') | Should -BeFalse
        ($run.Calls | Select-Object -Last 1).Command | Should -Be 'Disconnect-MgGraph'
    }

    It 'continues past a failed users read and still writes the SKU files' {
        $run = Get-LicensingRunResult -Name 'users-fail' -Fail 'users'
        $run.Status.Result | Should -Be 'Partial'
        Get-DataPointResult -Status $run.Status -Name 'Licenses' | Should -Be 'Success'
        Get-DataPointResult -Status $run.Status -Name 'Dynamic group rule' | Should -Be 'Success'
        Get-DataPointResult -Status $run.Status -Name 'Copilot users' | Should -Be 'Failed'
        Test-Path -LiteralPath (Join-Path -Path $run.Raw -ChildPath 'CopilotUsers.csv') | Should -BeFalse
    }

    It 'keeps group IDs as the source when group names cannot be read' {
        $run = Get-LicensingRunResult -Name 'groups-fail' -Fail 'groups'
        $run.Status.Result | Should -Be 'Success'
        $rows = @(Import-Csv -LiteralPath (Join-Path -Path $run.Raw -ChildPath 'CopilotUsers.csv'))
        ($rows | Where-Object { $_.UserPrincipalName -eq 'alex.wilber@contoso.com' }).AssignmentSource | Should -Be 'Group: 7e57c0de-6000-4000-8000-000000000002'
        @(Import-Csv -LiteralPath (Join-Path -Path $run.Raw -ChildPath 'LicenseGroups.csv') | Where-Object { -not $_.Error }).Count | Should -Be 0
    }

    It 'warns when the signed-in account is not the AdminUpn' {
        $run = Get-LicensingRunResult -Name 'other-account' -Account 'someone@contoso.com'
        $run.Output | Should -BeLike '*Signed in to Graph as someone@contoso.com, not admin@contoso.com*'
        $run.Status.Result | Should -Be 'Success'
    }

    It 'keeps a group row with the error when its owners cannot be read' {
        $run = Get-LicensingRunResult -Name 'owners-fail' -Fail 'groupowners:7e57c0de-6a00-4000-8000-000000000003'
        Get-DataPointResult -Status $run.Status -Name 'Group owners' | Should -Be 'Success'
        $rows = @(Import-Csv -LiteralPath (Join-Path -Path $run.Raw -ChildPath 'GroupOwners.csv'))
        $rows.Count | Should -Be 4
        $falcon = $rows | Where-Object { $_.GroupId -eq '7e57c0de-6a00-4000-8000-000000000003' }
        $falcon.OwnerCount | Should -BeNullOrEmpty
        $falcon.Error | Should -BeLike 'owners: Fake owners failure*'
        $falcon.MemberCount | Should -Be '3'
    }

    It 'marks only Group owners and Guests Failed when those reads fail' {
        $run = Get-LicensingRunResult -Name 'groups-guests-fail' -Fail 'unifiedGroups,guests'
        $run.Status.Result | Should -Be 'Partial'
        Get-DataPointResult -Status $run.Status -Name 'Group owners' | Should -Be 'Failed'
        Get-DataPointResult -Status $run.Status -Name 'Guests' | Should -Be 'Failed'
        Get-DataPointResult -Status $run.Status -Name 'Copilot users' | Should -Be 'Success'
        Test-Path -LiteralPath (Join-Path -Path $run.Raw -ChildPath 'GroupOwners.csv') | Should -BeFalse
    }

    It 'accepts -BrowserAuth and says Graph sign-in is unchanged' {
        $run = Get-LicensingRunResult -Name 'browser' -BrowserAuth
        $run.Output | Should -BeLike '*Graph sign-in is unchanged*'
        $run.Status.Result | Should -Be 'Success'
    }
}

Describe 'Orchestrator with the real Licensing collector' {
    BeforeAll {
        $script:SavedPath = $env:PATH
        if ([System.IO.Path]::DirectorySeparatorChar -ne '\') {
            $bin = Join-Path -Path $TestDrive -ChildPath 'bin'
            New-Item -ItemType Directory -Path $bin -Force | Out-Null
            $shim = Join-Path -Path $bin -ChildPath 'powershell.exe'
            [System.IO.File]::WriteAllText($shim, "#!/bin/sh`nPOWERSHELL_TELEMETRY_OPTOUT=1 exec pwsh `"`$@`"`n")
            & chmod +x $shim
            $env:PATH = $bin + [System.IO.Path]::PathSeparator + $env:PATH
        }
        $env:PURVIEW_DISCOVERY_FAKE_GRAPH_DATA = $script:GraphData
        $env:PURVIEW_DISCOVERY_FAKE_GRAPH_LOG = Join-Path -Path $TestDrive -ChildPath 'orchestrator.graph.log'
        $env:PURVIEW_DISCOVERY_FAKE_GRAPH_FAIL = ''
        $env:PURVIEW_DISCOVERY_FAKE_GRAPH_ACCOUNT = ''
        $script:OutputRoot = Join-Path -Path $TestDrive -ChildPath 'orchestrator output'
        $script:OrchestratorOutput = & "$PSScriptRoot/../Invoke-PurviewDiscovery.ps1" -TenantName contoso -AdminUpn admin@contoso.com `
            -OutputRoot $script:OutputRoot -Section Licensing -SkipPreflight *>&1 | Out-String
        $script:OrchestratorExit = $LASTEXITCODE
    }

    AfterAll {
        $env:PATH = $script:SavedPath
    }

    It 'runs the collector in a child process and reads its status' {
        $runFolder = @(Get-ChildItem -LiteralPath $script:OutputRoot -Directory)[0].FullName
        $status = Get-Content -LiteralPath (Join-Path -Path $runFolder -ChildPath 'status/Licensing.json') -Raw | ConvertFrom-Json
        $status.Result | Should -Be 'Success'
        Test-Path -LiteralPath (Join-Path -Path $runFolder -ChildPath 'raw/Licensing/CopilotUsers.csv') | Should -BeTrue
        $script:OrchestratorExit | Should -Be 0
        $script:OrchestratorOutput | Should -BeLike "*Licensing*Success*"
    }
}
