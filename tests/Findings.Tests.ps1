#Requires -Version 5.1
<#
.SYNOPSIS
    Tests for rules\findings.json, lib\Checks.ps1, and lib\Findings.psm1. No tenant connection.

.DESCRIPTION
    Four fictional contoso run folders drive the rule tests:
      tests\fixtures\contoso                    the collector fixtures (many findings fire)
      tests\fixtures\findings\remediated        a cleaned-up tenant
      tests\fixtures\findings\unconfigured      a tenant with no Purview configuration
      tests\fixtures\findings\variant           the remediated tenant with two regressions
                                                (LBL-008 and DLP-008)
    Each scenario has an exact list of rules that must fire, and every rule must fire in at
    least one scenario and stay quiet in at least one. The evaluator, the named checks, rule
    validation, and the reports have their own unit tests.
#>

BeforeDiscovery {
    $script:RuleCases = @((Get-Content -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath '../rules/findings.json') -Raw | ConvertFrom-Json).rules |
            ForEach-Object { @{ Id = $_.id } })
    $script:ScenarioCases = @(
        @{ Scenario = 'contoso' }
        @{ Scenario = 'remediated' }
        @{ Scenario = 'unconfigured' }
        @{ Scenario = 'variant' }
    )
}

BeforeAll {
    $script:RepoRoot = Split-Path -Path $PSScriptRoot -Parent
    Import-Module -Name (Join-Path -Path $script:RepoRoot -ChildPath 'lib/Common.psm1') -Force
    Import-Module -Name (Join-Path -Path $script:RepoRoot -ChildPath 'lib/Findings.psm1') -Force
    Import-Module -Name (Join-Path -Path $PSScriptRoot -ChildPath 'helpers/Guardrails.psm1') -Force
    $script:RulesPath = Join-Path -Path $script:RepoRoot -ChildPath 'rules/findings.json'
    $script:TemplatePath = Join-Path -Path $script:RepoRoot -ChildPath 'templates/Findings.md.template'
    $script:ExpectedFolder = Join-Path -Path $PSScriptRoot -ChildPath 'fixtures/findings/expected/contoso'

    $script:ScenarioFolders = @{
        contoso      = Join-Path -Path $PSScriptRoot -ChildPath 'fixtures/contoso'
        remediated   = Join-Path -Path $PSScriptRoot -ChildPath 'fixtures/findings/remediated'
        unconfigured = Join-Path -Path $PSScriptRoot -ChildPath 'fixtures/findings/unconfigured'
        variant      = Join-Path -Path $PSScriptRoot -ChildPath 'fixtures/findings/variant'
    }
    $script:ExpectedFired = @{
        contoso      = @('DLP-002', 'DLP-004', 'DLP-007', 'DLP-008', 'DLP-009', 'DLP-010', 'DLP-011', 'ID-001',
            'LBL-001', 'LBL-002', 'LBL-003', 'LBL-004', 'LBL-005', 'LBL-007', 'LBL-009', 'LBL-010', 'LBL-011', 'LIC-002', 'LIC-003', 'LIC-004',
            'SPO-001', 'SPO-002', 'SPO-003', 'SPO-004', 'SPO-005', 'SPO-006', 'SPO-007', 'SPO-008', 'SPO-010', 'SPO-011', 'SPO-012',
            'SPO-013', 'SPO-014', 'SPO-015', 'SAM-001', 'SAM-002', 'SAM-003')
        remediated   = @('DLP-007')
        unconfigured = @('AUD-001', 'DLP-001', 'DLP-003', 'DLP-005', 'DLP-006', 'DLP-010', 'DLP-011', 'DLP-012', 'IRM-001', 'LBL-006', 'LIC-001',
            'RET-001', 'RET-002', 'SPO-002', 'SPO-009')
        variant      = @('DLP-007', 'DLP-008', 'LBL-008')
    }
    $script:Results = @{}
    foreach ($name in $script:ScenarioFolders.Keys) {
        $script:Results[$name] = @(Get-FindingResult -RunFolder $script:ScenarioFolders[$name] -RulesPath $script:RulesPath)
    }

    function Get-Row {
        param([hashtable]$Values)
        [pscustomobject]$Values
    }

    function Get-Source {
        param([string]$Name, [object[]]$Rows, [string[]]$Columns)
        if (-not $Columns) {
            $Columns = @()
            if (@($Rows).Count -gt 0) { $Columns = @($Rows[0].PSObject.Properties.Name) }
        }
        [pscustomobject]@{ Source = $Name; Path = ''; Found = $true; Rows = @($Rows); Columns = [string[]]$Columns; Reason = '' }
    }

    function Get-Clause {
        param([string]$Expression)
        (ConvertFrom-CheckExpression -Expression $Expression).Groups[0][0]
    }

    function Test-Row {
        param([string]$Expression, [hashtable]$Values)
        Test-CheckExpression -Row ([pscustomobject]$Values) -Expression (ConvertFrom-CheckExpression -Expression $Expression)
    }

    function Get-RulesFileResult {
        param([object[]]$Rules, [string]$RunFolder = $script:ScenarioFolders['contoso'])
        $path = Join-Path -Path $TestDrive -ChildPath ('rules-{0}.json' -f [guid]::NewGuid().ToString('N'))
        [System.IO.File]::WriteAllText($path, (ConvertTo-Json -InputObject @{ rules = @($Rules) } -Depth 10))
        @(Get-FindingResult -RunFolder $RunFolder -RulesPath $path)
    }

    function Get-EvidenceText {
        param($Result)
        @($Result.Evidence | ForEach-Object { ConvertTo-EvidenceText -Evidence $_ })
    }

    function Get-ById {
        param([string]$Scenario, [string]$Id)
        @($script:Results[$Scenario] | Where-Object { $_.Id -eq $Id })[0]
    }

    function Get-ScenarioCopy {
        param([string]$Name, [string]$From = $script:ScenarioFolders['contoso'])
        $run = Join-Path -Path $TestDrive -ChildPath $Name
        New-Item -ItemType Directory -Path $run -Force | Out-Null
        Copy-Item -LiteralPath (Join-Path -Path $From -ChildPath 'raw') -Destination $run -Recurse
        $run
    }

    function Get-BaseRule {
        param([hashtable]$Values)
        $rule = [ordered]@{ id = 'TST-001'; title = 'Test rule'; severity = 'Low'; area = 'SharePoint'; effort = 'Quick'; source = 'SharePoint/SPOTenant.csv'; check = 'EnableAIPIntegration -eq $false'; impact = 'i'; fix = 'f'; phase = 'p' }
        foreach ($key in $Values.Keys) {
            if ($null -eq $Values[$key]) { $rule.Remove($key) } else { $rule[$key] = $Values[$key] }
        }
        [pscustomobject]$rule
    }
}

