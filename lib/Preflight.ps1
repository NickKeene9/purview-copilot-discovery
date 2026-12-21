#Requires -Version 5.1
<#
.SYNOPSIS
    Preflight checks that run before any sign-in.

.DESCRIPTION
    Dot-sourced by Invoke-PurviewDiscovery.ps1. Defines functions only.

    Invoke-Preflight:
      1. Confirms Windows PowerShell 5.1 (Desktop edition).
      2. Runs Unblock-File on every .ps1, .psm1, and .psd1 file in the repo.
      3. Checks the modules the selected sections need, and installs missing ones for
         the current user when -InstallMissing is set.
      4. Prints the roles each section needs and the sign-in prompts to expect.
      5. Returns the module versions for the run manifest.

    Detecting a pasted script happens in Invoke-PurviewDiscovery.ps1 itself, before this
    file is loaded, because a pasted script cannot find this file.

    Requires lib\Common.psm1 to be imported first.
#>

function Test-PowerShellRuntime {
    <#
    .SYNOPSIS
        Checks that the session is Windows PowerShell 5.1 (Desktop edition).
    .PARAMETER VersionTable
        Version table to check. Default: $PSVersionTable. Tests pass a fake one.
    .OUTPUTS
        PSCustomObject with IsSupported, Edition, Version, and Message.
    .EXAMPLE
        (Test-PowerShellRuntime).IsSupported
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [System.Collections.IDictionary]$VersionTable = $PSVersionTable
    )
    $version = [version]'0.0'
    if ($VersionTable.Contains('PSVersion') -and $null -ne $VersionTable['PSVersion']) {
        $version = [version]$VersionTable['PSVersion'].ToString()
    }
    $edition = 'Desktop'
    if ($VersionTable.Contains('PSEdition') -and $VersionTable['PSEdition']) {
        $edition = [string]$VersionTable['PSEdition']
    }

    $supported = ($edition -eq 'Desktop') -and ($version.Major -eq 5) -and ($version.Minor -eq 1)
    $message = 'Windows PowerShell {0} ({1}).' -f $version, $edition
    if (-not $supported) {
        $message = ('This is PowerShell {0} ({1}). Run the discovery from Windows PowerShell 5.1: open "Windows PowerShell" (powershell.exe), not "PowerShell 7" (pwsh.exe). The SharePoint Online module is most reliable on 5.1.' -f $version, $edition)
    }
    [pscustomobject]@{
        IsSupported = $supported
        Edition     = $edition
        Version     = $version.ToString()
        Message     = $message
    }
}

function Get-RequiredModuleList {
    <#
    .SYNOPSIS
        Lists the modules each section needs.
    .DESCRIPTION
        Graph is checked as sub-modules only. The full Microsoft.Graph bundle is never
        required or installed.
    .PARAMETER Section
        Sections to include. Default: all.
    .OUTPUTS
        PSCustomObject with Name, MinimumVersion, MaximumMajor, and Sections.
    .EXAMPLE
        Get-RequiredModuleList -Section Licensing, SharePoint
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [string[]]$Section = (Get-SectionName)
    )
    # VERIFY: minimum versions. Graph 2.x is assumed for Connect-MgGraph -NoWelcome.
    $all = @(
        [pscustomobject]@{ Name = 'Microsoft.Graph.Authentication'; MinimumVersion = '2.0.0'; MaximumMajor = $null; Sections = @('Licensing') }
        [pscustomobject]@{ Name = 'Microsoft.Graph.Identity.DirectoryManagement'; MinimumVersion = '2.0.0'; MaximumMajor = $null; Sections = @('Licensing') }
        [pscustomobject]@{ Name = 'Microsoft.Graph.Users'; MinimumVersion = '2.0.0'; MaximumMajor = $null; Sections = @('Licensing') }
        [pscustomobject]@{ Name = 'Microsoft.Graph.Groups'; MinimumVersion = '2.0.0'; MaximumMajor = $null; Sections = @('Licensing') }
        [pscustomobject]@{ Name = 'ExchangeOnlineManagement'; MinimumVersion = '3.0.0'; MaximumMajor = 3; Sections = @('Purview', 'ContentExplorer', 'ActivityExplorer') }
        [pscustomobject]@{ Name = 'Microsoft.Online.SharePoint.PowerShell'; MinimumVersion = $null; MaximumMajor = $null; Sections = @('SharePoint') }
    )
    $all | Where-Object {
        $sections = $_.Sections
        @($Section | Where-Object { $sections -contains $_ }).Count -gt 0
    }
}

