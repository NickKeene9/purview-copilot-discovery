#Requires -Version 5.1
<#
.SYNOPSIS
    Test double for Microsoft.Online.SharePoint.PowerShell. Serves SharePoint cmdlet output from fixture files.

.DESCRIPTION
    tests\SharePoint.Tests.ps1 puts this folder first on PSModulePath so the SharePoint collector
    imports it instead of the real module. It never connects to anything. Cmdlets answer only
    after Connect-SPOService.

    Like the real Get-SPOSite, personal (OneDrive) sites are left out unless
    -IncludePersonalSite $true is passed.

    Environment variables:
      PURVIEW_DISCOVERY_FAKE_SPO_DATA     Folder with Tenant.json and Site.json.
      PURVIEW_DISCOVERY_FAKE_SPO_LOG      File that receives one JSON line per call.
      PURVIEW_DISCOVERY_FAKE_SPO_FAIL     Comma-separated failures: Connect, Get-SPOTenant, or Get-SPOSite.
#>

Set-StrictMode -Version 2.0

$script:Connected = $false

function Write-FakeSpoLog {
    <#
    .SYNOPSIS
        Appends one call record to the fake's log file.
    .PARAMETER Record
        Call details.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][hashtable]$Record)
    if ($env:PURVIEW_DISCOVERY_FAKE_SPO_LOG) {
        Add-Content -LiteralPath $env:PURVIEW_DISCOVERY_FAKE_SPO_LOG -Value (ConvertTo-Json -InputObject $Record -Compress -Depth 5)
    }
}

function Test-FakeSpoFailure {
    <#
    .SYNOPSIS
        True when the named failure is switched on.
    .PARAMETER Name
        Failure name.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory = $true)][string]$Name)
    $list = @([string]$env:PURVIEW_DISCOVERY_FAKE_SPO_FAIL -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    return ($list -contains $Name)
}

function Get-FakeSpoData {
    <#
    .SYNOPSIS
        Serves one fixture file, after checking the connection and the failure switch.
    .PARAMETER Command
        Cmdlet name.
    .PARAMETER File
        Fixture file name.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][string]$Command,
        [Parameter(Mandatory = $true)][string]$File
    )
    if (-not $script:Connected) { throw ('{0}: no connection available. Use Connect-SPOService before running this command.' -f $Command) }
    if (Test-FakeSpoFailure -Name $Command) { throw ('Fake failure in {0}.' -f $Command) }
    $path = Join-Path -Path $env:PURVIEW_DISCOVERY_FAKE_SPO_DATA -ChildPath $File
    $data = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($item in @($data)) { $item }
}

function Connect-SPOService {
    <#
    .SYNOPSIS
        Fake Connect-SPOService.
    .PARAMETER Url
        Admin center URL.
    .PARAMETER UseSystemBrowser
        System browser sign-in.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Url, [bool]$UseSystemBrowser)
    Write-FakeSpoLog -Record @{ Command = 'Connect-SPOService'; Url = $Url; UseSystemBrowser = $UseSystemBrowser; UseSystemBrowserBound = $PSBoundParameters.ContainsKey('UseSystemBrowser') }
    if (Test-FakeSpoFailure -Name 'Connect') { throw 'Fake SharePoint Online sign-in failure.' }
    $script:Connected = $true
}

function Disconnect-SPOService {
    <#
    .SYNOPSIS
        Fake Disconnect-SPOService.
    #>
    [CmdletBinding()]
    param()
    Write-FakeSpoLog -Record @{ Command = 'Disconnect-SPOService' }
    $script:Connected = $false
}

function Get-SPOTenant {
    <#
    .SYNOPSIS
        Fake Get-SPOTenant.
    #>
    [CmdletBinding()]
    param()
    Write-FakeSpoLog -Record @{ Command = 'Get-SPOTenant' }
    Get-FakeSpoData -Command 'Get-SPOTenant' -File 'Tenant.json'
}

function Get-SPOSite {
    <#
    .SYNOPSIS
        Fake Get-SPOSite. Leaves out personal sites unless -IncludePersonalSite $true.
    .PARAMETER Limit
        Result limit.
    .PARAMETER Detailed
        Detailed switch.
    .PARAMETER IncludePersonalSite
        Include OneDrive sites.
    #>
    [CmdletBinding()]
    param([string]$Limit, [switch]$Detailed, [bool]$IncludePersonalSite)
    Write-FakeSpoLog -Record @{ Command = 'Get-SPOSite'; Limit = $Limit; Detailed = [bool]$Detailed; IncludePersonalSite = $IncludePersonalSite }
    Get-FakeSpoData -Command 'Get-SPOSite' -File 'Site.json' |
        Where-Object { $IncludePersonalSite -or ([string]$_.Template -notlike 'SPSPERS*') }
}

Export-ModuleMember -Function @('Connect-SPOService', 'Disconnect-SPOService', 'Get-SPOTenant', 'Get-SPOSite')
