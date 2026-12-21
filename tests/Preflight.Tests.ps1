#Requires -Version 5.1
<#
.SYNOPSIS
    Unit tests for lib\Preflight.ps1. No tenant connection and no real installs.

.DESCRIPTION
    Module lookups and installs are mocked, so these tests never touch the PowerShell
    Gallery or the machine's module folders.
#>

BeforeAll {
    $script:repoRoot = Split-Path -Path $PSScriptRoot -Parent
    Import-Module -Name (Join-Path -Path $script:repoRoot -ChildPath 'lib/Common.psm1') -Force
    . "$PSScriptRoot/../lib/Preflight.ps1"

    $script:desktop51 = @{ PSVersion = [version]'5.1.19041.4648'; PSEdition = 'Desktop' }
    $script:core7 = @{ PSVersion = [version]'7.4.6'; PSEdition = 'Core' }

    function Get-FakeModule {
        param([string]$Name, [string]$Version)
        [pscustomobject]@{ Name = $Name; Version = [version]$Version; ModuleBase = ('C:\Modules\{0}\{1}' -f $Name, $Version) }
    }
}

Describe 'Test-PowerShellRuntime' {

    It 'accepts Windows PowerShell 5.1 Desktop' {
        (Test-PowerShellRuntime -VersionTable $script:desktop51).IsSupported | Should -BeTrue
    }

    It 'rejects PowerShell 7 and says to use powershell.exe' {
        $result = Test-PowerShellRuntime -VersionTable $script:core7
        $result.IsSupported | Should -BeFalse
        $result.Message | Should -Match 'powershell\.exe'
    }

    It 'rejects Windows PowerShell 5.0' {
        (Test-PowerShellRuntime -VersionTable @{ PSVersion = [version]'5.0.10586'; PSEdition = 'Desktop' }).IsSupported | Should -BeFalse
    }
}

Describe 'Get-RequiredModuleList' {

    It 'lists Graph sub-modules only, never the full Microsoft.Graph bundle' {
        $names = @(Get-RequiredModuleList | ForEach-Object { $_.Name })
        $names | Should -Not -Contain 'Microsoft.Graph'
        foreach ($name in @('Microsoft.Graph.Authentication', 'Microsoft.Graph.Identity.DirectoryManagement', 'Microsoft.Graph.Users', 'Microsoft.Graph.Groups', 'ExchangeOnlineManagement', 'Microsoft.Online.SharePoint.PowerShell')) {
            $names | Should -Contain $name
        }
    }

    It 'lists only what the selected sections need' {
        $names = @(Get-RequiredModuleList -Section 'SharePoint' | ForEach-Object { $_.Name })
        $names -join ',' | Should -BeExactly 'Microsoft.Online.SharePoint.PowerShell'
    }

    It 'pins ExchangeOnlineManagement to major version 3' {
        $exo = @(Get-RequiredModuleList -Section 'Purview') | Where-Object { $_.Name -eq 'ExchangeOnlineManagement' }
        $exo.MaximumMajor | Should -Be 3
    }
}