Describe 'Rules file' {
    BeforeAll {
        $script:Rules = @(Get-FindingRule -Path $script:RulesPath)
    }

    It 'loads every rule without an error' {
        @($script:Rules | Where-Object { $_.LoadError } | ForEach-Object { '{0}: {1}' -f $_.Id, $_.LoadError }) | Should -BeNullOrEmpty
    }

    It 'has every rule from CLAUDE.md with its severity' {
        $expected = [ordered]@{
            'LIC-001' = 'Medium'; 'LIC-002' = 'Medium'; 'LIC-003' = 'High'; 'LIC-004' = 'Info'; 'AUD-001' = 'High'
            'LBL-001' = 'Info'; 'LBL-002' = 'Medium'; 'LBL-003' = 'Low'; 'LBL-004' = 'Info'; 'LBL-005' = 'Low'; 'LBL-006' = 'Info'; 'LBL-007' = 'Medium'
            'LBL-008' = 'Medium'; 'LBL-009' = 'Low'; 'LBL-010' = 'Info'; 'LBL-011' = 'Low'
            'DLP-001' = 'High'; 'DLP-002' = 'Medium'; 'DLP-003' = 'High'; 'DLP-004' = 'High'; 'DLP-005' = 'Medium'; 'DLP-006' = 'Medium'; 'DLP-007' = 'Info'
            'DLP-008' = 'Medium'; 'DLP-009' = 'Medium'; 'DLP-010' = 'High'; 'DLP-011' = 'High'; 'DLP-012' = 'Medium'
            'SPO-001' = 'High'; 'SPO-002' = 'High'; 'SPO-003' = 'High'; 'SPO-004' = 'Medium'; 'SPO-005' = 'Medium'; 'SPO-006' = 'Medium'
            'SPO-007' = 'High'; 'SPO-008' = 'Medium'; 'SPO-009' = 'Info'; 'SPO-010' = 'High'; 'SPO-011' = 'Medium'; 'SPO-012' = 'Low'
            'SPO-013' = 'High'; 'SPO-014' = 'Medium'; 'SPO-015' = 'Info'
            'RET-001' = 'Medium'; 'RET-002' = 'Low'; 'IRM-001' = 'High'; 'ID-001' = 'High'
            'SAM-001' = 'High'; 'SAM-002' = 'High'; 'SAM-003' = 'Medium'
        }
        @($script:Rules | ForEach-Object { $_.Id } | Sort-Object) | Should -Be @($expected.Keys | Sort-Object)
        foreach ($id in $expected.Keys) {
            (@($script:Rules | Where-Object { $_.Id -eq $id })[0]).Severity | Should -Be $expected[$id] -Because $id
        }
    }

    It 'keeps every rule in plain language: a short title, and a one-sentence impact and fix' {
        $problems = foreach ($rule in $script:Rules) {
            if (@($rule.Title -split '\s+' | Where-Object { $_ }).Count -gt 8) { '{0}: title over 8 words' -f $rule.Id }
            foreach ($field in @('Impact', 'Fix')) {
                $text = [string]$rule.$field
                if (@($text -split '\s+' | Where-Object { $_ }).Count -gt 25) { '{0}: {1} over 25 words' -f $rule.Id, $field }
                # One sentence: no sentence end followed by a capital, except after an initial such as U.S.
                if ($text -match '(?<![A-Z])[.!?]\s+[A-Z]') { '{0}: {1} has more than one sentence' -f $rule.Id, $field }
                if (-not $text.EndsWith('.')) { '{0}: {1} does not end with a full stop' -f $rule.Id, $field }
                if ($text -match '(Set|New|Remove|Enable|Disable|Add)-[A-Z][A-Za-z]+') { '{0}: {1} has a cmdlet; it belongs in command' -f $rule.Id, $field }
            }
            if (-not $rule.Found) { '{0}: no found text' -f $rule.Id }
            if (-not $rule.Pass) { '{0}: no pass text' -f $rule.Id }
        }
        @($problems) | Should -BeNullOrEmpty
    }

    It 'never names another rule in its text, since the client workbook shows no rule IDs' {
        foreach ($rule in $script:Rules) {
            foreach ($text in @($rule.Title, $rule.Found, $rule.Pass, $rule.Impact, $rule.Fix)) {
                [string]$text | Should -Not -Match '\b[A-Z]{2,5}-[0-9]{3}\b' -Because $rule.Id
            }
        }
    }

    It 'uses only the fixed areas and efforts, and capabilities from the license map' {
        $areas = @('Licensing', 'Audit', 'Labels', 'DLP', 'SharePoint', 'Retention', 'Identity')
        $efforts = @('Quick', 'Moderate', 'Project')
        $capabilities = @(Get-LicenseMap | ForEach-Object { $_.Name })
        foreach ($rule in $script:Rules) {
            $areas | Should -Contain $rule.Area -Because $rule.Id
            $efforts | Should -Contain $rule.Effort -Because $rule.Id
            if ($rule.Capability) { $capabilities | Should -Contain $rule.Capability -Because $rule.Id }
        }
        (@($script:Rules | Where-Object { $_.Id -eq 'DLP-006' })[0]).Capability | Should -Be 'CopilotDlp'
        (@($script:Rules | Where-Object { $_.Id -eq 'LBL-006' })[0]).Capability | Should -Be 'AutoLabeling'
    }

    It 'keeps the SPO-010 keyword list in the rules file' {
        $keywords = @((@($script:Rules | Where-Object { $_.Id -eq 'SPO-010' })[0]).Parameters.keywords)
        foreach ($word in @('HR', 'Finance', 'Exec', 'Legal', 'Contract', 'Payroll', 'Budget')) { $keywords | Should -Contain $word }
    }

    It 'lists exactly the Test- functions defined in lib/Checks.ps1, each with a dispatch case' {
        $tokens = $null
        $parseErrors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path -Path $script:RepoRoot -ChildPath 'lib/Checks.ps1'), [ref]$tokens, [ref]$parseErrors)
        $defined = @($ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true) |
                ForEach-Object { $_.Name } | Where-Object { $_ -like 'Test-*' } | Sort-Object)
        @(Get-CheckFunctionName | Sort-Object) | Should -Be $defined
        $switch = @($ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.SwitchStatementAst] }, $true))[0]
        @($switch.Clauses | ForEach-Object { $_.Item1.Value } | Sort-Object) | Should -Be $defined
    }

    It 'contains no em dash' {
        @(Get-EmDashMatch -Path $script:RulesPath -IncludeEscapes) | Should -BeNullOrEmpty
    }
}

Describe 'Rules against the contoso scenarios' {
    It 'fires exactly the expected rules in <Scenario>' -ForEach $script:ScenarioCases {
        $fired = @($script:Results[$Scenario] | Where-Object { $_.Status -eq 'Fired' } | ForEach-Object { $_.Id } | Sort-Object)
        $fired | Should -Be @($script:ExpectedFired[$Scenario] | Sort-Object)
    }

    It 'evaluates every rule in <Scenario> with no error or missing data' -ForEach $script:ScenarioCases {
        # The unconfigured scenario has no imported SharePoint Advanced Management reports.
        $results = @($script:Results[$Scenario] | Where-Object { -not ($Scenario -eq 'unconfigured' -and $_.Source -like 'raw/Imports/*') })
        @($results | Where-Object { $_.Status -ne 'Fired' -and $_.Status -ne 'NotFired' } | ForEach-Object { '{0}: {1}' -f $_.Id, $_.Detail }) | Should -BeNullOrEmpty
    }

    It 'shows imported-report rules as Not checked, never passed, when no report was imported' {
        $imported = @($script:Results['unconfigured'] | Where-Object { $_.Source -like 'raw/Imports/*' })
        @($imported | ForEach-Object { $_.Id } | Sort-Object) | Should -Be @('SAM-001', 'SAM-002', 'SAM-003')
        foreach ($item in $imported) {
            $item.Status | Should -Be 'NotEvaluated' -Because $item.Id
            $item.DisplayStatus | Should -Be 'Not checked' -Because $item.Id
            $item.Detail | Should -BeLike '*was not imported*Imports\SharePointAdvancedManagement\*-ReportOnly*' -Because $item.Id
        }
    }

    It '<Id> fires in at least one scenario and does not fire in at least one' -ForEach $script:RuleCases {
        $statuses = foreach ($name in $script:Results.Keys) { (@($script:Results[$name] | Where-Object { $_.Id -eq $Id })[0]).Status }
        @($statuses) | Should -Contain 'Fired'
        @($statuses) | Should -Contain 'NotFired'
    }

    It 'gives every fired finding evidence from the data' {
        foreach ($name in $script:Results.Keys) {
            @($script:Results[$name] | Where-Object { $_.Status -eq 'Fired' -and @($_.Evidence).Count -eq 0 } | ForEach-Object { $_.Id }) | Should -BeNullOrEmpty -Because $name
        }
    }

    It 'pulls evidence values from the contoso data' {
        $byId = @{}
        foreach ($item in $script:Results['contoso']) { $byId[$item.Id] = $item }
        (Get-EvidenceText -Result $byId['SPO-001']) | Should -Contain 'EnableAIPIntegration: False'
        (Get-EvidenceText -Result $byId['LIC-003']) -join ' ' | Should -BeLike '*alex.wilber@contoso.com*'
        (Get-EvidenceText -Result $byId['LBL-007']) -join ' ' | Should -BeLike '*Highly Confidential/All Employees*megan.bowen@contoso.com*'
        (Get-EvidenceText -Result $byId['LBL-007']) -join ' ' | Should -Not -BeLike '*hc-falcon*'
        (Get-EvidenceText -Result $byId['SPO-010']) -join ' ' | Should -Not -BeLike '*ExecLeadership*'
        @(Get-EvidenceText -Result $byId['LIC-004'])[0] | Should -BeLike 'INFORMATION_PROTECTION_COMPLIANCE: 10 purchased*3 assigned*'
        @($byId['DLP-004'].Evidence).Count | Should -Be 1
        $byId['LIC-002'].Evidence[0].Item | Should -BeLike '*@contoso*'
    }

    It 'writes the found text from the evidence, with plural and singular words' {
        (Get-ById -Scenario 'contoso' -Id 'SPO-011').Found | Should -BeExactly '2 sites with no site owner and no group owner.'
        (Get-ById -Scenario 'contoso' -Id 'SPO-014').Found | Should -BeExactly '1 Public group site.'
        (Get-ById -Scenario 'contoso' -Id 'LBL-010').Found | Should -BeExactly '1 label policy with no mandatory labeling and no default label.'
        (Get-ById -Scenario 'contoso' -Id 'SPO-003').Found | Should -BeExactly 'Default link: AnonymousAccess, permission Edit.'
        (Get-ById -Scenario 'contoso' -Id 'LBL-001').Found | Should -BeLike '11 labels published (7 sub-labels)*'
        (Get-ById -Scenario 'remediated' -Id 'SPO-011').Found | Should -BeNullOrEmpty
    }

    It 'shows status in plain words' {
        (Get-ById -Scenario 'contoso' -Id 'SPO-001').DisplayStatus | Should -Be 'Issue'
        (Get-ById -Scenario 'remediated' -Id 'SPO-001').DisplayStatus | Should -Be 'Pass'
        Get-FindingDisplayStatus -Status 'NotLicensed' | Should -Be 'Not licensed'
        Get-FindingDisplayStatus -Status 'NotEvaluated' | Should -Be 'Not checked'
        Get-FindingDisplayStatus -Status 'Error' | Should -Be 'Not checked'
    }

    It 'gives a match none rule on an empty file one evidence line naming the file' {
        (Get-EvidenceText -Result (Get-ById -Scenario 'unconfigured' -Id 'DLP-001')) | Should -Be @('raw/Purview/DlpPolicies.csv: No rows')
    }

    It 'sorts results by severity, then id' {
        $ids = @($script:Results['contoso'] | ForEach-Object { '{0}|{1}' -f (Get-SeverityRank -Severity $_.Severity), $_.Id })
        $ids | Should -Be @($ids | Sort-Object)
    }
}

