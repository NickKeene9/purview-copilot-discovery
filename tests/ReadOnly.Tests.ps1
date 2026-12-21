#Requires -Version 5.1
<#
.SYNOPSIS
    Read-only guardrail: no script in this repo may change tenant state.

.DESCRIPTION
    Parses every .ps1, .psm1, and .psd1 file in the repo with the PowerShell AST (the files
    are never run) and fails on:
      - any command whose verb is not Get, Export, Connect, Disconnect, or Test, unless it
        is a local-only command on the allowlist in tests\allowlist.json
      - any Graph request that does not pass -Method GET as a literal
      - Invoke-Expression and the other denied commands
      - dynamic command names, script block factories, and denied .NET methods
      - write cmdlet names or write Graph scopes hidden in string literals

    It also checks the allowlist itself, and runs the scanner against the samples in
    tests\fixtures\readonly to prove each rule fires and clean code passes.

    No tenant connection is needed.
#>

BeforeDiscovery {
    Import-Module -Name (Join-Path -Path $PSScriptRoot -ChildPath 'helpers/Guardrails.psm1') -Force
    $script:discoveryRoot = Split-Path -Path $PSScriptRoot -Parent

    $script:scanFiles = @(
        Get-RepoFile -Root $script:discoveryRoot -Extension '.ps1', '.psm1', '.psd1' |
            ForEach-Object { @{ RelativePath = $_.RelativePath; FullName = $_.FullName } }
    )

    $fixtureFolder = Join-Path -Path $PSScriptRoot -ChildPath 'fixtures/readonly'
    $script:allFixtures = @(Get-GuardrailFixture -Folder $fixtureFolder)
    $script:violationFixtures = @($script:allFixtures | Where-Object { -not $_.IsClean })
    $script:cleanFixtures = @($script:allFixtures | Where-Object { $_.IsClean })
}

BeforeAll {
    Import-Module -Name (Join-Path -Path $PSScriptRoot -ChildPath 'helpers/Guardrails.psm1') -Force
    $script:repoRoot = Split-Path -Path $PSScriptRoot -Parent
    $script:allowlistPath = Join-Path -Path $PSScriptRoot -ChildPath 'allowlist.json'
    $script:allowlist = Get-ReadOnlyAllowlist -Path $script:allowlistPath

    function Get-ViolationReport {
        param([object[]]$Violations)
        if (-not $Violations) { return '' }
        ($Violations | ForEach-Object { '{0}:{1} [{2}] {3}' -f $_.File, $_.Line, $_.Rule, $_.Message }) -join [Environment]::NewLine
    }
}

Describe 'Read-only scan of repo scripts' {

    # Discovery-time variables are not visible when tests run, so the count is passed in as test data.
    It 'finds at least one script to scan' -TestCases @(@{ FileCount = $script:scanFiles.Count }) {
        $FileCount | Should -BeGreaterThan 0
    }

    It '<RelativePath> has no read-only violations' -ForEach $script:scanFiles {
        $text = [System.IO.File]::ReadAllText($FullName)
        $violations = @(Get-ReadOnlyViolation -ScriptText $text -RelativePath $RelativePath -Allowlist $script:allowlist)
        $violations.Count | Should -Be 0 -Because (Get-ViolationReport -Violations $violations)
    }
}