Describe 'Test-RequiredModule' {

    It 'reports Present, Missing, and Unsupported' {
        Mock Get-Module -ParameterFilter { $Name -eq 'ExchangeOnlineManagement' } -MockWith { Get-FakeModule -Name 'ExchangeOnlineManagement' -Version '2.0.5' }
        Mock Get-Module -ParameterFilter { $Name -eq 'Microsoft.Online.SharePoint.PowerShell' } -MockWith { Get-FakeModule -Name 'Microsoft.Online.SharePoint.PowerShell' -Version '16.0.25000.12000' }
        Mock Get-Module -ParameterFilter { $Name -like 'Microsoft.Graph.*' } -MockWith { }

        $records = @(Test-RequiredModule -Module (Get-RequiredModuleList))
        ($records | Where-Object { $_.Name -eq 'ExchangeOnlineManagement' }).Status | Should -BeExactly 'Unsupported'
        ($records | Where-Object { $_.Name -eq 'Microsoft.Online.SharePoint.PowerShell' }).Status | Should -BeExactly 'Present'
        ($records | Where-Object { $_.Name -eq 'Microsoft.Graph.Users' }).Status | Should -BeExactly 'Missing'
    }

    It 'rejects ExchangeOnlineManagement 4.x and accepts 3.x' {
        Mock Get-Module -MockWith { Get-FakeModule -Name 'ExchangeOnlineManagement' -Version '4.0.0' }
        (Test-RequiredModule -Module (Get-RequiredModuleList -Section 'Purview')).Status | Should -BeExactly 'Unsupported'
        Mock Get-Module -MockWith { @((Get-FakeModule -Name 'ExchangeOnlineManagement' -Version '4.0.0'), (Get-FakeModule -Name 'ExchangeOnlineManagement' -Version '3.7.1')) }
        $record = Test-RequiredModule -Module (Get-RequiredModuleList -Section 'Purview')
        $record.Status | Should -BeExactly 'Present'
        $record.Version | Should -BeExactly '3.7.1'
    }
}

Describe 'Get-GraphModuleVersion' {

    It 'returns the newest version installed for all four sub-modules' {
        Mock Get-Module -ParameterFilter { $Name -eq 'Microsoft.Graph.Authentication' } -MockWith { @((Get-FakeModule -Name 'a' -Version '2.25.0'), (Get-FakeModule -Name 'a' -Version '2.26.1')) }
        Mock Get-Module -ParameterFilter { $Name -ne 'Microsoft.Graph.Authentication' } -MockWith { Get-FakeModule -Name 'b' -Version '2.25.0' }
        Get-GraphModuleVersion | Should -BeExactly '2.25.0'
    }

    It 'returns null when the sub-modules share no version' {
        Mock Get-Module -ParameterFilter { $Name -eq 'Microsoft.Graph.Authentication' } -MockWith { Get-FakeModule -Name 'a' -Version '2.26.1' }
        Mock Get-Module -ParameterFilter { $Name -ne 'Microsoft.Graph.Authentication' } -MockWith { Get-FakeModule -Name 'b' -Version '2.25.0' }
        Get-GraphModuleVersion | Should -BeNullOrEmpty
    }
}

Describe 'Install-MissingModule' {

    It 'installs for the current user only, from PSGallery, within the major version' {
        Mock Install-Module -MockWith { }
        $record = [pscustomobject]@{ Name = 'ExchangeOnlineManagement'; MinimumVersion = '3.0.0'; MaximumMajor = 3 }
        Install-MissingModule -Module $record | Should -BeTrue
        Should -Invoke Install-Module -Times 1 -Exactly -ParameterFilter {
            $Scope -eq 'CurrentUser' -and $Name -eq 'ExchangeOnlineManagement' -and $Repository -eq 'PSGallery' -and $MaximumVersion -eq '3.999.999'
        }
    }

    It 'returns false and warns when the install fails' {
        Mock Install-Module -MockWith { throw 'gallery unreachable' }
        $record = [pscustomobject]@{ Name = 'Microsoft.Graph.Users'; MinimumVersion = '2.0.0'; MaximumMajor = $null }
        Install-MissingModule -Module $record -WarningAction SilentlyContinue | Should -BeFalse
    }
}