Describe 'Check expressions' {
    It 'parses -and and -or with -and binding tighter' {
        $parsed = ConvertFrom-CheckExpression -Expression "A -eq 'x' -and B -eq 1 -or C -eq `$true"
        $parsed.Groups.Count | Should -Be 2
        @($parsed.Groups[0]).Count | Should -Be 2
        @($parsed.Columns) | Should -Be @('A', 'B', 'C')
        Test-Row -Expression "A -eq 'x' -and B -eq 1 -or C -eq `$true" -Values @{ A = 'y'; B = '1'; C = 'True' } | Should -BeTrue
        Test-Row -Expression "A -eq 'x' -and B -eq 1 -or C -eq `$true" -Values @{ A = 'x'; B = '2'; C = 'False' } | Should -BeFalse
    }

    It 'reads quoted text literally, including doubled single quotes' {
        (Get-Clause -Expression "Name -eq 'O''Brien'").Value | Should -BeExactly "O'Brien"
        (Get-Clause -Expression 'Name -eq "a -or b"').Value | Should -BeExactly 'a -or b'
        (ConvertFrom-CheckExpression -Expression 'Name -eq "a -or b"').Groups.Count | Should -Be 1
    }

    It 'refuses <Text>' -ForEach @(
        @{ Text = '' }
        @{ Text = 'EnableAIPIntegration' }
        @{ Text = 'EnableAIPIntegration -eq $false; Remove-Item x' }
        @{ Text = 'EnableAIPIntegration -eq $false | Out-File x' }
        @{ Text = 'EnableAIPIntegration -eq $(Get-Date)' }
        @{ Text = 'EnableAIPIntegration -eq (Get-Date)' }
        @{ Text = 'EnableAIPIntegration -eq $env:PATH' }
        @{ Text = 'EnableAIPIntegration -match ".*"' }
        @{ Text = 'EnableAIPIntegration -eq bare' }
        @{ Text = 'EnableAIPIntegration -gt $true' }
        @{ Text = "Name -gt 'b'" }
        @{ Text = 'Count -like 5' }
        @{ Text = 'A -eq 1 -and' }
        @{ Text = 'A -eq 1 -xor B -eq 2' }
        @{ Text = '(A -eq 1)' }
    ) {
        { ConvertFrom-CheckExpression -Expression $Text } | Should -Throw
    }

    It 'compares booleans as booleans and never matches a cell that is not one' {
        Test-Row -Expression 'X -eq $false' -Values @{ X = 'False' } | Should -BeTrue
        Test-Row -Expression 'X -eq $false' -Values @{ X = 'false' } | Should -BeTrue
        Test-Row -Expression 'X -eq $false' -Values @{ X = '' } | Should -BeFalse
        Test-Row -Expression 'X -eq $false' -Values @{ X = 'maybe' } | Should -BeFalse
        Test-Row -Expression 'X -ne $true' -Values @{ X = '' } | Should -BeTrue
    }

    It 'compares numbers as numbers, and a cell that is not a number fails all but -ne' {
        Test-Row -Expression 'X -gt 30' -Values @{ X = '60' } | Should -BeTrue
        Test-Row -Expression 'X -gt 30' -Values @{ X = '30' } | Should -BeFalse
        Test-Row -Expression 'X -ge 30' -Values @{ X = '30' } | Should -BeTrue
        Test-Row -Expression 'X -le 0' -Values @{ X = '-1' } | Should -BeTrue
        Test-Row -Expression 'X -lt 10' -Values @{ X = '9.5' } | Should -BeTrue
        Test-Row -Expression 'X -gt 30' -Values @{ X = '' } | Should -BeFalse
        Test-Row -Expression 'X -le 0' -Values @{ X = 'none' } | Should -BeFalse
        Test-Row -Expression 'X -ne 5' -Values @{ X = 'none' } | Should -BeTrue
    }

    It 'treats $null as empty, and a missing column as empty' {
        Test-Row -Expression 'X -eq $null' -Values @{ X = '  ' } | Should -BeTrue
        Test-Row -Expression 'Missing -eq $null' -Values @{ X = '1' } | Should -BeTrue
        Test-Row -Expression "Missing -ne ''" -Values @{ X = '1' } | Should -BeFalse
    }

    It 'compares text without case, with wildcards, and as a list with -contains' {
        Test-Row -Expression "Mode -eq 'enable'" -Values @{ Mode = 'Enable' } | Should -BeTrue
        Test-Row -Expression "Mode -like 'Test*'" -Values @{ Mode = 'TestWithNotifications' } | Should -BeTrue
        Test-Row -Expression "Mode -notlike 'Test*'" -Values @{ Mode = 'Enable' } | Should -BeTrue
        Test-Row -Expression "Content -contains 'All'" -Values @{ Content = 'Title; All' } | Should -BeTrue
        Test-Row -Expression "Content -contains 'All'" -Values @{ Content = 'AllUsers; Title' } | Should -BeFalse
        Test-Row -Expression "Content -notcontains 'All'" -Values @{ Content = 'Title' } | Should -BeTrue
    }

    It 'fires a match none rule with no check only when the file has no rows' {
        $rule = [pscustomobject]@{ Expression = $null; Match = 'none'; Evidence = @(); Item = ''; OptionalColumns = @() }
        (Get-ExpressionOutcome -Rule $rule -Source (Get-Source -Name 'Purview/AutoLabelPolicies.csv' -Rows @() -Columns @('Name'))).Fired | Should -BeTrue
        (Get-ExpressionOutcome -Rule $rule -Source (Get-Source -Name 'Purview/AutoLabelPolicies.csv' -Rows @((Get-Row @{ Name = 'a' })))).Fired | Should -BeFalse
    }

    It 'throws for a column the file does not have, unless the rule lists it as optional' {
        $rule = [pscustomobject]@{ Expression = (ConvertFrom-CheckExpression -Expression "TeamsLocation -ne ''"); Match = 'none'; Evidence = @(); Item = ''; OptionalColumns = @() }
        $source = Get-Source -Name 'Purview/DlpPolicies.csv' -Rows @() -Columns @('Name', 'Enabled')
        { Get-ExpressionOutcome -Rule $rule -Source $source } | Should -Throw '*TeamsLocation*'
        $rule.OptionalColumns = @('TeamsLocation')
        (Get-ExpressionOutcome -Rule $rule -Source $source).Fired | Should -BeTrue
    }

    It 'never runs text from a check value' {
        $marker = Join-Path -Path $TestDrive -ChildPath 'marker.txt'
        $results = Get-RulesFileResult -Rules @(Get-BaseRule -Values @{ check = ("EnableAIPIntegration -eq '`$(New-Item -Path {0})'" -f $marker) })
        $results[0].Status | Should -Be 'NotFired'
        Test-Path -LiteralPath $marker | Should -BeFalse
    }
}