Describe 'Allowlist integrity' {

    It 'parses as JSON' {
        { Get-Content -LiteralPath $script:allowlistPath -Raw | ConvertFrom-Json } | Should -Not -Throw
    }

    It 'limits tenant verbs to exactly Get, Export, Connect, Disconnect, and Test' {
        $verbs = @($script:allowlist.TenantVerbs | Sort-Object)
        $verbs -join ',' | Should -BeExactly 'Connect,Disconnect,Export,Get,Test'
    }

    It 'has a non-empty comment on every entry' {
        $raw = $script:allowlist.Raw
        $entries = @()
        $entries += @($raw.tenantVerbs)
        $entries += @($raw.localCommands)
        $entries += @($raw.localPatterns)
        $entries += @($raw.repoFunctions)
        $entries += @($raw.constrainedCommands)
        $entries += @($raw.dynamicInvocations)
        $entries += @($raw.deniedCommands)
        $entries += @($raw.deniedMethods)
        $entries += @($raw.deniedTypeFactories)
        $entries += @($raw.testOnly.commands)
        $missing = @($entries | Where-Object {
                $null -ne $_ -and (-not $_.PSObject.Properties['comment'] -or [string]::IsNullOrWhiteSpace($_.comment))
            })
        $missing.Count | Should -Be 0 -Because (($missing | ConvertTo-Json -Compress -Depth 5) -join '; ')
    }

    It 'requires the Graph request cmdlet to use -Method GET' {
        # Matched by suffix so this file does not contain the full cmdlet name as a literal.
        $graph = @($script:allowlist.Raw.constrainedCommands | Where-Object { $_.name -like '*MgGraphRequest' })
        $graph.Count | Should -Be 1
        $method = @($graph[0].requiredParameters | Where-Object { $_.name -eq 'Method' })
        $method.Count | Should -Be 1
        $method[0].allowedValuePattern | Should -BeExactly '^GET$'
    }

    It 'lets constrained entries grant access only to the Graph request cmdlet' {
        $extra = @($script:allowlist.Raw.constrainedCommands | Where-Object {
                $name = $_.name
                $verb = $name.Substring(0, $name.IndexOf('-'))
                $byVerb = $script:allowlist.TenantVerbs -contains $verb
                $byLocal = $script:allowlist.LocalCommands -contains $name
                -not $byVerb -and -not $byLocal -and ($name -notlike '*MgGraphRequest')
            })
        $extra.Count | Should -Be 0 -Because (($extra | ForEach-Object { $_.name }) -join ', ')
    }

    It 'denies Invoke-Expression' {
        $script:allowlist.DeniedCommands | Should -Contain 'Invoke-Expression'
    }

    It 'has no local command or pattern that looks like a tenant write cmdlet' {
        $names = @($script:allowlist.LocalCommands) + @($script:allowlist.LocalPatterns) + @($script:allowlist.RepoFunctions)
        $bad = @($names | Where-Object { $_ -match $script:allowlist.TenantWriteRegex })
        $bad.Count | Should -Be 0 -Because ($bad -join ', ')
    }

    It 'lists only repo functions that are defined in the repo' {
        $defined = @{}
        foreach ($file in (Get-RepoFile -Root $script:repoRoot -Extension '.ps1', '.psm1')) {
            $tokens = $null
            $errors = $null
            $ast = [System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$errors)
            $functions = $ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true)
            foreach ($function in $functions) { $defined[$function.Name] = $file.RelativePath }
        }
        $undefined = @($script:allowlist.RepoFunctions | Where-Object { -not $defined.ContainsKey($_) })
        $undefined.Count | Should -Be 0 -Because ($undefined -join ', ')
    }

    It 'points every dynamic invocation entry at a file that exists' {
        $missing = @($script:allowlist.DynamicInvocations | Where-Object {
                -not (Test-Path -LiteralPath (Join-Path -Path $script:repoRoot -ChildPath $_.file) -PathType Leaf)
            })
        $missing.Count | Should -Be 0 -Because (($missing | ForEach-Object { $_.file }) -join ', ')
    }
}

Describe 'Scanner self-test' {

    It 'has fixtures for both outcomes' -TestCases @(@{ BadCount = $script:violationFixtures.Count; CleanCount = $script:cleanFixtures.Count }) {
        $BadCount | Should -BeGreaterThan 0
        $CleanCount | Should -BeGreaterThan 0
    }

    It 'flags <Name> with <ExpectText>' -ForEach $script:violationFixtures {
        $violations = @(Get-ReadOnlyViolation -ScriptText $ScriptText -RelativePath $RelativePath -Allowlist $script:allowlist)
        $rules = @($violations | ForEach-Object { $_.Rule })
        foreach ($expected in $Expect) {
            $alternatives = @($expected -split '\|')
            $hit = @($rules | Where-Object { $alternatives -contains $_ })
            $hit.Count | Should -BeGreaterThan 0 -Because ("expected {0}, got: {1}" -f $expected, (Get-ViolationReport -Violations $violations))
        }
    }

    It 'accepts <Name>' -ForEach $script:cleanFixtures {
        $violations = @(Get-ReadOnlyViolation -ScriptText $ScriptText -RelativePath $RelativePath -Allowlist $script:allowlist)
        $violations.Count | Should -Be 0 -Because (Get-ViolationReport -Violations $violations)
    }

    It 'allows Pester commands under tests/ but not elsewhere' {
        $sample = "Describe 'x' { It 'y' { 1 | Should -Be 1 } }"
        @(Get-ReadOnlyViolation -ScriptText $sample -RelativePath 'tests/Sample.Tests.ps1' -Allowlist $script:allowlist).Count | Should -Be 0
        @(Get-ReadOnlyViolation -ScriptText $sample -RelativePath 'collectors/Sample.ps1' -Allowlist $script:allowlist).Count | Should -BeGreaterThan 0
    }
}
