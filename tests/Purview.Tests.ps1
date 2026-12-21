#Requires -Version 5.1
<#
.SYNOPSIS
    Tests for lib\Purview.psm1 and collectors\Purview.ps1. No tenant connection.

.DESCRIPTION
    Unit tests cover each parser with every input form it accepts. Collector tests run the
    real collector script in this process against the fake ExchangeOnlineManagement module
    in tests\fixtures\modules, which serves tests\fixtures\exchange\contoso. The collector's
    output must match the committed contoso fixtures in tests\fixtures\contoso\raw\Purview.
#>

BeforeDiscovery {
    $script:ExpectedFileCases = @(Get-ChildItem -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath 'fixtures/contoso/raw/Purview') -File |
            Sort-Object -Property Name | ForEach-Object { @{ File = $_.Name } })
    $script:CsvCases = @($script:ExpectedFileCases | Where-Object { $_.File -like '*.csv' })
}

BeforeAll {
    $script:RepoRoot = Split-Path -Path $PSScriptRoot -Parent
    $script:ExoData = Join-Path -Path $PSScriptRoot -ChildPath 'fixtures/exchange/contoso'
    $script:ExpectedFolder = Join-Path -Path $PSScriptRoot -ChildPath 'fixtures/contoso/raw/Purview'
    $script:FakeModules = Join-Path -Path $PSScriptRoot -ChildPath 'fixtures/modules'

    if (-not (($env:PSModulePath -split [System.IO.Path]::PathSeparator) -contains $script:FakeModules)) {
        $env:PSModulePath = $script:FakeModules + [System.IO.Path]::PathSeparator + $env:PSModulePath
    }
    Import-Module -Name (Join-Path -Path $script:RepoRoot -ChildPath 'lib/Common.psm1') -Force
    Import-Module -Name (Join-Path -Path $script:RepoRoot -ChildPath 'lib/Purview.psm1') -Force

    function Get-ExoFixture {
        param([string]$Name)
        @(Get-Content -LiteralPath (Join-Path -Path $script:ExoData -ChildPath ($Name + '.json')) -Raw | ConvertFrom-Json)
    }

    function Get-PurviewRunResult {
        param([string]$Name, [string]$Fail = '', [switch]$BrowserAuth)
        $runFolder = Join-Path -Path $TestDrive -ChildPath $Name
        $log = Join-Path -Path $TestDrive -ChildPath ($Name + '.exo.log')
        $env:PURVIEW_DISCOVERY_FAKE_EXO_DATA = $script:ExoData
        $env:PURVIEW_DISCOVERY_FAKE_EXO_LOG = $log
        $env:PURVIEW_DISCOVERY_FAKE_EXO_FAIL = $Fail
        $arguments = @{ OutputPath = $runFolder; TenantName = 'contoso'; AdminUpn = 'admin@contoso.com' }
        if ($BrowserAuth) { $arguments['BrowserAuth'] = $true }
        $output = & "$PSScriptRoot/../collectors/Purview.ps1" @arguments *>&1 | Out-String
        $calls = @()
        if (Test-Path -LiteralPath $log) { $calls = @(Get-Content -LiteralPath $log | ForEach-Object { $_ | ConvertFrom-Json }) }
        [pscustomobject]@{
            RunFolder = $runFolder
            Raw       = Join-Path -Path $runFolder -ChildPath 'raw/Purview'
            Output    = $output
            Calls     = $calls
            Status    = (Get-Content -LiteralPath (Join-Path -Path $runFolder -ChildPath 'status/Purview.json') -Raw | ConvertFrom-Json)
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

    function Get-TestLabel {
        param([string]$Guid, [string]$DisplayName, [string]$Name = '', [string]$ParentId = $null, [object[]]$LabelActions = @(), [hashtable]$Extra = @{})
        $label = [ordered]@{ Guid = $Guid; ImmutableId = $Guid; DisplayName = $DisplayName; Name = $Name; ParentId = $ParentId; Priority = 0; LabelActions = $LabelActions; Settings = @() }
        foreach ($key in $Extra.Keys) { $label[$key] = $Extra[$key] }
        [pscustomobject]$label
    }

    $script:Labels = Get-ExoFixture -Name 'Label'
    $script:Lookup = Get-LabelLookup -Labels $script:Labels
    $script:LabelRows = @(ConvertTo-LabelRow -Labels $script:Labels -Lookup $script:Lookup)
}

AfterAll {
    foreach ($name in @('PURVIEW_DISCOVERY_FAKE_EXO_DATA', 'PURVIEW_DISCOVERY_FAKE_EXO_LOG', 'PURVIEW_DISCOVERY_FAKE_EXO_FAIL')) {
        [Environment]::SetEnvironmentVariable($name, $null)
    }
}

Describe 'Settings parsing' {
    It 'reads the [key, value] string form, with commas inside the value' {
        $table = ConvertTo-SettingTable -InputObject @('[Mandatory, true]', '[customurl, https://contoso.com/a, b]', 'not a setting')
        $table['mandatory'] | Should -BeExactly 'true'
        $table['customurl'] | Should -BeExactly 'https://contoso.com/a, b'
        $table.Count | Should -Be 2
    }

    It 'reads KeyValuePair objects, Key/Value objects, and Key/Value hashtables' {
        $pair = New-Object -TypeName 'System.Collections.Generic.KeyValuePair[string,string]' -ArgumentList 'defaultlabelid', 'abc'
        $table = ConvertTo-SettingTable -InputObject @($pair, [pscustomobject]@{ Key = 'Mandatory'; Value = $true }, @{ Key = 'outlookdefaultlabel'; Value = 'None' })
        $table['defaultlabelid'] | Should -BeExactly 'abc'
        $table['mandatory'] | Should -BeExactly 'True'
        $table['outlookdefaultlabel'] | Should -BeExactly 'None'
    }

    It 'reads a plain dictionary of settings' {
        $table = ConvertTo-SettingTable -InputObject @{ RequireDowngradeJustification = 'true'; Mandatory = 'false' }
        $table['requiredowngradejustification'] | Should -BeExactly 'true'
        $table['mandatory'] | Should -BeExactly 'false'
    }

    It 'returns an empty table for null' {
        (ConvertTo-SettingTable -InputObject $null).Count | Should -Be 0
    }
}

Describe 'Label actions and encryption' {
    It 'parses JSON label actions and keeps an unparsed entry' {
        $actions = @(ConvertFrom-LabelAction -InputObject @('{"Type":"Encrypt","Settings":[{"Key":"ProtectionType","Value":"template"}]}', '{broken'))
        $actions[0].Type | Should -Be 'encrypt'
        $actions[0].Settings['protectiontype'] | Should -Be 'template'
        $actions[1].Type | Should -Be '(unparsed)'
        $actions[1].Raw | Should -Be '{broken'
    }

    It 'parses rights in JSON, identity:rights text, and object forms' {
        @(ConvertFrom-RightsDefinition -InputObject '[{"Identity":"contoso.com","Rights":"VIEW,EDIT"}]').Identity | Should -Be 'contoso.com'
        $text = @(ConvertFrom-RightsDefinition -InputObject 'megan.bowen@contoso.com:VIEW,EDIT;contoso.com:VIEW')
        $text.Identity | Should -Be @('megan.bowen@contoso.com', 'contoso.com')
        $text[0].Rights | Should -Be 'VIEW,EDIT'
        @(ConvertFrom-RightsDefinition -InputObject @([pscustomobject]@{ Identity = 'hc-falcon@contoso.com'; Rights = @('VIEW', 'EDIT') }))[0].Rights | Should -Be 'VIEW,EDIT'
    }

    It 'reports template, user-defined, and legacy owner encryption from the fixtures' {
        $hc = $script:LabelRows | Where-Object { $_.Path -eq 'Highly Confidential/All Employees' }
        $hc.EncryptionType | Should -Be 'Template'
        $hc.HasLegacyOwnerEntry | Should -BeTrue
        ($script:LabelRows | Where-Object { $_.Path -eq 'Confidential/Trusted People' }).EncryptionType | Should -Be 'UserDefined'
        ($script:LabelRows | Where-Object { $_.Path -eq 'Highly Confidential/Project Falcon' }).OfflineAccessDays | Should -Be '7'
        @($script:LabelRows | Where-Object { $_.HasLegacyOwnerEntry }).Count | Should -Be 1
    }

    It 'treats a disabled encrypt action, and a label that removes protection, as no encryption' {
        $disabled = Get-TestLabel -Guid '7e57c0de-1abe-4000-8000-0000000000a1' -DisplayName 'A' -LabelActions @('{"Type":"encrypt","Settings":[{"Key":"disabled","Value":"true"},{"Key":"protectiontype","Value":"template"}]}')
        (Get-LabelEncryption -Label $disabled).HasEncryption | Should -BeFalse
        $remove = Get-TestLabel -Guid '7e57c0de-1abe-4000-8000-0000000000a2' -DisplayName 'B' -LabelActions @('{"Type":"encrypt","Settings":[{"Key":"protectiontype","Value":"removeprotection"}]}')
        $result = Get-LabelEncryption -Label $remove
        $result.EncryptionType | Should -Be 'None'
        $result.RemovesProtection | Should -BeTrue
    }

    It 'falls back to Encryption* properties when there are no label actions' {
        $label = Get-TestLabel -Guid '7e57c0de-1abe-4000-8000-0000000000a3' -DisplayName 'C' -Extra @{
            EncryptionEnabled = 'True'; EncryptionProtectionType = 'Template'; EncryptionRightsDefinitions = 'contoso.com:VIEW;IPC_USER_ID_OWNER:OWNER'
            ApplyContentMarkingHeaderText = 'INTERNAL'
        }
        $result = Get-LabelEncryption -Label $label
        $result.EncryptionType | Should -Be 'Template'
        $result.HasLegacyOwnerEntry | Should -BeTrue
        (Get-LabelMarking -Label $label).HeaderText | Should -Be 'INTERNAL'
    }

    It 'calls encryption with rights but no protection type Template' {
        $label = Get-TestLabel -Guid '7e57c0de-1abe-4000-8000-0000000000a4' -DisplayName 'D' -LabelActions @('{"Type":"encrypt","Settings":[{"Key":"rightsdefinitions","Value":"[{\"Identity\":\"contoso.com\",\"Rights\":\"VIEW\"}]"}]}')
        (Get-LabelEncryption -Label $label).EncryptionType | Should -Be 'Template'
    }

    It 'returns no marking text for a disabled marking action' {
        $label = Get-TestLabel -Guid '7e57c0de-1abe-4000-8000-0000000000a5' -DisplayName 'E' -LabelActions @('{"Type":"applycontentmarkingfooter","Settings":[{"Key":"disabled","Value":"true"},{"Key":"text","Value":"OLD"}]}')
        (Get-LabelMarking -Label $label).FooterText | Should -Be ''
    }
}

Describe 'Label paths and references' {
    It 'gives duplicate sub-label names under different parents their own path and GUID' {
        $allEmployees = @($script:LabelRows | Where-Object { $_.DisplayName -eq 'All Employees' })
        $allEmployees.Count | Should -Be 3
        @($allEmployees.Path) | Should -Be @('General/All Employees', 'Confidential/All Employees', 'Highly Confidential/All Employees')
        @($allEmployees.Guid | Sort-Object -Unique).Count | Should -Be 3
        @($script:LabelRows | Where-Object { $_.DisplayName -eq 'Anyone (unrestricted)' }).Path | Should -Be @('General/Anyone (unrestricted)', 'Confidential/Anyone (unrestricted)')
    }

    It 'resolves a parent referenced by its ImmutableId' {
        ($script:LabelRows | Where-Object { $_.Name -eq 'HC_ProjectFalcon' }).ParentPath | Should -Be 'Highly Confidential (7e57c0de-1abe-4000-8000-000000000009)'
    }

    It 'marks parents from their children and from the isparent setting' {
        @($script:LabelRows | Where-Object { $_.IsParent }).Path | Should -Be @('General', 'Confidential', 'Highly Confidential')
    }

    It 'resolves GUIDs, ImmutableIds, and unique names, and refuses ambiguous names' {
        ConvertTo-LabelReferenceText -Lookup $script:Lookup -Reference '{7E57C0DE-1ABE-4000-8000-000000000007}' | Should -Be 'Confidential/All Employees (7e57c0de-1abe-4000-8000-000000000007)'
        ConvertTo-LabelReferenceText -Lookup $script:Lookup -Reference '7e57c0de-1a1d-4000-8000-000000000010' | Should -Be 'Highly Confidential/All Employees (7e57c0de-1abe-4000-8000-000000000010)'
        ConvertTo-LabelReferenceText -Lookup $script:Lookup -Reference 'HC_ProjectFalcon' | Should -Be 'Highly Confidential/Project Falcon (7e57c0de-1abe-4000-8000-000000000011)'
        ConvertTo-LabelReferenceText -Lookup $script:Lookup -Reference 'All Employees' | Should -Be 'Ambiguous label name (All Employees)'
        ConvertTo-LabelReferenceText -Lookup $script:Lookup -Reference '7e57c0de-1abe-4000-8000-0000000000ff' | Should -Be 'Unknown label (7e57c0de-1abe-4000-8000-0000000000ff)'
        ConvertTo-LabelReferenceText -Lookup $script:Lookup -Reference 'None' | Should -Be 'None'
    }

    It 'sorts label rows by priority' {
        @($script:LabelRows.Priority) | Should -Be @(0..11)
    }
}

Describe 'Label policies and settings' {
    BeforeAll {
        $script:Policies = Get-ExoFixture -Name 'LabelPolicy'
        $script:SettingRows = @(ConvertTo-LabelPolicySettingRow -Policies $script:Policies -Lookup $script:Lookup)
    }

    It 'lists policy labels as paths' {
        $row = ConvertTo-LabelPolicyRow -Policies $script:Policies -Lookup $script:Lookup | Select-Object -First 1
        $row.LabelCount | Should -Be 11
        $row.Labels | Should -BeLike 'Public (7e57c0de-1abe-4000-8000-000000000001); General (*'
        $row.ExchangeLocation | Should -Be 'All'
    }

    It 'resolves the default label to a sub-label path' {
        ($script:SettingRows | Where-Object { $_.Policy -eq 'Global sensitivity label policy' -and $_.Key -eq 'defaultlabelid' }).ResolvedLabel | Should -Be 'General/All Employees (7e57c0de-1abe-4000-8000-000000000004)'
    }

    It 'adds highlighted keys the policy does not set, with Present false' {
        $missing = @($script:SettingRows | Where-Object { $_.Policy -eq 'Executives label policy' -and -not $_.Present })
        @($missing.Key) | Should -Be @('outlookdefaultlabel', 'teamworkdefaultlabelid', 'siteandgroupdefaultlabelid', 'disablemandatoryinoutlook')
        @($missing | Where-Object { -not $_.IsHighlighted }).Count | Should -Be 0
    }

    It 'puts highlighted keys first, then the rest in name order' {
        $keys = @($script:SettingRows | Where-Object { $_.Policy -eq 'Global sensitivity label policy' } | ForEach-Object { $_.Key })
        $keys[0..6] | Should -Be @('mandatory', 'defaultlabelid', 'requiredowngradejustification', 'outlookdefaultlabel', 'teamworkdefaultlabelid', 'siteandgroupdefaultlabelid', 'disablemandatoryinoutlook')
        $keys[7..9] | Should -Be @('attachmentaction', 'customurl', 'powerbimandatory')
    }

    It 'adds AdvancedSettings keys that Settings does not have' {
        $policy = [pscustomobject]@{ Name = 'P'; Settings = @('[mandatory, true]'); AdvancedSettings = @{ EnableContainerSupport = 'True'; mandatory = 'false' } }
        $rows = @(ConvertTo-LabelPolicySettingRow -Policies @($policy) -Lookup $script:Lookup)
        ($rows | Where-Object { $_.Key -eq 'enablecontainersupport' }).Value | Should -Be 'True'
        ($rows | Where-Object { $_.Key -eq 'mandatory' }).Value | Should -Be 'true'
    }
}

Describe 'Sensitive information types in conditions' {
    It 'reads the flat form as remoting returns it (hashtables)' {
        $condition = @(@{ name = 'Credit Card Number'; id = '7e57c0de-5170-4000-8000-000000000001'; mincount = '1'; maxcount = '-1'; confidencelevel = 'High' })
        $text = ConvertTo-SensitiveTypeText -Reference @(Get-SensitiveTypeReference -InputObject $condition)
        $text | Should -Be 'Credit Card Number (min 1, max Any, High)'
    }

    It 'reads the grouped form and skips labels inside groups' {
        $condition = @(@{ operator = 'Or'; groups = @(@{ name = 'Default'; sensitivetypes = @(@{ name = 'ABA Routing Number'; mincount = 1 }); labels = @(@{ name = 'Confidential'; id = '7e57c0de-1abe-4000-8000-000000000005'; type = 'Sensitivity' }) }) })
        @(Get-SensitiveTypeReference -InputObject $condition).Name | Should -Be @('ABA Routing Number')
    }

    It 'reads AdvancedRule JSON from the fixtures' {
        $rule = Get-ExoFixture -Name 'DlpComplianceRule' | Where-Object { $_.Name -eq 'Confidential label in Teams' }
        @(Get-RuleSensitiveType -Rule $rule).Name | Should -Be @('Contoso Project Code')
    }

    It 'returns nothing for a rule with labels only' {
        $rule = Get-ExoFixture -Name 'DlpComplianceRule' | Where-Object { $_.Name -eq 'Block Copilot processing of Highly Confidential' }
        @(Get-RuleSensitiveType -Rule $rule).Count | Should -Be 0
    }

    It 'stops at the depth limit on deeply nested input' {
        $node = @{ name = 'x'; mincount = 1 }
        for ($i = 0; $i -lt 60; $i++) { $node = @{ child = $node } }
        @(Get-SensitiveTypeReference -InputObject $node).Count | Should -Be 0
    }
}

Describe 'DLP' {
    BeforeAll {
        $script:DlpPolicies = Get-ExoFixture -Name 'DlpCompliancePolicy'
        $script:DlpRules = Get-ExoFixture -Name 'DlpComplianceRule'
    }

    It 'finds label references by Guid and by ImmutableId' {
        $rows = @(ConvertTo-DlpRuleLabelCheckRow -Rules $script:DlpRules -Lookup $script:Lookup)
        ($rows | Where-Object { $_.Rule -eq 'Confidential label in Teams' }).ReferencedLabels | Should -Be 'Confidential/All Employees (7e57c0de-1abe-4000-8000-000000000007)'
        ($rows | Where-Object { $_.Rule -eq 'Block Copilot processing of Highly Confidential' }).ReferencedLabels | Should -Be 'Highly Confidential/All Employees (7e57c0de-1abe-4000-8000-000000000010)'
        @($rows | Where-Object { $_.ReferencesLabels }).Count | Should -Be 2
    }

    It 'writes every location property found on any policy as a column' {
        $rows = @(ConvertTo-DlpPolicyRow -Policies $script:DlpPolicies)
        $names = @($rows[0].PSObject.Properties.Name)
        $names | Should -Contain 'TeamsLocation'
        $names | Should -Contain 'EndpointDlpLocation'
        ($rows | Where-Object { $_.Name -eq 'Contoso Confidential label protection' }).TeamsLocation | Should -Be 'All'
    }

    It 'detects the Copilot location' {
        @(ConvertTo-DlpPolicyRow -Policies $script:DlpPolicies | Where-Object { $_.AppliesToCopilot }).Name | Should -Be @('Copilot: Highly Confidential')
    }

    It 'records block, incident report content, and overrides' {
        $rows = @(ConvertTo-DlpRuleRow -Rules $script:DlpRules)
        $card = $rows | Where-Object { $_.Name -eq 'Credit card numbers shared outside' }
        $card.BlockAccess | Should -BeTrue
        $card.IncidentReportContent | Should -Be 'All'
        $card.OverridesAllowed | Should -BeTrue
        ($rows | Where-Object { $_.Name -eq 'Bank account details' }).OverridesAllowed | Should -BeFalse
    }

    It 'normalizes WhenCreated the same way for a DateTime and a string' {
        ConvertTo-DateText -Value '2026-03-01T10:00:00Z' | Should -Be '2026-03-01T10:00:00Z'
        ConvertTo-DateText -Value ([DateTime]::new(2026, 3, 1, 10, 0, 0, [DateTimeKind]::Utc)) | Should -Be '2026-03-01T10:00:00Z'
        ConvertTo-DateText -Value 'not a date' | Should -Be 'not a date'
    }
}

Describe 'Auto-labeling, SITs, retention, audit, IRM, and groups' {
    It 'resolves the auto-labeling label and lists other conditions' {
        (ConvertTo-AutoLabelPolicyRow -Policies (Get-ExoFixture -Name 'AutoSensitivityLabelPolicy') -Lookup $script:Lookup).LabelApplied | Should -Be 'Confidential/All Employees (7e57c0de-1abe-4000-8000-000000000007)'
        (ConvertTo-AutoLabelRuleRow -Rules (Get-ExoFixture -Name 'AutoSensitivityLabelRule')).OtherConditions | Should -Be 'ContentExtensionMatchesWords=docx; xlsx'
    }

    It 'keeps SITs not published by Microsoft, including those with no publisher' {
        $types = @(Get-ExoFixture -Name 'DlpSensitiveInformationType') + @([pscustomobject]@{ Name = 'No publisher'; Publisher = $null })
        @(Select-CustomSensitiveType -SensitiveTypes $types).Name | Should -Be @('Contoso Project Code', 'No publisher')
    }

    It 'resolves the retention rule policy GUID to its name' {
        $rows = @(ConvertTo-RetentionRuleRow -Rules (Get-ExoFixture -Name 'RetentionComplianceRule') -Policies (Get-ExoFixture -Name 'RetentionCompliancePolicy'))
        @($rows.Policy) | Should -Be @('Mailbox retention 7 years', 'Teams chats 1 year')
        $orphan = @(ConvertTo-RetentionRuleRow -Rules @([pscustomobject]@{ Name = 'R'; Policy = '7e57c0de-e100-4000-8000-0000000000ff' }) -Policies @())
        $orphan[0].Policy | Should -Be '7e57c0de-e100-4000-8000-0000000000ff'
    }

    It 'throws when audit or IRM config is empty, so the data point is marked Failed' {
        { ConvertTo-AuditConfigRow -Config @() } | Should -Throw '*returned nothing*'
        { ConvertTo-IrmConfigRow -Config @() } | Should -Throw '*returned nothing*'
    }

    It 'writes member counts and count errors for mail-enabled security groups' {
        $groups = Get-ExoFixture -Name 'DistributionGroup'
        $rows = @(ConvertTo-MailSecurityGroupRow -Groups $groups -MemberCount @{ '7e57c0de-6000-4000-8000-000000000101' = 3; '7e57c0de-6000-4000-8000-000000000103' = 'not found' })
        ($rows | Where-Object { $_.Name -eq 'Project Falcon HC' }).MemberCount | Should -Be 3
        ($rows | Where-Object { $_.Name -eq 'Retired Group' }).MemberCountError | Should -Be 'not found'
        ($rows | Where-Object { $_.Name -eq 'Finance Leadership' }).MemberCount | Should -BeNullOrEmpty
    }
}

Describe 'Purview collector against the fake Exchange module' {
    BeforeAll {
        $script:Run = Get-PurviewRunResult -Name 'full'
    }

    It 'finishes with Success and every data point successful' {
        $script:Run.Status.Result | Should -Be 'Success'
        @($script:Run.Status.DataPoints | Where-Object { $_.Result -ne 'Success' }).Count | Should -Be 0
        @($script:Run.Status.DataPoints).Count | Should -Be 30
    }

    It 'writes exactly the committed contoso fixture files' {
        $actual = @(Get-ChildItem -LiteralPath $script:Run.Raw -File | Sort-Object -Property Name | ForEach-Object { $_.Name })
        $expected = @(Get-ChildItem -LiteralPath $script:ExpectedFolder -File | Sort-Object -Property Name | ForEach-Object { $_.Name })
        $actual | Should -Be $expected
        foreach ($name in @('Labels.csv', 'Labels_Full.json', 'LabelPolicies.csv', 'LabelPolicySettings.csv', 'DlpPolicies.csv', 'DlpRules.csv', 'DlpRules_Full.json', 'DlpRules_LabelCheck.csv',
                'AutoLabelPolicies.csv', 'AutoLabelRules.csv', 'CustomSITs.csv', 'RetentionPolicies.csv', 'RetentionRules.csv', 'AuditConfig.csv', 'IRMConfig.csv', 'MailEnabledSecurityGroups.csv')) {
            $actual | Should -Contain $name
        }
    }

    It 'matches the committed fixture <File>' -ForEach $script:ExpectedFileCases {
        $actual = Get-NormalizedText -Path (Join-Path -Path $script:Run.Raw -ChildPath $File)
        $actual | Should -BeExactly (Get-NormalizedText -Path (Join-Path -Path $script:ExpectedFolder -ChildPath $File))
    }

    It 'starts <File> with its fixed columns' -ForEach $script:CsvCases {
        $header = @(Import-Csv -LiteralPath (Join-Path -Path $script:ExpectedFolder -ChildPath $File) | Select-Object -First 1)[0].PSObject.Properties.Name
        $columns = Get-PurviewColumn -File $File
        @($header)[0..($columns.Count - 1)] | Should -Be $columns
    }

    It 'reads the audit config in Exchange Online before connecting IPPS' {
        $commands = @($script:Run.Calls | ForEach-Object { $_.Command })
        [array]::IndexOf($commands, 'Get-AdminAuditLogConfig') | Should -BeLessThan ([array]::IndexOf($commands, 'Connect-IPPSSession'))
        (Import-Csv -LiteralPath (Join-Path -Path $script:Run.Raw -ChildPath 'AuditConfig.csv')).UnifiedAuditLogIngestionEnabled | Should -Be 'True'
    }

    It 'connects with the admin UPN, no banner, and WAM by default' {
        foreach ($command in @('Connect-ExchangeOnline', 'Connect-IPPSSession')) {
            $call = @($script:Run.Calls | Where-Object { $_.Command -eq $command })
            $call.Count | Should -Be 1
            $call[0].UserPrincipalName | Should -Be 'admin@contoso.com'
            $call[0].ShowBanner | Should -BeFalse
            $call[0].DisableWAM | Should -BeFalse
        }
    }

    It 'calls only Get, Connect, and Disconnect cmdlets, and disconnects once at the end' {
        @($script:Run.Calls | Where-Object { $_.Command -notmatch '^(Get|Connect|Disconnect)-' }).Count | Should -Be 0
        @($script:Run.Calls | Where-Object { $_.Command -eq 'Disconnect-ExchangeOnline' }).Count | Should -Be 1
        ($script:Run.Calls | Select-Object -Last 1).Command | Should -Be 'Disconnect-ExchangeOnline'
    }

    It 'passes -DisableWAM to both connects with -BrowserAuth' {
        $run = Get-PurviewRunResult -Name 'browser' -BrowserAuth
        @($run.Calls | Where-Object { $_.Command -like 'Connect-*' -and -not $_.DisableWAM }).Count | Should -Be 0
        $run.Status.Result | Should -Be 'Success'
    }
}

Describe 'Purview collector failures' {
    It 'still collects IPPS data when the Exchange Online sign-in fails' {
        $run = Get-PurviewRunResult -Name 'exo-fail' -Fail 'ConnectExchange'
        $run.Status.Result | Should -Be 'Partial'
        Get-DataPointResult -Status $run.Status -Name 'Exchange Online sign-in' | Should -Be 'Failed'
        Get-DataPointResult -Status $run.Status -Name 'Audit config' | Should -Be 'Failed'
        Get-DataPointResult -Status $run.Status -Name 'Labels' | Should -Be 'Success'
        (@($run.Status.DataPoints | Where-Object { $_.Name -eq 'Audit config' })[0]).Error | Should -BeLike 'Skipped*'
        $run.Output | Should -BeLike '*-Section Purview -ResumeFolder*'
    }

    It 'keeps the Exchange data when the IPPS sign-in fails' {
        $run = Get-PurviewRunResult -Name 'ipps-fail' -Fail 'ConnectIPPS'
        $run.Status.Result | Should -Be 'Partial'
        Get-DataPointResult -Status $run.Status -Name 'Audit config' | Should -Be 'Success'
        Get-DataPointResult -Status $run.Status -Name 'DLP rules' | Should -Be 'Failed'
        ($run.Calls | Select-Object -Last 1).Command | Should -Be 'Disconnect-ExchangeOnline'
    }

    It 'marks the section Failed and skips Disconnect when both sign-ins fail' {
        $run = Get-PurviewRunResult -Name 'both-fail' -Fail 'ConnectExchange,ConnectIPPS'
        $run.Status.Result | Should -Be 'Failed'
        @($run.Calls | Where-Object { $_.Command -eq 'Disconnect-ExchangeOnline' }).Count | Should -Be 0
    }

    It 'builds no label-dependent file when Get-Label fails, and still writes DLP files' {
        $run = Get-PurviewRunResult -Name 'label-fail' -Fail 'Get-Label'
        $run.Status.Result | Should -Be 'Partial'
        foreach ($name in @('Labels (raw)', 'Labels', 'Label policies', 'Label policy settings', 'DLP rule label check', 'Auto-labeling policies')) {
            Get-DataPointResult -Status $run.Status -Name $name | Should -Be 'Failed'
        }
        foreach ($name in @('Label policies (raw)', 'DLP policies', 'DLP rules', 'Auto-labeling rules', 'Retention rules')) {
            Get-DataPointResult -Status $run.Status -Name $name | Should -Be 'Success'
        }
        Test-Path -LiteralPath (Join-Path -Path $run.Raw -ChildPath 'DlpRules_LabelCheck.csv') | Should -BeFalse
    }

    It 'continues past a failed DLP rule read' {
        $run = Get-PurviewRunResult -Name 'rule-fail' -Fail 'Get-DlpComplianceRule'
        Get-DataPointResult -Status $run.Status -Name 'DLP rules' | Should -Be 'Failed'
        Get-DataPointResult -Status $run.Status -Name 'DLP rule label check' | Should -Be 'Failed'
        Get-DataPointResult -Status $run.Status -Name 'Retention rules' | Should -Be 'Success'
    }

    It 'takes label policy names from Get-LabelPolicy only: two label policies and one DLP policy, all named differently' {
        # Regression for a live run where a DLP policy name showed up as a label policy setting.
        $data = Join-Path -Path $TestDrive -ChildPath 'exo-names'
        Copy-Item -Path $script:ExoData -Destination $data -Recurse
        $policies = @(Get-ExoFixture -Name 'LabelPolicy')
        $policies[0].Name = 'Alpha label policy'
        $policies[1].Name = 'Bravo label policy'
        # A DLP-type object returned by Get-LabelPolicy must be left out of the label policy files.
        $stray = $policies[0] | ConvertTo-Json -Depth 10 | ConvertFrom-Json
        $stray.Name = 'Charlie DLP object'
        $stray.Type = 'Dlp'
        Set-Content -LiteralPath (Join-Path -Path $data -ChildPath 'LabelPolicy.json') -Value (ConvertTo-Json -InputObject @($policies + $stray) -Depth 10) -Encoding UTF8
        $dlp = @(Get-ExoFixture -Name 'DlpCompliancePolicy') | Select-Object -First 1
        $dlp.Name = 'Delta DLP policy'
        Set-Content -LiteralPath (Join-Path -Path $data -ChildPath 'DlpCompliancePolicy.json') -Value (ConvertTo-Json -InputObject @($dlp) -Depth 10) -Encoding UTF8

        $saved = $script:ExoData
        try {
            $script:ExoData = $data
            $run = Get-PurviewRunResult -Name 'policy-names'
        }
        finally {
            $script:ExoData = $saved
        }
        $settings = @(Import-Csv -LiteralPath (Join-Path -Path $run.Raw -ChildPath 'LabelPolicySettings.csv'))
        @($settings | ForEach-Object { $_.Policy } | Sort-Object -Unique) | Should -Be @('Alpha label policy', 'Bravo label policy')
        @(Import-Csv -LiteralPath (Join-Path -Path $run.Raw -ChildPath 'LabelPolicies.csv') | ForEach-Object { $_.Name }) | Should -Be @('Alpha label policy', 'Bravo label policy')
        (Import-Csv -LiteralPath (Join-Path -Path $run.Raw -ChildPath 'DlpPolicies.csv')).Name | Should -Be 'Delta DLP policy'
        $run.Output | Should -BeLike '*not label policies*Charlie DLP object (Dlp)*'
        # The downgrade setting rows (LBL-005 evidence) name label policies only.
        $downgrade = @($settings | Where-Object { $_.Key -eq 'requiredowngradejustification' })
        @($downgrade | Where-Object { $_.Policy -like '*DLP*' }).Count | Should -Be 0
    }

    It 'records a license error as NotLicensed and marks the file built from it NotLicensed too' {
        $run = Get-PurviewRunResult -Name 'auto-notlicensed' -Fail 'NotLicensed:Get-AutoSensitivityLabelPolicy'
        Get-DataPointResult -Status $run.Status -Name 'Auto-labeling policies (raw)' | Should -Be 'NotLicensed'
        Get-DataPointResult -Status $run.Status -Name 'Auto-labeling policies' | Should -Be 'NotLicensed'
        $run.Status.Result | Should -Be 'Success'
        Test-Path -LiteralPath (Join-Path -Path $run.Raw -ChildPath 'AutoLabelPolicies.csv') | Should -BeFalse
    }

    It 'does not call the auto-labeling cmdlets when Capabilities.csv says auto-labeling is not licensed' {
        $runFolder = Join-Path -Path $TestDrive -ChildPath 'auto-precheck'
        $licensing = Join-Path -Path $runFolder -ChildPath 'raw/Licensing'
        New-Item -Path $licensing -ItemType Directory -Force | Out-Null
        Set-Content -LiteralPath (Join-Path -Path $licensing -ChildPath 'Capabilities.csv') -Encoding UTF8 -Value @(
            '"Capability","Available","UnlockingPlansFound","Skus","LicensedUserCount","PlansInMap","Verified","Description"',
            '"AutoLabeling","False","","","0","MIP_S_CLP2","False","Auto-labeling."'
        )
        $run = Get-PurviewRunResult -Name 'auto-precheck'
        foreach ($name in @('Auto-labeling policies (raw)', 'Auto-labeling policies', 'Auto-labeling rules (raw)', 'Auto-labeling rules')) {
            Get-DataPointResult -Status $run.Status -Name $name | Should -Be 'NotLicensed'
        }
        @($run.Calls | Where-Object { $_.Command -like 'Get-AutoSensitivityLabel*' }).Count | Should -Be 0
        $run.Status.Result | Should -Be 'Success'
        Get-DataPointResult -Status $run.Status -Name 'DLP policies' | Should -Be 'Success'
    }

    It 'records a member count failure without failing the data point' {
        $rows = @(Import-Csv -LiteralPath (Join-Path -Path $script:ExpectedFolder -ChildPath 'MailEnabledSecurityGroups.csv'))
        ($rows | Where-Object { $_.Name -eq 'Retired Group' }).MemberCountError | Should -BeLike '*couldn*t be found*'
    }
}

Describe 'Orchestrator with the real Purview collector' {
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
        $env:PURVIEW_DISCOVERY_FAKE_EXO_DATA = $script:ExoData
        $env:PURVIEW_DISCOVERY_FAKE_EXO_LOG = Join-Path -Path $TestDrive -ChildPath 'orchestrator.exo.log'
        $env:PURVIEW_DISCOVERY_FAKE_EXO_FAIL = ''
        $script:OutputRoot = Join-Path -Path $TestDrive -ChildPath 'orchestrator output'
        $script:OrchestratorOutput = & "$PSScriptRoot/../Invoke-PurviewDiscovery.ps1" -TenantName contoso -AdminUpn admin@contoso.com `
            -OutputRoot $script:OutputRoot -Section Purview -SkipPreflight *>&1 | Out-String
        $script:OrchestratorExit = $LASTEXITCODE
    }

    AfterAll {
        $env:PATH = $script:SavedPath
    }

    It 'runs the collector in a child process and reads its status' {
        $runFolder = @(Get-ChildItem -LiteralPath $script:OutputRoot -Directory)[0].FullName
        $status = Get-Content -LiteralPath (Join-Path -Path $runFolder -ChildPath 'status/Purview.json') -Raw | ConvertFrom-Json
        $status.Result | Should -Be 'Success'
        Test-Path -LiteralPath (Join-Path -Path $runFolder -ChildPath 'raw/Purview/DlpRules_LabelCheck.csv') | Should -BeTrue
        $script:OrchestratorExit | Should -Be 0
        $script:OrchestratorOutput | Should -BeLike '*Purview*Success*'
    }
}