Describe 'Rule validation' {
    It 'reports an invalid rule as Error and still evaluates the others: <Case>' -ForEach @(
        @{ Case = 'unknown severity'; Values = @{ severity = 'Critical' }; Message = '*severity*' }
        @{ Case = 'path outside the raw folder'; Values = @{ source = '../../status/Run.csv' }; Message = '*source*' }
        @{ Case = 'absolute path'; Values = @{ source = 'C:/Windows/win.csv' }; Message = '*source*' }
        @{ Case = 'unknown function'; Values = @{ check = $null; function = 'Remove-Item' }; Message = '*not a check*' }
        @{ Case = 'both check and function'; Values = @{ function = 'Test-PublishedLabelCount' }; Message = '*either*' }
        @{ Case = 'bad expression'; Values = @{ check = 'EnableAIPIntegration -eq $(1)' }; Message = '*not valid*' }
        @{ Case = 'missing title'; Values = @{ title = $null }; Message = '*title*' }
        @{ Case = 'bad id'; Values = @{ id = 'nope' }; Message = '*id*' }
        @{ Case = 'two sources for a check rule'; Values = @{ source = @('SharePoint/SPOTenant.csv', 'SharePoint/SPOSites.csv') }; Message = '*one source*' }
        @{ Case = 'neither check nor function'; Values = @{ check = $null }; Message = '*check, a function*' }
    ) {
        $good = Get-BaseRule -Values @{ id = 'TST-002' }
        $results = Get-RulesFileResult -Rules @((Get-BaseRule -Values $Values), $good)
        $bad = @($results | Where-Object { $_.Id -ne 'TST-002' })[0]
        $bad.Status | Should -Be 'Error'
        $bad.Detail | Should -BeLike $Message
        (@($results | Where-Object { $_.Id -eq 'TST-002' })[0]).Status | Should -Be 'Fired'
    }

    It 'reports a duplicate id as Error' {
        $results = Get-RulesFileResult -Rules @((Get-BaseRule -Values @{}), (Get-BaseRule -Values @{}))
        @($results | Where-Object { $_.Status -eq 'Error' }).Count | Should -Be 1
    }

    It 'reports a rule that reads a missing column as Error, not as NotFired' {
        $results = Get-RulesFileResult -Rules @(Get-BaseRule -Values @{ check = 'EnableAIPIntegrationTypo -eq $false' })
        $results[0].Status | Should -Be 'Error'
        $results[0].Detail | Should -BeLike '*EnableAIPIntegrationTypo*'
    }

    It 'refuses a rules file with no rules' {
        $path = Join-Path -Path $TestDrive -ChildPath 'empty-rules.json'
        [System.IO.File]::WriteAllText($path, '{ "rules": [] }')
        { Get-FindingRule -Path $path } | Should -Throw
    }
}

Describe 'Missing data' {
    It 'marks every rule NotEvaluated for an empty run folder, never NotFired' {
        $empty = Join-Path -Path $TestDrive -ChildPath 'empty-run'
        New-Item -ItemType Directory -Path $empty -Force | Out-Null
        $results = @(Get-FindingResult -RunFolder $empty -RulesPath $script:RulesPath)
        @($results | Where-Object { $_.Status -ne 'NotEvaluated' }).Count | Should -Be 0
        $results[0].Detail | Should -BeLike '*was not run*'
    }

    It 'names the failed section when its file is missing' {
        $run = Join-Path -Path $TestDrive -ChildPath 'failed-run'
        New-Item -ItemType Directory -Path (Join-Path -Path $run -ChildPath 'status') -Force | Out-Null
        [System.IO.File]::WriteAllText((Join-Path -Path $run -ChildPath 'status/SharePoint.json'), '{ "Section": "SharePoint", "Result": "Failed" }')
        $result = @(Get-FindingResult -RunFolder $run -RulesPath $script:RulesPath | Where-Object { $_.Id -eq 'SPO-001' })[0]
        $result.Status | Should -Be 'NotEvaluated'
        $result.Detail | Should -BeLike '*SharePoint section result: Failed*'
    }

    It 'evaluates a rule with two sources only when both exist' {
        $run = Join-Path -Path $TestDrive -ChildPath 'half-run'
        New-Item -ItemType Directory -Path (Join-Path -Path $run -ChildPath 'raw/Purview') -Force | Out-Null
        Copy-Item -LiteralPath (Join-Path -Path $script:ScenarioFolders['contoso'] -ChildPath 'raw/Purview/Labels.csv') -Destination (Join-Path -Path $run -ChildPath 'raw/Purview')
        $results = @(Get-FindingResult -RunFolder $run -RulesPath $script:RulesPath)
        (@($results | Where-Object { $_.Id -eq 'LBL-007' })[0]).Status | Should -Be 'NotEvaluated'
        (@($results | Where-Object { $_.Id -eq 'LBL-003' })[0]).Status | Should -Be 'Fired'
    }

    It 'reads the column names of a file with no rows' {
        @(ConvertFrom-CsvHeaderLine -Line '"Name","Mode, with comma","Say ""hi"""') | Should -Be @('Name', 'Mode, with comma', 'Say "hi"')
        @(ConvertFrom-CsvHeaderLine -Line 'A,B') | Should -Be @('A', 'B')
    }
}

Describe 'System sites and group owners' {
    It 'does not flag system sites as ownerless, stale, or open to Anyone' {
        $search = @((Get-ById -Scenario 'contoso' -Id 'SPO-011').Evidence | ForEach-Object { $_.Item } | Where-Object { $_ -like '*/search*' })
        $search | Should -BeNullOrEmpty
        foreach ($id in @('SPO-012', 'SPO-013')) {
            @((Get-ById -Scenario 'contoso' -Id $id).Evidence | ForEach-Object { $_.Item } | Where-Object { $_ -like '*/search*' }) | Should -BeNullOrEmpty -Because $id
        }
    }

    It 'counts a group site with owners in Entra as owned, and one with 0 group owners as ownerless' {
        $items = @((Get-ById -Scenario 'contoso' -Id 'SPO-011').Evidence | ForEach-Object { $_.Item })
        $items | Should -Contain 'https://contoso.sharepoint.com/sites/Finance-Budget'
        $items | Should -Not -Contain 'https://contoso.sharepoint.com/sites/HR'
        $items | Should -Not -Contain 'https://contoso.sharepoint.com/sites/ProjectFalcon'
    }

    It 'fires SPO-009 only when no non-system site has a label' {
        $run = Get-ScenarioCopy -Name 'only-system-labeled' -From $script:ScenarioFolders['remediated']
        $path = Join-Path -Path $run -ChildPath 'raw/Joined/Sites.csv'
        $rows = @(Import-Csv -LiteralPath $path)
        foreach ($row in $rows) { $row.HasSensitivityLabel = [string]($row.IsSystemSite -eq 'True') }
        $rows | Export-Csv -LiteralPath $path -NoTypeInformation -Encoding UTF8
        (@(Get-FindingResult -RunFolder $run -RulesPath $script:RulesPath | Where-Object { $_.Id -eq 'SPO-009' })[0]).Status | Should -Be 'Fired'
    }
}

Describe 'Not licensed' {
    It 'reports a rule NotLicensed, without running it, when its capability is not available' {
        $run = Get-ScenarioCopy -Name 'no-copilot-dlp' -From $script:ScenarioFolders['unconfigured']
        $folder = Join-Path -Path $run -ChildPath 'raw/Licensing'
        @([pscustomobject]@{ Capability = 'CopilotDlp'; Available = 'False' }, [pscustomobject]@{ Capability = 'TeamsDlp'; Available = 'True' }) |
            Export-Csv -LiteralPath (Join-Path -Path $folder -ChildPath 'Capabilities.csv') -NoTypeInformation -Encoding UTF8
        $results = @(Get-FindingResult -RunFolder $run -RulesPath $script:RulesPath)
        $dlp006 = @($results | Where-Object { $_.Id -eq 'DLP-006' })[0]
        $dlp006.Status | Should -Be 'NotLicensed'
        $dlp006.DisplayStatus | Should -Be 'Not licensed'
        $dlp006.Detail | Should -BeLike 'Not licensed in this tenant. A license with MIP_S_CLP2 would unlock:*'
        $dlp006.Detail | Should -Not -BeLike '*fail*'
        (@($results | Where-Object { $_.Id -eq 'DLP-005' })[0]).Status | Should -Be 'Fired'
    }

    It 'treats a capability with no row or no file as unknown, and runs the rule' {
        (Get-ById -Scenario 'unconfigured' -Id 'DLP-006').Status | Should -Be 'Fired'
    }

    It 'reports a rule NotLicensed when the data point that writes its source was NotLicensed' {
        $run = Get-ScenarioCopy -Name 'autolabel-not-licensed' -From $script:ScenarioFolders['unconfigured']
        [System.IO.File]::Delete((Join-Path -Path $run -ChildPath 'raw/Purview/AutoLabelPolicies.csv'))
        New-Item -ItemType Directory -Path (Join-Path -Path $run -ChildPath 'status') -Force | Out-Null
        $status = '{ "Section": "Purview", "Result": "Success", "DataPoints": [ { "Name": "Auto-label policies", "Result": "NotLicensed", "RowCount": 0, "OutputFile": "raw\\Purview\\AutoLabelPolicies.csv", "Error": "Get-AutoSensitivityLabelPolicy: this feature is not licensed for your organization." } ] }'
        [System.IO.File]::WriteAllText((Join-Path -Path $run -ChildPath 'status/Purview.json'), $status)
        $result = @(Get-FindingResult -RunFolder $run -RulesPath $script:RulesPath | Where-Object { $_.Id -eq 'LBL-006' })[0]
        $result.Status | Should -Be 'NotLicensed'
        $result.Detail | Should -BeLike '*Auto-label policies*'
        $result.Detail | Should -Not -BeLike '*fail*'
    }

    It 'never uses the word failed in a NotLicensed text' {
        foreach ($capability in @(Get-LicenseMap | ForEach-Object { $_.Name })) {
            Get-NotLicensedText -Capability $capability | Should -Not -BeLike '*fail*' -Because $capability
        }
    }
}

