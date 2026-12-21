#Requires -Version 5.1
<#
.SYNOPSIS
    Windows PowerShell 5.1 guardrail.

.DESCRIPTION
    The target runtime is Windows PowerShell 5.1. These tests fail on:
      - syntax that needs PowerShell 6 or 7 (ternary, ??, ??=, ?., &&, ||, background &)
      - commands, parameters, -Encoding values, and automatic variables that do not exist in 5.1
      - #Requires lines that ask for a newer version or the Core edition
      - non-ASCII bytes in .ps1, .psm1, and .psd1 files (5.1 reads BOM-less files as ANSI)

    When run under 5.1, newer syntax fails to parse. When run under PowerShell 7, the AST
    checks catch it. The self-test proves each check fires under whichever version runs it.
#>

BeforeDiscovery {
    Import-Module -Name (Join-Path -Path $PSScriptRoot -ChildPath 'helpers/Guardrails.psm1') -Force
    $root = Split-Path -Path $PSScriptRoot -Parent
    $script:psFiles = @(
        Get-RepoFile -Root $root -Extension '.ps1', '.psm1', '.psd1' |
            ForEach-Object { @{ RelativePath = $_.RelativePath; FullName = $_.FullName } }
    )
    $fixtures = @(Get-GuardrailFixture -Folder (Join-Path -Path $PSScriptRoot -ChildPath 'fixtures/compat'))
    $script:badCompat = @($fixtures | Where-Object { -not $_.IsClean })
    $script:cleanCompat = @($fixtures | Where-Object { $_.IsClean })
}

BeforeAll {
    Import-Module -Name (Join-Path -Path $PSScriptRoot -ChildPath 'helpers/Guardrails.psm1') -Force

    function Get-CompatReport {
        param([object[]]$Violations)
        if (-not $Violations) { return '' }
        ($Violations | ForEach-Object { '{0}:{1} [{2}] {3}' -f $_.File, $_.Line, $_.Rule, $_.Message }) -join [Environment]::NewLine
    }
}

Describe 'Windows PowerShell 5.1 compatibility' {

    It 'finds files to scan' -TestCases @(@{ FileCount = $script:psFiles.Count; FixtureCount = $script:badCompat.Count + $script:cleanCompat.Count }) {
        $FileCount | Should -BeGreaterThan 0
        $FixtureCount | Should -BeGreaterThan 0
    }

    It '<RelativePath> uses only 5.1 syntax, commands, and parameters' -ForEach $script:psFiles {
        $violations = @(Get-CompatibilityViolation -ScriptText ([System.IO.File]::ReadAllText($FullName)) -RelativePath $RelativePath)
        $violations.Count | Should -Be 0 -Because (Get-CompatReport -Violations $violations)
    }

    It '<RelativePath> is plain ASCII' -ForEach $script:psFiles {
        $lines = @(Get-NonAsciiLine -Path $FullName)
        $lines.Count | Should -Be 0 -Because (($lines | ForEach-Object { 'line {0} column {1}' -f $_.Line, $_.Column }) -join ', ')
    }
}

Describe 'Compatibility scanner self-test' {

    It 'flags <Name> with <ExpectText>' -ForEach $script:badCompat {
        $violations = @(Get-CompatibilityViolation -ScriptText $ScriptText -RelativePath $RelativePath)
        $rules = @($violations | ForEach-Object { $_.Rule })
        foreach ($expected in $Expect) {
            $alternatives = @($expected -split '\|')
            $hit = @($rules | Where-Object { $alternatives -contains $_ })
            $hit.Count | Should -BeGreaterThan 0 -Because ("expected {0}, got: {1}" -f $expected, (Get-CompatReport -Violations $violations))
        }
    }

    It 'accepts <Name>' -ForEach $script:cleanCompat {
        $violations = @(Get-CompatibilityViolation -ScriptText $ScriptText -RelativePath $RelativePath)
        $violations.Count | Should -Be 0 -Because (Get-CompatReport -Violations $violations)
    }
}