Describe 'Invoke-Preflight' {

    BeforeEach {
        Mock Unblock-RepoScript -MockWith { 0 }
        Mock Write-PreflightNotice -MockWith { }
    }

    It 'fails fast on PowerShell 7 without checking modules' {
        Mock Test-RequiredModule -MockWith { }
        $result = Invoke-Preflight -RepoRoot $script:repoRoot -Section 'SharePoint' -TenantName 'contoso' -VersionTable $script:core7 -WarningAction SilentlyContinue 6>$null
        $result.Passed | Should -BeFalse
        Should -Invoke Test-RequiredModule -Times 0 -Exactly
    }

    It 'fails when a module is missing and -InstallMissing is not set' {
        Mock Test-RequiredModule -MockWith { [pscustomobject]@{ Name = 'Microsoft.Online.SharePoint.PowerShell'; Status = 'Missing'; Version = $null; MinimumVersion = $null; MaximumMajor = $null; Sections = @('SharePoint') } }
        Mock Install-MissingModule -MockWith { $true }
        $result = Invoke-Preflight -RepoRoot $script:repoRoot -Section 'SharePoint' -TenantName 'contoso' -VersionTable $script:desktop51 -WarningAction SilentlyContinue 6>$null
        $result.Passed | Should -BeFalse
        Should -Invoke Install-MissingModule -Times 0 -Exactly
        ($result.Messages -join ' ') | Should -Match '-InstallMissing'
    }

    It 'installs missing modules with -InstallMissing, then passes' {
        $script:installCalls = 0
        Mock Install-MissingModule -MockWith { $script:installCalls++; $true }
        Mock Test-RequiredModule -MockWith {
            $state = 'Missing'
            if ($script:installCalls -gt 0) { $state = 'Present' }
            [pscustomobject]@{ Name = 'Microsoft.Online.SharePoint.PowerShell'; Status = $state; Version = '16.0.1'; MinimumVersion = $null; MaximumMajor = $null; Sections = @('SharePoint') }
        }
        $result = Invoke-Preflight -RepoRoot $script:repoRoot -Section 'SharePoint' -TenantName 'contoso' -VersionTable $script:desktop51 -InstallMissing -WarningAction SilentlyContinue 6>$null
        $result.Passed | Should -BeTrue
        Should -Invoke Install-MissingModule -Times 1 -Exactly
    }

    It 'fails when Licensing runs and the Graph sub-modules have different versions' {
        Mock Test-RequiredModule -MockWith { [pscustomobject]@{ Name = 'Microsoft.Graph.Users'; Status = 'Present'; Version = '2.25.0'; MinimumVersion = '2.0.0'; MaximumMajor = $null; Sections = @('Licensing') } }
        Mock Get-GraphModuleVersion -MockWith { $null }
        $result = Invoke-Preflight -RepoRoot $script:repoRoot -Section 'Licensing' -TenantName 'contoso' -VersionTable $script:desktop51 -WarningAction SilentlyContinue 6>$null
        $result.Passed | Should -BeFalse
        ($result.Messages -join ' ') | Should -Match 'same version'
    }

    It 'passes and records module versions when everything is present' {
        Mock Test-RequiredModule -MockWith { [pscustomobject]@{ Name = 'Microsoft.Graph.Users'; Status = 'Present'; Version = '2.25.0'; MinimumVersion = '2.0.0'; MaximumMajor = $null; Sections = @('Licensing') } }
        Mock Get-GraphModuleVersion -MockWith { '2.25.0' }
        $result = Invoke-Preflight -RepoRoot $script:repoRoot -Section 'Licensing' -TenantName 'contoso' -VersionTable $script:desktop51 6>$null
        $result.Passed | Should -BeTrue
        $result.GraphVersion | Should -BeExactly '2.25.0'
        @($result.Modules)[0].Version | Should -BeExactly '2.25.0'
    }
}

Describe 'Write-PreflightNotice' {

    It 'prints the Graph consent warning and the SharePoint admin URL' {
        $output = Write-PreflightNotice -Section 'Licensing', 'SharePoint' -TenantName 'contoso' 6>&1 | Out-String
        $output | Should -Match 'do NOT check "Consent on behalf of your organization"'
        $output | Should -Match 'https://contoso-admin\.sharepoint\.com'
        $output | Should -Not -Match 'Content Explorer List Viewer'
    }
}

Describe 'Optional modules' {
    It 'lists ImportExcel as optional, for Findings.xlsx' {
        $optional = @(Get-OptionalModuleList)
        @($optional | ForEach-Object { $_.Name }) | Should -Be @('ImportExcel')
        $optional[0].Purpose | Should -Be 'Findings.xlsx'
        @(Get-RequiredModuleList | ForEach-Object { $_.Name }) | Should -Not -Contain 'ImportExcel'
    }
}
