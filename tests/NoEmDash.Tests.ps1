#Requires -Version 5.1
<#
.SYNOPSIS
    Fails if any repo file contains U+2014 (em dash).

.DESCRIPTION
    Scans every tracked file, plus new files that .gitignore does not exclude, for the
    em dash character in UTF-8 or UTF-16. Script and data files are also checked for code
    that would produce the character at run time (a char cast, a \u escape, or an HTML
    entity), because the rule covers generated reports and console output too.

    Known binary formats are skipped. tests\helpers\Guardrails.psm1 is exempt from the
    escape check only, because it holds the pattern the check uses.
#>

BeforeDiscovery {
    Import-Module -Name (Join-Path -Path $PSScriptRoot -ChildPath 'helpers/Guardrails.psm1') -Force
    $root = Split-Path -Path $PSScriptRoot -Parent
    $binary = @('.png', '.jpg', '.jpeg', '.gif', '.ico', '.bmp', '.zip', '.dll', '.exe', '.pdf', '.docx', '.xlsx', '.pptx', '.nupkg')
    $script:repoFiles = @(
        Get-RepoFile -Root $root |
            Where-Object { -not ($binary -contains [System.IO.Path]::GetExtension($_.RelativePath).ToLowerInvariant()) } |
            ForEach-Object { @{ RelativePath = $_.RelativePath; FullName = $_.FullName } }
    )
}

BeforeAll {
    Import-Module -Name (Join-Path -Path $PSScriptRoot -ChildPath 'helpers/Guardrails.psm1') -Force
    $script:escapeExempt = @('tests/helpers/Guardrails.psm1')
    $script:escapeExtensions = @('.ps1', '.psm1', '.psd1', '.json', '.template', '.md', '.txt', '.csv')
}

Describe 'No em dash (U+2014) in the repo' {

    # Discovery-time variables are not visible when tests run, so the count is passed in as test data.
    It 'finds files to scan' -TestCases @(@{ FileCount = $script:repoFiles.Count }) {
        $FileCount | Should -BeGreaterThan 0
    }

    It '<RelativePath> has no em dash' -ForEach $script:repoFiles {
        $extension = [System.IO.Path]::GetExtension($RelativePath).ToLowerInvariant()
        $checkEscapes = ($script:escapeExtensions -contains $extension) -and -not ($script:escapeExempt -contains $RelativePath)
        $found = @(Get-EmDashMatch -Path $FullName -IncludeEscapes:$checkEscapes)
        $report = ($found | ForEach-Object { 'line {0} ({1}): {2}' -f $_.Line, $_.Kind, $_.Text }) -join [Environment]::NewLine
        $found.Count | Should -Be 0 -Because $report
    }
}

Describe 'Em dash scanner self-test' {

    BeforeAll {
        # Built from arithmetic so this file holds neither the character nor an escape for it.
        $script:dash = [string][char](0x2000 + 0x14)
    }

    It 'finds the character in a UTF-8 file' {
        $path = Join-Path -Path $TestDrive -ChildPath 'utf8.md'
        [System.IO.File]::WriteAllText($path, ("line one`nbad" + $script:dash + "line`n"), (New-Object System.Text.UTF8Encoding($false)))
        $found = @(Get-EmDashMatch -Path $path)
        $found.Count | Should -Be 1
        $found[0].Line | Should -Be 2
    }

    It 'finds the character in a UTF-16 file' {
        $path = Join-Path -Path $TestDrive -ChildPath 'utf16.txt'
        [System.IO.File]::WriteAllText($path, ('a' + $script:dash + 'b'), [System.Text.Encoding]::Unicode)
        @(Get-EmDashMatch -Path $path).Count | Should -Be 1
    }

    It 'finds an escape that would produce the character' {
        $path = Join-Path -Path $TestDrive -ChildPath 'escape.ps1'
        $sample = 'Write-Output ("a" + [char]0x' + '2014 + "b")'
        [System.IO.File]::WriteAllText($path, $sample)
        @(Get-EmDashMatch -Path $path -IncludeEscapes).Count | Should -Be 1
        @(Get-EmDashMatch -Path $path).Count | Should -Be 0
    }

    It 'passes a clean file with en dashes and hyphens' {
        $path = Join-Path -Path $TestDrive -ChildPath 'clean.md'
        $enDash = [string][char](0x2000 + 0x13)
        [System.IO.File]::WriteAllText($path, ('2020' + $enDash + '2026, read-only, a - b'), (New-Object System.Text.UTF8Encoding($false)))
        @(Get-EmDashMatch -Path $path -IncludeEscapes).Count | Should -Be 0
    }
}
