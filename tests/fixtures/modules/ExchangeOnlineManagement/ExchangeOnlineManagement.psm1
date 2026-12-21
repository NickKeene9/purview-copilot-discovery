#Requires -Version 5.1
<#
.SYNOPSIS
    Test double for ExchangeOnlineManagement. Serves Exchange and IPPS cmdlet output from fixture files.

.DESCRIPTION
    tests\Purview.Tests.ps1 puts this folder first on PSModulePath so the Purview collector
    imports it instead of the real module. It never connects to anything. Exchange cmdlets
    answer only after the Exchange connect, IPPS cmdlets only after the IPPS connect.

    Like the real sessions, Get-AdminAuditLogConfig answers from the session connected last,
    and the IPPS copy reports UnifiedAuditLogIngestionEnabled as False. A collector that reads
    it after connecting IPPS gets the wrong value, which the tests catch.

    Environment variables:
      PURVIEW_DISCOVERY_FAKE_EXO_DATA     Folder with one JSON file per cmdlet noun (Label.json, ...).
      PURVIEW_DISCOVERY_FAKE_EXO_LOG      File that receives one JSON line per call.
      PURVIEW_DISCOVERY_FAKE_EXO_FAIL     Comma-separated failures: ConnectExchange, ConnectIPPS, or a cmdlet name.
#>

Set-StrictMode -Version 2.0

$script:ExchangeConnected = $false
$script:IppsConnected = $false
$script:LastSession = ''

function Write-FakeExoLog {
    <#
    .SYNOPSIS
        Appends one call record to the fake's log file.
    .PARAMETER Record
        Call details.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][hashtable]$Record)
    if ($env:PURVIEW_DISCOVERY_FAKE_EXO_LOG) {
        Add-Content -LiteralPath $env:PURVIEW_DISCOVERY_FAKE_EXO_LOG -Value (ConvertTo-Json -InputObject $Record -Compress -Depth 5)
    }
}

function Test-FakeExoFailure {
    <#
    .SYNOPSIS
        True when the named failure is switched on.
    .PARAMETER Name
        Failure name.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory = $true)][string]$Name)
    $list = @([string]$env:PURVIEW_DISCOVERY_FAKE_EXO_FAIL -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    return ($list -contains $Name)
}

function Get-FakeExoData {
    <#
    .SYNOPSIS
        Serves one fixture file for a cmdlet, after checking its session and failure switch.
    .PARAMETER Command
        Cmdlet name, for example Get-Label.
    .PARAMETER Session
        Exchange or IPPS.
    .PARAMETER Parameters
        Bound parameters, for the log.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][string]$Command,
        [Parameter(Mandatory = $true)][ValidateSet('Exchange', 'IPPS')][string]$Session,
        [hashtable]$Parameters = @{}
    )
    Write-FakeExoLog -Record @{ Command = $Command; Session = $Session; Parameters = $Parameters }
    if ($Session -eq 'Exchange' -and -not $script:ExchangeConnected) { throw ('{0}: not connected to Exchange Online.' -f $Command) }
    if ($Session -eq 'IPPS' -and -not $script:IppsConnected) { throw ('{0}: not connected to Security and Compliance.' -f $Command) }
    if (Test-FakeExoFailure -Name $Command) { throw ('Fake failure in {0}.' -f $Command) }
    $noun = $Command.Substring($Command.IndexOf('-') + 1)
    $path = Join-Path -Path $env:PURVIEW_DISCOVERY_FAKE_EXO_DATA -ChildPath ($noun + '.json')
    $data = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($item in @($data)) { $item }
}

function Connect-ExchangeOnline {
    <#
    .SYNOPSIS
        Fake Connect-ExchangeOnline.
    .PARAMETER UserPrincipalName
        Admin UPN.
    .PARAMETER ShowBanner
        Banner switch.
    .PARAMETER DisableWAM
        WAM switch.
    #>
    [CmdletBinding()]
    param([string]$UserPrincipalName, [switch]$ShowBanner, [switch]$DisableWAM)
    Write-FakeExoLog -Record @{ Command = 'Connect-ExchangeOnline'; UserPrincipalName = $UserPrincipalName; ShowBanner = [bool]$ShowBanner; DisableWAM = [bool]$DisableWAM }
    if (Test-FakeExoFailure -Name 'ConnectExchange') { throw 'Fake Exchange Online sign-in failure.' }
    $script:ExchangeConnected = $true
    $script:LastSession = 'Exchange'
}

function Connect-IPPSSession {
    <#
    .SYNOPSIS
        Fake Connect-IPPSSession. Like the real one, it has no -Device parameter.
    .PARAMETER UserPrincipalName
        Admin UPN.
    .PARAMETER ShowBanner
        Banner switch.
    .PARAMETER DisableWAM
        WAM switch.
    #>
    [CmdletBinding()]
    param([string]$UserPrincipalName, [switch]$ShowBanner, [switch]$DisableWAM)
    Write-FakeExoLog -Record @{ Command = 'Connect-IPPSSession'; UserPrincipalName = $UserPrincipalName; ShowBanner = [bool]$ShowBanner; DisableWAM = [bool]$DisableWAM }
    if (Test-FakeExoFailure -Name 'ConnectIPPS') { throw 'Fake IPPS sign-in failure.' }
    $script:IppsConnected = $true
    $script:LastSession = 'IPPS'
}