function Get-OptionalModuleList {
    <#
    .SYNOPSIS
        Returns the optional modules: a run never needs them, and a missing one only skips an
        extra output.
    .DESCRIPTION
        ImportExcel writes Findings.xlsx (no Excel install, no COM). Without it the run writes
        Findings.csv, Findings.md, and findings\<RuleId>.csv as usual.
    .EXAMPLE
        Get-OptionalModuleList
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param()
    [pscustomobject]@{ Name = 'ImportExcel'; MinimumVersion = '7.0.0'; MaximumMajor = $null; Sections = @(); Purpose = 'Findings.xlsx' }
}

function Test-RequiredModule {
    <#
    .SYNOPSIS
        Checks which required modules are installed in a supported version.
    .PARAMETER Module
        Module requirements from Get-RequiredModuleList.
    .OUTPUTS
        PSCustomObject per module: Name, Status (Present, Missing, Unsupported), Version, Path,
        MinimumVersion, MaximumMajor, Sections.
    .EXAMPLE
        Test-RequiredModule -Module (Get-RequiredModuleList)
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]]$Module
    )
    foreach ($requirement in $Module) {
        $installed = @(Get-Module -ListAvailable -Name $requirement.Name | Sort-Object -Property Version -Descending)
        $minimum = $null
        if ($requirement.MinimumVersion) { $minimum = [version]$requirement.MinimumVersion }
        $usable = @($installed | Where-Object {
                (($null -eq $minimum) -or ($_.Version -ge $minimum)) -and
                (($null -eq $requirement.MaximumMajor) -or ($_.Version.Major -le $requirement.MaximumMajor))
            })

        $state = 'Missing'
        $chosen = $null
        if ($usable.Count -gt 0) {
            $state = 'Present'
            $chosen = $usable[0]
        }
        elseif ($installed.Count -gt 0) {
            $state = 'Unsupported'
            $chosen = $installed[0]
        }

        $version = $null
        $path = $null
        if ($chosen) {
            $version = $chosen.Version.ToString()
            $path = $chosen.ModuleBase
        }
        [pscustomobject]@{
            Name           = $requirement.Name
            Status         = $state
            Version        = $version
            Path           = $path
            MinimumVersion = $requirement.MinimumVersion
            MaximumMajor   = $requirement.MaximumMajor
            Sections       = $requirement.Sections
        }
    }
}

function Get-GraphModuleVersion {
    <#
    .SYNOPSIS
        Finds the newest version installed for every required Graph sub-module.
    .DESCRIPTION
        Graph sub-modules must be loaded at the same version, or imports fail with assembly
        errors. Returns that version, or null when no single version is installed for all of them.
    .PARAMETER Name
        Graph sub-module names.
    .OUTPUTS
        System.String or null.
    .EXAMPLE
        Get-GraphModuleVersion
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [string[]]$Name = @('Microsoft.Graph.Authentication', 'Microsoft.Graph.Identity.DirectoryManagement', 'Microsoft.Graph.Users', 'Microsoft.Graph.Groups')
    )
    $common = $null
    foreach ($moduleName in $Name) {
        $versions = @(Get-Module -ListAvailable -Name $moduleName | ForEach-Object { $_.Version.ToString() } | Sort-Object -Unique)
        if ($null -eq $common) {
            $common = $versions
        }
        else {
            $common = @($common | Where-Object { $versions -contains $_ })
        }
        if ($common.Count -eq 0) { return $null }
    }
    if ($null -eq $common) { return $null }
    return ($common | Sort-Object -Property { [version]$_ } -Descending | Select-Object -First 1)
}

function Install-MissingModule {
    <#
    .SYNOPSIS
        Installs one missing module from the PowerShell Gallery for the current user only.
    .DESCRIPTION
        Uses -Scope CurrentUser, so nothing is installed machine-wide. Turns on TLS 1.2 for
        this process, which older Windows builds need to reach the gallery.
    .PARAMETER Module
        One record from Test-RequiredModule.
    .OUTPUTS
        System.Boolean, true when the install succeeded.
    .EXAMPLE
        Install-MissingModule -Module $record
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)]$Module
    )
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $options = @{
        Name       = $Module.Name
        Repository = 'PSGallery'
        Force      = $true
    }
    if ($Module.MinimumVersion) { $options['MinimumVersion'] = $Module.MinimumVersion }
    if ($null -ne $Module.MaximumMajor) { $options['MaximumVersion'] = ('{0}.999.999' -f $Module.MaximumMajor) }
    try {
        Write-Step -Message ('Installing {0} for the current user' -f $Module.Name)
        Install-Module @options -Scope CurrentUser -ErrorAction Stop
        return $true
    }
    catch {
        Write-Warn -Message ('Could not install {0}: {1}' -f $Module.Name, $_.Exception.Message)
        return $false
    }
}