Describe 'Named checks' {
    It 'LIC-004 reports seats assigned beyond purchased, and stays quiet with no Purview Suite SKU' {
        $rows = @((Get-Row @{ SkuPartNumber = 'X'; HasPurviewSuitePlan = 'True'; PrepaidEnabled = '5'; ConsumedUnits = '7' }))
        $outcome = Get-NamedCheckOutcome -Name 'Test-PurviewSuiteSeatMismatch' -Sources @{ 'Licensing/Licenses.csv' = (Get-Source -Name 'Licensing/Licenses.csv' -Rows $rows) } -Parameters $null
        (ConvertTo-EvidenceText -Evidence $outcome.Evidence[0]) | Should -BeLike 'X: *2 assigned beyond purchased'
        $none = @((Get-Row @{ SkuPartNumber = 'Y'; HasPurviewSuitePlan = 'False'; PrepaidEnabled = '5'; ConsumedUnits = '1' }))
        (Get-NamedCheckOutcome -Name 'Test-PurviewSuiteSeatMismatch' -Sources @{ 'Licensing/Licenses.csv' = (Get-Source -Name 'Licensing/Licenses.csv' -Rows $none) } -Parameters $null).Fired | Should -BeFalse
    }

    It 'LBL-001 counts a label once whether listed by Guid or ImmutableId, and ignores disabled policies' {
        $labels = @(
            (Get-Row @{ Guid = '11111111-1111-4111-8111-111111111111'; ImmutableId = '22222222-2222-4222-8222-222222222222'; Path = 'A'; IsSubLabel = 'False'; Reference = 'A (1)' })
            (Get-Row @{ Guid = '33333333-3333-4333-8333-333333333333'; ImmutableId = '33333333-3333-4333-8333-333333333333'; Path = 'B/C'; IsSubLabel = 'True'; Reference = 'B/C (3)' })
        )
        $policies = @(
            (Get-Row @{ Name = 'P1'; Enabled = 'True'; Labels = 'A (11111111-1111-4111-8111-111111111111); A (22222222-2222-4222-8222-222222222222)' })
            (Get-Row @{ Name = 'P2'; Enabled = 'False'; Labels = 'B/C (33333333-3333-4333-8333-333333333333)' })
        )
        $sources = @{ 'Purview/LabelPolicies.csv' = (Get-Source -Name 'Purview/LabelPolicies.csv' -Rows $policies); 'Purview/Labels.csv' = (Get-Source -Name 'Purview/Labels.csv' -Rows $labels) }
        $outcome = Get-NamedCheckOutcome -Name 'Test-PublishedLabelCount' -Sources $sources -Parameters ([pscustomobject]@{ maxPublishedLabels = 4 })
        $outcome.Fired | Should -BeFalse
        $outcome.Detail | Should -BeLike '1 label(s) published*'
        $policies[1].Enabled = 'True'
        $fired = Get-NamedCheckOutcome -Name 'Test-PublishedLabelCount' -Sources $sources -Parameters @{ maxPublishedLabels = 4 }
        $fired.Fired | Should -BeTrue
        @($fired.Evidence | ForEach-Object { ConvertTo-EvidenceText -Evidence $_ }) | Should -Contain 'B/C (3): Published sub-label'
        (Get-NamedCheckOutcome -Name 'Test-PublishedLabelCount' -Sources $sources -Parameters @{ maxPublishedLabels = 1 }).Summary | Should -BeLike '2 labels published*'
    }

    It 'LBL-004 skips None and empty defaults and reads only the listed keys' {
        $labels = @((Get-Row @{ Guid = '33333333-3333-4333-8333-333333333333'; ImmutableId = ''; Path = 'B/C'; IsSubLabel = 'True'; Reference = 'B/C (3)' }))
        $settings = @(
            (Get-Row @{ Policy = 'P'; Key = 'outlookdefaultlabel'; Value = 'None'; ResolvedLabel = 'None' })
            (Get-Row @{ Policy = 'P'; Key = 'defaultlabelid'; Value = ''; ResolvedLabel = '' })
            (Get-Row @{ Policy = 'P'; Key = 'otherkey'; Value = '33333333-3333-4333-8333-333333333333'; ResolvedLabel = '' })
        )
        $sources = @{ 'Purview/LabelPolicySettings.csv' = (Get-Source -Name 'Purview/LabelPolicySettings.csv' -Rows $settings); 'Purview/Labels.csv' = (Get-Source -Name 'Purview/Labels.csv' -Rows $labels) }
        (Get-NamedCheckOutcome -Name 'Test-DefaultSubLabel' -Sources $sources -Parameters @{ keys = @('defaultlabelid', 'outlookdefaultlabel') }).Fired | Should -BeFalse
        (Get-NamedCheckOutcome -Name 'Test-DefaultSubLabel' -Sources $sources -Parameters @{ keys = @('OtherKey') }).Fired | Should -BeTrue
    }

    It 'LBL-007 ignores domains, the legacy owner entry, disabled labels, and group addresses in any case' {
        $labels = @(
            (Get-Row @{ Path = 'Highly Confidential/A'; Guid = 'g1'; Disabled = 'False'; HasEncryption = 'True'; RightsIdentities = 'contoso.com; IPC_USER_ID_OWNER; HC-Group@Contoso.com'; Reference = 'Highly Confidential/A (g1)' })
            (Get-Row @{ Path = 'Highly Confidential/B'; Guid = 'g2'; Disabled = 'True'; HasEncryption = 'True'; RightsIdentities = 'megan.bowen@contoso.com'; Reference = 'Highly Confidential/B (g2)' })
            (Get-Row @{ Path = 'Confidential/C'; Guid = 'g3'; Disabled = 'False'; HasEncryption = 'True'; RightsIdentities = 'lee.gu@contoso.com'; Reference = 'Confidential/C (g3)' })
        )
        $groups = @((Get-Row @{ PrimarySmtpAddress = 'hc-group@contoso.com' }))
        $sources = @{ 'Purview/Labels.csv' = (Get-Source -Name 'Purview/Labels.csv' -Rows $labels); 'Purview/MailEnabledSecurityGroups.csv' = (Get-Source -Name 'Purview/MailEnabledSecurityGroups.csv' -Rows $groups) }
        $parameters = @{ tierPatterns = @('Highly Confidential*') }
        (Get-NamedCheckOutcome -Name 'Test-HighlyConfidentialIndividualAccess' -Sources $sources -Parameters $parameters).Fired | Should -BeFalse
        $labels[0].RightsIdentities = 'hc-group@contoso.com; alex.wilber@contoso.com'
        $outcome = Get-NamedCheckOutcome -Name 'Test-HighlyConfidentialIndividualAccess' -Sources $sources -Parameters $parameters
        @($outcome.Evidence | ForEach-Object { ConvertTo-EvidenceText -Evidence $_ }) | Should -Be @('Highly Confidential/A (g1): Encrypted to alex.wilber@contoso.com (not mail-enabled security groups)')
    }

    It 'LBL-007 uses the tier patterns from the rule' {
        $labels = @((Get-Row @{ Path = 'Secret'; Guid = 'g1'; Disabled = 'False'; HasEncryption = 'True'; RightsIdentities = 'lee.gu@contoso.com'; Reference = 'Secret (g1)' }))
        $sources = @{ 'Purview/Labels.csv' = (Get-Source -Name 'Purview/Labels.csv' -Rows $labels); 'Purview/MailEnabledSecurityGroups.csv' = (Get-Source -Name 'Purview/MailEnabledSecurityGroups.csv' -Rows @() -Columns @('PrimarySmtpAddress')) }
        (Get-NamedCheckOutcome -Name 'Test-HighlyConfidentialIndividualAccess' -Sources $sources -Parameters @{ tierPatterns = @('Highly Confidential*') }).Fired | Should -BeFalse
        (Get-NamedCheckOutcome -Name 'Test-HighlyConfidentialIndividualAccess' -Sources $sources -Parameters @{ tierPatterns = @('Secret*') }).Fired | Should -BeTrue
    }

    It 'DLP-004 ignores disabled rules and rules that send no incident report' {
        $rules = @(
            (Get-Row @{ ParentPolicyName = 'P'; Name = 'Off'; Disabled = 'True'; GenerateIncidentReport = 'SiteAdmin'; IncidentReportContent = 'All' })
            (Get-Row @{ ParentPolicyName = 'P'; Name = 'No report'; Disabled = 'False'; GenerateIncidentReport = ''; IncidentReportContent = 'MatchedItem' })
            (Get-Row @{ ParentPolicyName = 'P'; Name = 'Safe'; Disabled = 'False'; GenerateIncidentReport = 'SiteAdmin'; IncidentReportContent = 'Title; Severity' })
        )
        $sources = @{ 'Purview/DlpRules.csv' = (Get-Source -Name 'Purview/DlpRules.csv' -Rows $rules) }
        (Get-NamedCheckOutcome -Name 'Test-DlpIncidentReportContent' -Sources $sources -Parameters @{ contentValues = @('All', 'MatchedItem') }).Fired | Should -BeFalse
        $rules[2].IncidentReportContent = 'Title; MatchedItem'
        (Get-NamedCheckOutcome -Name 'Test-DlpIncidentReportContent' -Sources $sources -Parameters @{ contentValues = @('All', 'MatchedItem') }).Fired | Should -BeTrue
    }

    It 'SPO-010 matches a keyword at the start of a word, in the title or the path, never in the host or a system site' {
        function Get-SiteRow {
            param($Url, $Title, $Personal = 'False', $External = 'True', $System = 'False')
            Get-Row @{ Url = $Url; Title = $Title; IsPersonalSite = $Personal; IsSystemSite = $System; AllowsExternalSharing = $External; SharingCapability = 'ExternalUserSharingOnly' }
        }
        $sites = @(
            (Get-SiteRow -Url 'https://contoso-hr.sharepoint.com/sites/Marketing' -Title 'Marketing')
            (Get-SiteRow -Url 'https://contoso.sharepoint.com/sites/Chrome' -Title 'Chrome team')
            (Get-SiteRow -Url 'https://contoso.sharepoint.com/sites/Paralegal' -Title 'Paralegal')
            (Get-SiteRow -Url 'https://contoso-my.sharepoint.com/personal/hr_admin' -Title 'HR Admin' -Personal 'True')
            (Get-SiteRow -Url 'https://contoso.sharepoint.com/sites/Exec' -Title 'Exec' -Personal 'False' -External 'False')
            (Get-SiteRow -Url 'https://contoso.sharepoint.com/sites/team' -Title 'Executive Payroll')
            (Get-SiteRow -Url 'https://contoso.sharepoint.com/search' -Title 'HR search' -System 'True')
        )
        $sources = @{ 'Joined/Sites.csv' = (Get-Source -Name 'Joined/Sites.csv' -Rows $sites) }
        $outcome = Get-NamedCheckOutcome -Name 'Test-SensitiveSiteExternalSharing' -Sources $sources -Parameters @{ keywords = @('HR', 'Legal', 'Exec', 'Payroll') }
        @($outcome.Evidence | ForEach-Object { ConvertTo-EvidenceText -Evidence $_ }) | Should -Be @('https://contoso.sharepoint.com/sites/team: Executive Payroll; sharing ExternalUserSharingOnly; keyword Exec, Payroll')
    }

    It 'DLP-008 stays quiet with no Copilot coverage, and fires for test mode or a Microsoft default policy only' {
        function Get-PolicySource {
            param([object[]]$Rows)
            @{ 'Purview/DlpPolicies.csv' = (Get-Source -Name 'Purview/DlpPolicies.csv' -Rows $Rows -Columns @('Name', 'Mode', 'Enabled', 'AppliesToCopilot', 'CreatedBy', 'LastModifiedBy')) }
        }
        $parameters = @{ enforceModes = @('Enable'); defaultCreators = @('Microsoft Corporation'); defaultNamePatterns = @('Default*Copilot*') }
        $none = @((Get-Row @{ Name = 'Mail'; Mode = 'Enable'; Enabled = 'True'; AppliesToCopilot = 'False'; CreatedBy = 'Lee Gu'; LastModifiedBy = 'Lee Gu' }))
        (Get-NamedCheckOutcome -Name 'Test-CopilotDlpEnforcement' -Sources (Get-PolicySource -Rows $none) -Parameters $parameters).Fired | Should -BeFalse
        $test = @((Get-Row @{ Name = 'Copilot HC'; Mode = 'TestWithNotifications'; Enabled = 'True'; AppliesToCopilot = 'True'; CreatedBy = 'Lee Gu'; LastModifiedBy = 'Lee Gu' }))
        $outcome = Get-NamedCheckOutcome -Name 'Test-CopilotDlpEnforcement' -Sources (Get-PolicySource -Rows $test) -Parameters $parameters
        $outcome.Fired | Should -BeTrue
        (ConvertTo-EvidenceText -Evidence $outcome.Evidence[0]) | Should -Be 'Copilot HC: mode TestWithNotifications'
        $default = @((Get-Row @{ Name = 'Default policy for Copilot'; Mode = 'Enable'; Enabled = 'True'; AppliesToCopilot = 'True'; CreatedBy = 'Lee Gu'; LastModifiedBy = 'Lee Gu' }))
        (Get-NamedCheckOutcome -Name 'Test-CopilotDlpEnforcement' -Sources (Get-PolicySource -Rows $default) -Parameters $parameters).Fired | Should -BeTrue
        $both = @($test + $default + (Get-Row @{ Name = 'Contoso Copilot'; Mode = 'Enable'; Enabled = 'True'; AppliesToCopilot = 'True'; CreatedBy = 'Lee Gu'; LastModifiedBy = 'Lee Gu' }))
        (Get-NamedCheckOutcome -Name 'Test-CopilotDlpEnforcement' -Sources (Get-PolicySource -Rows $both) -Parameters $parameters).Fired | Should -BeFalse
    }

    It 'DLP-009 lists disabled rules only in enabled policies' {
        $policies = @((Get-Row @{ Name = 'On'; Enabled = 'True' }), (Get-Row @{ Name = 'Off'; Enabled = 'False' }))
        $rules = @(
            (Get-Row @{ ParentPolicyName = 'On'; Name = 'Live'; Disabled = 'False' })
            (Get-Row @{ ParentPolicyName = 'Off'; Name = 'Old'; Disabled = 'True' })
        )
        $sources = @{ 'Purview/DlpPolicies.csv' = (Get-Source -Name 'Purview/DlpPolicies.csv' -Rows $policies); 'Purview/DlpRules.csv' = (Get-Source -Name 'Purview/DlpRules.csv' -Rows $rules) }
        (Get-NamedCheckOutcome -Name 'Test-DisabledRuleInEnabledPolicy' -Sources $sources -Parameters $null).Fired | Should -BeFalse
        $rules[0].Disabled = 'True'
        $outcome = Get-NamedCheckOutcome -Name 'Test-DisabledRuleInEnabledPolicy' -Sources $sources -Parameters $null
        @($outcome.Evidence | ForEach-Object { $_.Item }) | Should -Be @('On / Live')
    }

    It 'DLP-010 to DLP-012 match type names without the count suffix, and only in enabled rules of enabled policies' {
        $policies = @((Get-Row @{ Name = 'On'; Enabled = 'True' }), (Get-Row @{ Name = 'Off'; Enabled = 'False' }))
        $rules = @(
            (Get-Row @{ ParentPolicyName = 'On'; Name = 'Cards'; Disabled = 'False'; SensitiveInformationTypes = 'Credit Card Number (min 10, max Any, High)' })
            (Get-Row @{ ParentPolicyName = 'Off'; Name = 'SSN off'; Disabled = 'False'; SensitiveInformationTypes = 'U.S. Social Security Number (SSN) (min 1, max Any, High)' })
            (Get-Row @{ ParentPolicyName = 'On'; Name = 'SSN disabled'; Disabled = 'True'; SensitiveInformationTypes = 'U.S. Social Security Number (SSN) (min 1, max Any, High)' })
        )
        $sources = @{ 'Purview/DlpPolicies.csv' = (Get-Source -Name 'Purview/DlpPolicies.csv' -Rows $policies); 'Purview/DlpRules.csv' = (Get-Source -Name 'Purview/DlpRules.csv' -Rows $rules) }
        $ssn = @{ sitPatterns = @('U.S. Social Security Number*'); label = 'U.S. SSN' }
        $cards = @{ sitPatterns = @('Credit Card Number', 'ABA Routing Number'); label = 'financial data' }
        (Get-NamedCheckOutcome -Name 'Test-DlpSitCoverage' -Sources $sources -Parameters $ssn).Fired | Should -BeTrue
        $covered = Get-NamedCheckOutcome -Name 'Test-DlpSitCoverage' -Sources $sources -Parameters $cards
        $covered.Fired | Should -BeFalse
        $covered.Detail | Should -BeLike '*On / Cards: Credit Card Number*'
        $rules[2].Disabled = 'False'
        (Get-NamedCheckOutcome -Name 'Test-DlpSitCoverage' -Sources $sources -Parameters $ssn).Fired | Should -BeFalse
        { Get-NamedCheckOutcome -Name 'Test-DlpSitCoverage' -Sources $sources -Parameters @{ label = 'x' } } | Should -Throw '*sitPatterns*'
    }

    It 'LBL-008 fires for a tenant domain or an everyone entry, never for a group address' {
        $labels = @((Get-Row @{ Path = 'Highly Confidential'; Guid = 'g1'; Disabled = 'False'; HasEncryption = 'True'; RightsIdentities = 'hc-members@contoso.com'; Reference = 'Highly Confidential (g1)' }))
        $tenant = @((Get-Row @{ VerifiedDomains = 'contoso.com; contoso.onmicrosoft.com' }))
        $sources = @{ 'Purview/Labels.csv' = (Get-Source -Name 'Purview/Labels.csv' -Rows $labels); 'Licensing/TenantInfo.csv' = (Get-Source -Name 'Licensing/TenantInfo.csv' -Rows $tenant) }
        $parameters = @{ tierPatterns = @('Highly Confidential*'); orgWideEntries = @('AuthenticatedUsers') }
        (Get-NamedCheckOutcome -Name 'Test-HighlyConfidentialOrgWideAccess' -Sources $sources -Parameters $parameters).Fired | Should -BeFalse
        $labels[0].RightsIdentities = 'Contoso.com'
        (Get-NamedCheckOutcome -Name 'Test-HighlyConfidentialOrgWideAccess' -Sources $sources -Parameters $parameters).Fired | Should -BeTrue
        $labels[0].RightsIdentities = 'AuthenticatedUsers'
        (Get-NamedCheckOutcome -Name 'Test-HighlyConfidentialOrgWideAccess' -Sources $sources -Parameters $parameters).Fired | Should -BeTrue
        $labels[0].Path = 'Confidential'
        (Get-NamedCheckOutcome -Name 'Test-HighlyConfidentialOrgWideAccess' -Sources $sources -Parameters $parameters).Fired | Should -BeFalse
    }

    It 'LBL-010 skips a policy with mandatory labeling, and lists one with a blank or None default' {
        $settings = @(
            (Get-Row @{ Policy = 'Mandatory'; Key = 'mandatory'; Value = 'true'; Present = 'True' })
            (Get-Row @{ Policy = 'Defaults'; Key = 'defaultlabelid'; Value = 'g1'; Present = 'True' })
            (Get-Row @{ Policy = 'Defaults'; Key = 'outlookdefaultlabel'; Value = 'g1'; Present = 'True' })
            (Get-Row @{ Policy = 'Blank'; Key = 'defaultlabelid'; Value = 'g1'; Present = 'True' })
            (Get-Row @{ Policy = 'Blank'; Key = 'outlookdefaultlabel'; Value = 'None'; Present = 'True' })
        )
        $sources = @{ 'Purview/LabelPolicySettings.csv' = (Get-Source -Name 'Purview/LabelPolicySettings.csv' -Rows $settings) }
        $outcome = Get-NamedCheckOutcome -Name 'Test-LabelPolicyDefault' -Sources $sources -Parameters $null
        @($outcome.Evidence | ForEach-Object { ConvertTo-EvidenceText -Evidence $_ }) | Should -Be @('Blank: Labeling not mandatory; no default label: outlookdefaultlabel')
    }

    It 'RET-002 counts a location only on an enabled policy, and a missing column as empty' {
        $policies = @(
            (Get-Row @{ Name = 'Off'; Enabled = 'False'; TeamsChatLocation = 'All' })
            (Get-Row @{ Name = 'Mail'; Enabled = 'True'; TeamsChatLocation = '' })
        )
        $sources = @{ 'Purview/RetentionPolicies.csv' = (Get-Source -Name 'Purview/RetentionPolicies.csv' -Rows $policies) }
        $parameters = @{ locationColumns = @('TeamsChatLocation'); label = 'Copilot interactions' }
        (Get-NamedCheckOutcome -Name 'Test-RetentionLocationCoverage' -Sources $sources -Parameters $parameters).Fired | Should -BeTrue
        $policies[1].TeamsChatLocation = 'All'
        (Get-NamedCheckOutcome -Name 'Test-RetentionLocationCoverage' -Sources $sources -Parameters $parameters).Fired | Should -BeFalse
        $noColumn = @{ 'Purview/RetentionPolicies.csv' = (Get-Source -Name 'Purview/RetentionPolicies.csv' -Rows @((Get-Row @{ Name = 'Mail'; Enabled = 'True' }))) }
        (Get-NamedCheckOutcome -Name 'Test-RetentionLocationCoverage' -Sources $noColumn -Parameters $parameters).Fired | Should -BeTrue
    }

    It 'throws when a check reads a column the source lacks' {
        $sources = @{ 'Licensing/Licenses.csv' = (Get-Source -Name 'Licensing/Licenses.csv' -Rows @((Get-Row @{ SkuPartNumber = 'X' }))) }
        { Get-NamedCheckOutcome -Name 'Test-PurviewSuiteSeatMismatch' -Sources $sources -Parameters $null } | Should -Throw '*HasPurviewSuitePlan*'
    }

    It 'refuses a name outside the dispatch list' {
        { Get-NamedCheckOutcome -Name 'Get-ChildItem' -Sources @{} -Parameters $null } | Should -Throw '*Unknown check*'
    }
}