function Disconnect-ExchangeOnline {
    <#
    .SYNOPSIS
        Fake Disconnect-ExchangeOnline. Ends both sessions.
    #>
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
    param()
    Write-FakeExoLog -Record @{ Command = 'Disconnect-ExchangeOnline' }
    if ($PSCmdlet.ShouldProcess('all sessions', 'Disconnect')) {
        $script:ExchangeConnected = $false
        $script:IppsConnected = $false
        $script:LastSession = ''
    }
}

function Get-AdminAuditLogConfig {
    <#
    .SYNOPSIS
        Fake Get-AdminAuditLogConfig. Answers from the session connected last, and the IPPS copy reports False.
    #>
    [CmdletBinding()]
    param()
    if ($script:LastSession -eq 'IPPS') {
        Write-FakeExoLog -Record @{ Command = 'Get-AdminAuditLogConfig'; Session = 'IPPS' }
        return [pscustomobject]@{ Identity = 'Admin Audit Log Settings'; UnifiedAuditLogIngestionEnabled = $false; AdminAuditLogEnabled = $true }
    }
    Get-FakeExoData -Command 'Get-AdminAuditLogConfig' -Session Exchange
}

function Get-IRMConfiguration {
    <#
    .SYNOPSIS
        Fake Get-IRMConfiguration.
    #>
    [CmdletBinding()]
    param()
    Get-FakeExoData -Command 'Get-IRMConfiguration' -Session Exchange
}

function Get-DistributionGroup {
    <#
    .SYNOPSIS
        Fake Get-DistributionGroup.
    .PARAMETER RecipientTypeDetails
        Recipient type filter.
    .PARAMETER ResultSize
        Result size.
    #>
    [CmdletBinding()]
    param([string]$RecipientTypeDetails, [string]$ResultSize)
    Get-FakeExoData -Command 'Get-DistributionGroup' -Session Exchange -Parameters @{ RecipientTypeDetails = $RecipientTypeDetails; ResultSize = $ResultSize } |
        Where-Object { (-not $RecipientTypeDetails) -or ($_.RecipientTypeDetails -eq $RecipientTypeDetails) }
}

function Get-DistributionGroupMember {
    <#
    .SYNOPSIS
        Fake Get-DistributionGroupMember. Throws for a group with no fixture entry.
    .PARAMETER Identity
        Group identity.
    .PARAMETER ResultSize
        Result size.
    #>
    [CmdletBinding()]
    param([string]$Identity, [string]$ResultSize)
    $all = @(Get-FakeExoData -Command 'Get-DistributionGroupMember' -Session Exchange -Parameters @{ Identity = $Identity; ResultSize = $ResultSize })[0]
    $property = $all.PSObject.Properties[$Identity]
    if ($null -eq $property) { throw ("The operation couldn't be performed because object '{0}' couldn't be found." -f $Identity) }
    foreach ($member in @($property.Value)) { $member }
}

function Get-Label {
    <#
    .SYNOPSIS
        Fake Get-Label.
    #>
    [CmdletBinding()]
    param()
    Get-FakeExoData -Command 'Get-Label' -Session IPPS
}

function Get-LabelPolicy {
    <#
    .SYNOPSIS
        Fake Get-LabelPolicy.
    #>
    [CmdletBinding()]
    param()
    Get-FakeExoData -Command 'Get-LabelPolicy' -Session IPPS
}

function Get-DlpCompliancePolicy {
    <#
    .SYNOPSIS
        Fake Get-DlpCompliancePolicy.
    #>
    [CmdletBinding()]
    param()
    Get-FakeExoData -Command 'Get-DlpCompliancePolicy' -Session IPPS
}

function Get-DlpComplianceRule {
    <#
    .SYNOPSIS
        Fake Get-DlpComplianceRule.
    #>
    [CmdletBinding()]
    param()
    Get-FakeExoData -Command 'Get-DlpComplianceRule' -Session IPPS
}

function Get-AutoSensitivityLabelPolicy {
    <#
    .SYNOPSIS
        Fake Get-AutoSensitivityLabelPolicy.
    #>
    [CmdletBinding()]
    param()
    Get-FakeExoData -Command 'Get-AutoSensitivityLabelPolicy' -Session IPPS
}

function Get-AutoSensitivityLabelRule {
    <#
    .SYNOPSIS
        Fake Get-AutoSensitivityLabelRule.
    #>
    [CmdletBinding()]
    param()
    Get-FakeExoData -Command 'Get-AutoSensitivityLabelRule' -Session IPPS
}

function Get-DlpSensitiveInformationType {
    <#
    .SYNOPSIS
        Fake Get-DlpSensitiveInformationType.
    #>
    [CmdletBinding()]
    param()
    Get-FakeExoData -Command 'Get-DlpSensitiveInformationType' -Session IPPS
}

function Get-RetentionCompliancePolicy {
    <#
    .SYNOPSIS
        Fake Get-RetentionCompliancePolicy.
    #>
    [CmdletBinding()]
    param()
    Get-FakeExoData -Command 'Get-RetentionCompliancePolicy' -Session IPPS
}

function Get-RetentionComplianceRule {
    <#
    .SYNOPSIS
        Fake Get-RetentionComplianceRule.
    #>
    [CmdletBinding()]
    param()
    Get-FakeExoData -Command 'Get-RetentionComplianceRule' -Session IPPS
}