function Unblock-RepoScript {
    <#
    .SYNOPSIS
        Runs Unblock-File on every .ps1, .psm1, and .psd1 file in the repo.
    .DESCRIPTION
        Files downloaded as a zip carry a mark that makes Windows PowerShell refuse to load
        them under the RemoteSigned policy. Skips the Output, Imports, and .git folders.
    .PARAMETER RepoRoot
        Repo root folder.
    .OUTPUTS
        System.Int32 number of files processed.
    .EXAMPLE
        Unblock-RepoScript -RepoRoot $PSScriptRoot
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Mandatory = $true)][string]$RepoRoot
    )
    if (-not (Get-Command -Name Unblock-File -ErrorAction SilentlyContinue)) { return 0 }
    $root = (Get-FullPath -Path $RepoRoot).TrimEnd('\', '/')
    $skip = @('Output', 'Imports', '.git')
    $files = @(
        Get-ChildItem -LiteralPath $root -Recurse -File -ErrorAction SilentlyContinue |
            Where-Object { @('.ps1', '.psm1', '.psd1') -contains $_.Extension.ToLowerInvariant() } |
            Where-Object {
                $relative = $_.FullName.Substring($root.Length).TrimStart('\', '/')
                $first = ($relative -split '[\\/]')[0]
                -not ($skip -contains $first)
            }
    )
    foreach ($file in $files) {
        try {
            Unblock-File -LiteralPath $file.FullName -ErrorAction Stop
        }
        catch {
            Write-Warn -Message ('Could not unblock {0}: {1}' -f $file.FullName, $_.Exception.Message)
        }
    }
    return $files.Count
}

function Write-PreflightNotice {
    <#
    .SYNOPSIS
        Prints the roles each selected section needs and the sign-in prompts to expect.
    .PARAMETER Section
        Sections that will run.
    .PARAMETER TenantName
        Tenant name, used in the SharePoint admin URL.
    .EXAMPLE
        Write-PreflightNotice -Section Licensing, Purview, SharePoint -TenantName contoso
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification = 'Operator console output. In 5.1 Write-Host writes to the information stream, so transcripts capture it.')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string[]]$Section,
        [Parameter(Mandatory = $true)][string]$TenantName
    )
    # VERIFY: least-privilege roles, especially for Activity explorer, against current Microsoft documentation.
    $notes = [ordered]@{
        'Licensing'        = @(
            'Sign-in: Microsoft Graph (one prompt).',
            'Scopes requested (read only): Organization.Read.All, User.Read.All, Group.Read.All, Directory.Read.All.',
            'If a consent prompt appears, do NOT check "Consent on behalf of your organization". That would leave a tenant-wide grant.',
            'Roles: Global Administrator, or Global Reader.'
        )
        'Purview'          = @(
            'Sign-ins: Exchange Online, then Security & Compliance PowerShell (two prompts, same account).',
            'Roles: Global Administrator, or Global Reader plus Compliance Administrator (or a Purview reader role).'
        )
        'SharePoint'       = @(
            ('Sign-in: SharePoint Online admin center (https://{0}-admin.sharepoint.com).' -f $TenantName),
            'Roles: Global Administrator, or SharePoint Administrator.'
        )
        'ContentExplorer'  = @(
            'Experimental. Sign-in: Security & Compliance PowerShell.',
            'Roles: Content Explorer List Viewer, in addition to the Purview roles.'
        )
        'ActivityExplorer' = @(
            'Experimental. Sign-in: Security & Compliance PowerShell.',
            'Roles: a role with Activity explorer access, for example Compliance Administrator.'
        )
    }
    Write-Step -Message 'Sections, sign-in prompts, and roles:'
    foreach ($name in $notes.Keys) {
        if (-not ($Section -contains $name)) { continue }
        Write-Host ('    {0}' -f $name) -ForegroundColor Cyan
        foreach ($line in $notes[$name]) { Write-Step -Message $line -Level Detail }
    }
    Write-Step -Message 'Each section runs in its own PowerShell process and signs in on its own. Sign in with the same admin account each time.'
    Write-Step -Message 'Nothing in this tool changes the tenant. Output stays in the run folder on this machine.'
}