Describe 'Reports' {
    BeforeAll {
        $script:ReportRun = Get-ScenarioCopy -Name 'report-run'
        $stale = Join-Path -Path $script:ReportRun -ChildPath 'findings'
        New-Item -ItemType Directory -Path $stale -Force | Out-Null
        [System.IO.File]::WriteAllText((Join-Path -Path $stale -ChildPath 'AUD-001.csv'), 'stale')
        [System.IO.File]::WriteAllText((Join-Path -Path $stale -ChildPath 'notes.csv'), 'keep')
        $script:Exported = @(Export-FindingReport -RunFolder $script:ReportRun -TenantName 'contoso')
        $script:Markdown = [System.IO.File]::ReadAllText((Join-Path -Path $script:ReportRun -ChildPath 'Findings.md'))
        $script:Csv = @(Import-Csv -LiteralPath (Join-Path -Path $script:ReportRun -ChildPath 'Findings.csv'))
    }

    It 'writes one Findings.csv row per rule with every field' {
        $script:Csv.Count | Should -Be @(Get-FindingRule -Path $script:RulesPath).Count
        @($script:Csv[0].PSObject.Properties.Name) | Should -Be @('Id', 'Severity', 'Area', 'Status', 'DisplayStatus', 'Title', 'Found', 'Effort', 'Source', 'EvidenceCount', 'Evidence', 'Detail', 'Impact', 'Fix', 'Command', 'Capability', 'Phase')
        @($script:Csv | Where-Object { $_.Status -eq 'Fired' }).Count | Should -Be $script:ExpectedFired['contoso'].Count
        $command = (@(Get-FindingRule -Path $script:RulesPath | Where-Object { $_.Id -eq 'SPO-001' })[0]).Command
        $command | Should -Not -BeNullOrEmpty
        (@($script:Csv | Where-Object { $_.Id -eq 'SPO-001' })[0]).Command | Should -BeExactly $command
    }

    It 'writes a lean Findings.md: count line, top issues, other issues, not checked, and no commands' {
        $script:Markdown | Should -BeLike '*issues:** * high, * medium, * low, * info.*'
        $top = $script:Markdown.IndexOf('## Top issues')
        $other = $script:Markdown.IndexOf('## Other issues')
        $notChecked = $script:Markdown.IndexOf('## Not checked')
        $top | Should -BeGreaterThan 0
        $other | Should -BeGreaterThan $top
        $notChecked | Should -BeGreaterThan $other
        $script:Markdown.Substring($top, $other - $top) | Should -BeLike '*Labels not integrated with SharePoint** (SPO-001)*What we found: EnableAIPIntegration is false.*Fix: *'
        $script:Markdown.Substring($top, $other - $top) | Should -Not -BeLike '*(SPO-012)*'
        $script:Markdown.Substring($other, $notChecked - $other) | Should -BeLike '*| Severity | Finding | Fix |*| Low | Sites unchanged for 180 days or more (SPO-012) |*'
        foreach ($rule in @(Get-FindingRule -Path $script:RulesPath | Where-Object { $_.Command })) {
            $script:Markdown.Contains($rule.Command) | Should -BeFalse -Because ('{0} has a command, and Findings.md shows none' -f $rule.Id)
        }
        $script:Markdown.TrimEnd() | Should -BeLike '*Findings.xlsx*'
    }

    It 'matches the committed contoso Findings.csv and Findings.md' {
        $markdown = ConvertTo-FindingMarkdown -Results $script:Exported -TenantName 'contoso' -TemplatePath $script:TemplatePath -GeneratedUtc '2026-12-01T00:00:00Z' -Version '0.0.0-test'
        $expectedMarkdown = ([System.IO.File]::ReadAllText((Join-Path -Path $script:ExpectedFolder -ChildPath 'Findings.md'))).TrimStart([char]0xFEFF) -replace "`r`n", "`n"
        ($markdown.TrimEnd() + "`n") | Should -BeExactly $expectedMarkdown
        $actualCsv = ([System.IO.File]::ReadAllText((Join-Path -Path $script:ReportRun -ChildPath 'Findings.csv'))).TrimStart([char]0xFEFF) -replace "`r`n", "`n"
        $expectedCsv = ([System.IO.File]::ReadAllText((Join-Path -Path $script:ExpectedFolder -ChildPath 'Findings.csv'))).TrimStart([char]0xFEFF) -replace "`r`n", "`n"
        $actualCsv | Should -BeExactly $expectedCsv
    }

    It 'escapes tenant values so they cannot add links, HTML, or formatting' {
        ConvertTo-MarkdownText -Text '[click](https://example.invalid) <script>*x*_y_|z' | Should -BeExactly '\[click\](https://example.invalid) \<script\>\*x\*\_y\_\|z'
        ConvertTo-MarkdownText -Text "two`r`nlines" | Should -BeExactly 'two lines'
    }

    It 'shows 10 evidence items inline, then a count that points to the Evidence sheet' {
        $evidence = @(1..60 | ForEach-Object { Get-EvidenceItem -Item ('site {0}' -f $_) -Detail '' })
        $result = [pscustomobject]@{
            Id = 'TST-001'; Severity = 'Low'; Area = 'SharePoint'; Effort = 'Quick'; Status = 'Fired'; DisplayStatus = 'Issue'; Title = 'Many'; Found = '60 sites.'
            Source = 'raw/Joined/Sites.csv'; Detail = ''; Evidence = $evidence; Impact = 'i'; Fix = 'f'; Command = ''; Capability = ''; Phase = 'p'
        }
        $row = @(ConvertTo-FindingCsvRow -Results @($result))[0]
        $row.EvidenceCount | Should -Be 60
        $row.Evidence | Should -BeLike 'site 1 | *site 10 | plus 50 more (see Evidence sheet)'
        $row.Evidence | Should -Not -BeLike '*site 11*'
        @(ConvertTo-FindingEvidenceRow -Results @($result)).Count | Should -Be 60
    }

    It 'writes findings/RuleId.csv with the full evidence of each issue, and removes stale ones' {
        $folder = Join-Path -Path $script:ReportRun -ChildPath 'findings'
        $files = @(Get-ChildItem -LiteralPath $folder -File -Filter '*-*.csv' | ForEach-Object { $_.BaseName } | Sort-Object)
        $files | Should -Be @($script:ExpectedFired['contoso'] | Sort-Object)
        Test-Path -LiteralPath (Join-Path -Path $folder -ChildPath 'AUD-001.csv') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path -Path $folder -ChildPath 'notes.csv') | Should -BeTrue
        $rows = @(Import-Csv -LiteralPath (Join-Path -Path $folder -ChildPath 'LBL-001.csv'))
        $rows.Count | Should -Be 11
        @($rows[0].PSObject.Properties.Name) | Should -Be @('RuleId', 'Finding', 'Item', 'Detail')
    }

    It 'lists rules that were not checked, and states when no issue is high' {
        $empty = Join-Path -Path $TestDrive -ChildPath 'empty-report'
        New-Item -ItemType Directory -Path $empty -Force | Out-Null
        $null = Export-FindingReport -RunFolder $empty -TenantName 'contoso'
        $text = [System.IO.File]::ReadAllText((Join-Path -Path $empty -ChildPath 'Findings.md'))
        $text | Should -BeLike '*No high severity issues.*'
        $text | Should -BeLike '*- SPO-001 (Not checked): Labels not integrated with SharePoint.*'
    }

    It 'writes no em dash in any report file' {
        $files = @('Findings.md', 'Findings.csv') + @(Get-ChildItem -LiteralPath (Join-Path -Path $script:ReportRun -ChildPath 'findings') -File | ForEach-Object { 'findings/' + $_.Name })
        foreach ($file in $files) {
            @(Get-EmDashMatch -Path (Join-Path -Path $script:ReportRun -ChildPath $file) -IncludeEscapes) | Should -BeNullOrEmpty -Because $file
        }
    }
}