function Invoke-Preflight {
    <#
    .SYNOPSIS
        Runs every preflight check before any sign-in.
    .PARAMETER RepoRoot
        Repo root folder.
    .PARAMETER Section
        Sections that will run.
    .PARAMETER TenantName
        Tenant name, for the notice.
    .PARAMETER InstallMissing
        Install missing modules for the current user.
    .PARAMETER VersionTable
        Version table to check. Default: $PSVersionTable. Tests pass a fake one.
    .OUTPUTS
        PSCustomObject with Passed, Runtime, Modules, GraphVersion, UnblockedFiles, and Messages.
    .EXAMPLE
        $preflight = Invoke-Preflight -RepoRoot $PSScriptRoot -Section Licensing -TenantName contoso
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][string]$RepoRoot,
        [Parameter(Mandatory = $true)][string[]]$Section,
        [Parameter(Mandatory = $true)][string]$TenantName,
        [switch]$InstallMissing,
        [System.Collections.IDictionary]$VersionTable = $PSVersionTable
    )
    Write-Section -Title 'Preflight'
    $messages = New-Object System.Collections.Generic.List[string]
    $result = [pscustomobject]@{
        Passed         = $false
        Runtime        = $null
        Modules        = @()
        GraphVersion   = $null
        UnblockedFiles = 0
        Messages       = $messages
        Optional       = @()
    }

    $runtime = Test-PowerShellRuntime -VersionTable $VersionTable
    $result.Runtime = $runtime
    if (-not $runtime.IsSupported) {
        $messages.Add($runtime.Message)
        Write-Warn -Message $runtime.Message
        return $result
    }
    Write-Step -Message $runtime.Message -Level Ok

    $result.UnblockedFiles = Unblock-RepoScript -RepoRoot $RepoRoot
    Write-Step -Message ('Unblocked {0} script file(s) in the repo.' -f $result.UnblockedFiles) -Level Ok

    $required = @(Get-RequiredModuleList -Section $Section)
    $modules = @(Test-RequiredModule -Module $required)
    $needed = @($modules | Where-Object { $_.Status -ne 'Present' })
    if ($needed.Count -gt 0 -and $InstallMissing) {
        foreach ($record in $needed) { [void](Install-MissingModule -Module $record) }
        $modules = @(Test-RequiredModule -Module $required)
        $needed = @($modules | Where-Object { $_.Status -ne 'Present' })
    }
    $result.Modules = $modules

    foreach ($record in $modules) {
        if ($record.Status -eq 'Present') {
            Write-Step -Message ('{0} {1}' -f $record.Name, $record.Version) -Level Ok
        }
    }
    foreach ($record in $needed) {
        $range = 'any version'
        if ($record.MinimumVersion) { $range = 'version {0} or later' -f $record.MinimumVersion }
        if ($null -ne $record.MaximumMajor) { $range = '{0}, major version {1}' -f $range, $record.MaximumMajor }
        $text = '{0} is {1} (needs {2}). Install it with: Install-Module -Name {0} -Scope CurrentUser, or rerun with -InstallMissing.' -f $record.Name, $record.Status.ToLowerInvariant(), $range
        if ($record.Status -eq 'Unsupported') { $text = '{0} Found version {1}.' -f $text, $record.Version }
        $messages.Add($text)
        Write-Warn -Message $text
    }

    # Optional modules never fail preflight. A missing one is installed with -InstallMissing;
    # otherwise the step that needs it warns once, with the install command, and is skipped.
    $optionalList = @(Get-OptionalModuleList)
    $optional = @(Test-RequiredModule -Module $optionalList)
    $optionalNeeded = @($optional | Where-Object { $_.Status -ne 'Present' })
    if ($optionalNeeded.Count -gt 0 -and $InstallMissing) {
        foreach ($record in $optionalNeeded) { [void](Install-MissingModule -Module $record) }
        $optional = @(Test-RequiredModule -Module $optionalList)
    }
    $result.Optional = $optional
    foreach ($record in $optional) {
        $purpose = 'an optional output'
        $match = @($optionalList | Where-Object { $_.Name -eq $record.Name })
        if ($match.Count -gt 0) { $purpose = $match[0].Purpose }
        if ($record.Status -eq 'Present') { Write-Step -Message ('{0} {1} (optional, for {2})' -f $record.Name, $record.Version, $purpose) -Level Ok }
        else { Write-Step -Message ('{0} is not installed (optional, for {1}). The run continues without it.' -f $record.Name, $purpose) -Level Detail }
    }

    if (@($Section | Where-Object { $_ -eq 'Licensing' }).Count -gt 0) {
        $result.GraphVersion = Get-GraphModuleVersion
        if ($needed.Count -eq 0 -and -not $result.GraphVersion) {
            $text = 'The Microsoft.Graph sub-modules are installed at different versions. Install the same version of all four, for example: Install-Module -Name Microsoft.Graph.Authentication, Microsoft.Graph.Identity.DirectoryManagement, Microsoft.Graph.Users, Microsoft.Graph.Groups -Scope CurrentUser -Force'
            $messages.Add($text)
            Write-Warn -Message $text
        }
    }

    Write-PreflightNotice -Section $Section -TenantName $TenantName
    $result.Passed = ($needed.Count -eq 0) -and (($result.GraphVersion) -or -not (@($Section) -contains 'Licensing'))
    return $result
}