Describe 'Orchestrator builds findings, and rebuilds them after a section rerun' {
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
        $script:Collectors = Join-Path -Path $TestDrive -ChildPath 'stub-collectors'
        New-Item -ItemType Directory -Path $script:Collectors -Force | Out-Null
        foreach ($name in (Get-SectionName)) {
            Copy-Item -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath 'fixtures/collectors/StubCollector.ps1') -Destination (Join-Path -Path $script:Collectors -ChildPath ($name + '.ps1'))
        }
        $env:PURVIEW_DISCOVERY_STUB_REPO = $script:RepoRoot
        $env:PURVIEW_DISCOVERY_STUB_BEHAVIOR = ''

        # A run folder that already holds the contoso data, minus SharePoint, as after a failed SharePoint section.
        $script:Run = Join-Path -Path $TestDrive -ChildPath 'orchestrated/contoso_20261201-0900'
        New-Item -ItemType Directory -Path $script:Run -Force | Out-Null
        Copy-Item -LiteralPath (Join-Path -Path $script:ScenarioFolders['contoso'] -ChildPath 'raw') -Destination $script:Run -Recurse
        $sharePoint = Join-Path -Path $script:Run -ChildPath 'raw/SharePoint'
        $script:SharePointBackup = Join-Path -Path $TestDrive -ChildPath 'sharepoint-backup'
        Copy-Item -LiteralPath $sharePoint -Destination $script:SharePointBackup -Recurse
        Get-ChildItem -LiteralPath $sharePoint -File | ForEach-Object { [System.IO.File]::Delete($_.FullName) }
        # The imported reports are read again on every invocation, from Imports\.
        $imports = Join-Path -Path $script:Run -ChildPath 'Imports/SharePointAdvancedManagement'
        New-Item -ItemType Directory -Path $imports -Force | Out-Null
        Copy-Item -Path (Join-Path -Path $PSScriptRoot -ChildPath 'fixtures/imports/contoso/*') -Destination $imports

        $arguments = @{ TenantName = 'contoso'; AdminUpn = 'admin@contoso.com'; CollectorRoot = $script:Collectors; SkipPreflight = $true; Section = @('Licensing'); ResumeFolder = $script:Run }
        $script:FirstOutput = & "$PSScriptRoot/../Invoke-PurviewDiscovery.ps1" @arguments *>&1 | Out-String
        $script:FirstExit = $LASTEXITCODE
        $script:First = @(Import-Csv -LiteralPath (Join-Path -Path $script:Run -ChildPath 'Findings.csv'))

        # The SharePoint data arrives with the rerun; the findings must follow.
        Get-ChildItem -LiteralPath $script:SharePointBackup -File | ForEach-Object { [System.IO.File]::Copy($_.FullName, (Join-Path -Path $sharePoint -ChildPath $_.Name), $true) }
        $script:SecondOutput = & "$PSScriptRoot/../Invoke-PurviewDiscovery.ps1" @arguments *>&1 | Out-String
        $script:Second = @(Import-Csv -LiteralPath (Join-Path -Path $script:Run -ChildPath 'Findings.csv'))
    }

    AfterAll {
        $env:PATH = $script:SavedPath
        foreach ($name in @('PURVIEW_DISCOVERY_STUB_REPO', 'PURVIEW_DISCOVERY_STUB_BEHAVIOR')) { [Environment]::SetEnvironmentVariable($name, $null) }
    }

    It 'writes Findings.md and Findings.csv into the run folder and prints the counts' {
        Test-Path -LiteralPath (Join-Path -Path $script:Run -ChildPath 'Findings.md') | Should -BeTrue
        $script:FirstOutput | Should -BeLike '*Findings*High*'
        $script:FirstExit | Should -Be 0
    }

    It 'marks SharePoint rules not evaluated while the SharePoint data is missing' {
        @($script:First | Where-Object { $_.Id -like 'SPO-*' -and $_.Status -ne 'NotEvaluated' }).Count | Should -Be 0
        (@($script:First | Where-Object { $_.Id -eq 'LBL-003' })[0]).Status | Should -Be 'Fired'
    }

    It 'rebuilds the findings from all raw data after the rerun' {
        @($script:Second | Where-Object { $_.Status -eq 'Fired' } | ForEach-Object { $_.Id } | Sort-Object) | Should -Be @($script:ExpectedFired['contoso'] | Sort-Object)
        @($script:Second | Where-Object { $_.Status -eq 'NotEvaluated' }).Count | Should -Be 0
    }
}
