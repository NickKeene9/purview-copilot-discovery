#Requires -Version 5.1
<#
.SYNOPSIS
    Purview collector: sensitivity labels and label policies, DLP, auto-labeling, custom
    sensitive information types, retention, audit, IRM, and mail-enabled security groups.

.DESCRIPTION
    Read-only. Uses Get-* cmdlets only, in one process with two sessions:
      1. Exchange Online: Get-AdminAuditLogConfig, Get-IRMConfiguration, Get-DistributionGroup,
         Get-DistributionGroupMember.
      2. Security and Compliance (IPPS): Get-Label, Get-LabelPolicy, Get-DlpCompliancePolicy,
         Get-DlpComplianceRule, Get-AutoSensitivityLabelPolicy, Get-AutoSensitivityLabelRule,
         Get-DlpSensitiveInformationType, Get-RetentionCompliancePolicy, Get-RetentionComplianceRule.

    The Exchange reads run before the IPPS sign-in. Get-AdminAuditLogConfig also exists in the
    IPPS session, where it does not report the unified audit log state correctly, and the
    later session's cmdlets take precedence once it is connected.
    # VERIFY: the IPPS copy of Get-AdminAuditLogConfig reports UnifiedAuditLogIngestionEnabled as False.

    If one sign-in fails, the other still runs, and the data points of the failed session are
    recorded as Failed. Every raw object is saved as <name>_Full.json next to its CSV.

    Writes to <OutputPath>\raw\Purview\, <OutputPath>\status\Purview.json, and appends to
    <OutputPath>\logs\Purview.transcript.txt.

.PARAMETER OutputPath
    Run folder.
.PARAMETER TenantName
    Tenant prefix before .onmicrosoft.com.
.PARAMETER AdminUpn
    UPN of the signing-in admin, passed to both connects to skip the account picker.
.PARAMETER BrowserAuth
    Adds -DisableWAM to both connects, when the installed module has it.
.EXAMPLE
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\collectors\Purview.ps1 -OutputPath C:\Runs\contoso_20260101-0900 -TenantName contoso -AdminUpn admin@contoso.com
#>
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Parameters are read inside data point script blocks, which the analyzer does not follow.')]
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$OutputPath,
    [Parameter(Mandatory = $true)][string]$TenantName,
    [Parameter(Mandatory = $true)][string]$AdminUpn,
    [switch]$BrowserAuth
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

$sectionName = 'Purview'
$repoRoot = Split-Path -Path $PSScriptRoot -Parent
Import-Module -Name (Join-Path -Path $repoRoot -ChildPath 'lib/Common.psm1') -Force
Import-Module -Name (Join-Path -Path $repoRoot -ChildPath 'lib/Purview.psm1') -Force

$OutputPath = Get-FullPath -Path $OutputPath
$rawFolder = Join-Path -Path (Join-Path -Path $OutputPath -ChildPath 'raw') -ChildPath $sectionName
if (-not (Test-Path -LiteralPath $rawFolder)) { New-Item -Path $rawFolder -ItemType Directory -Force | Out-Null }
$logFolder = Join-Path -Path $OutputPath -ChildPath 'logs'
if (-not (Test-Path -LiteralPath $logFolder)) { New-Item -Path $logFolder -ItemType Directory -Force | Out-Null }
$transcript = Join-Path -Path $logFolder -ChildPath ($sectionName + '.transcript.txt')
Start-Transcript -Path $transcript -Append | Out-Null

Write-Section -Title 'Purview (Exchange Online and Security and Compliance)'
$status = New-SectionStatus -Section $sectionName -OutputPath $OutputPath
$forcedResult = $null
$exchangeConnected = $false
$ippsConnected = $false

$exchangePoints = @('Audit config (raw)', 'Audit config', 'IRM config (raw)', 'IRM config', 'Mail-enabled security groups (raw)', 'Mail-enabled security groups')
$ippsPoints = @(
    'Labels (raw)', 'Labels', 'Label policies (raw)', 'Label policies', 'Label policy settings',
    'DLP policies (raw)', 'DLP policies', 'DLP rules (raw)', 'DLP rules', 'DLP rule label check',
    'Auto-labeling policies (raw)', 'Auto-labeling policies', 'Auto-labeling rules (raw)', 'Auto-labeling rules',
    'Custom sensitive information types (raw)', 'Custom sensitive information types',
    'Retention policies (raw)', 'Retention policies', 'Retention rules (raw)', 'Retention rules',
    'Policy config (raw)', 'Policy config'
)

function Get-DependencyMessage {
    <#
    .SYNOPSIS
        The error for a file whose raw read did not succeed: "not licensed" when the raw read
        was NotLicensed (so this file is NotLicensed too), otherwise "failed".
    .PARAMETER Name
        Name of the raw data point.
    .PARAMETER Cmdlet
        Cmdlet the raw data point runs.
    .EXAMPLE
        Get-DependencyMessage -Name 'Auto-labeling policies (raw)' -Cmdlet 'Get-AutoSensitivityLabelPolicy'
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string]$Cmdlet
    )
    $entry = @($status.DataPoints | Where-Object { $_.Name -eq $Name }) | Select-Object -Last 1
    if (($null -ne $entry) -and ($entry.Result -eq 'NotLicensed')) {
        return ('{0} is not licensed in this tenant, so this file is not built.' -f $Cmdlet)
    }
    return ('{0} failed, so this file cannot be built.' -f $Cmdlet)
}

function Test-DataPointSucceeded {
    <#
    .SYNOPSIS
        True when the named data point in the section status succeeded.
    .PARAMETER Name
        Data point name.
    .EXAMPLE
        Test-DataPointSucceeded -Name 'Labels (raw)'
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)][string]$Name
    )
    $entry = @($status.DataPoints | Where-Object { $_.Name -eq $Name }) | Select-Object -Last 1
    return (($null -ne $entry) -and ($entry.Result -eq 'Success'))
}

function Test-CommandParameter {
    <#
    .SYNOPSIS
        True when a command has the named parameter in the installed module version.
    .PARAMETER Command
        Command name.
    .PARAMETER Parameter
        Parameter name.
    .EXAMPLE
        Test-CommandParameter -Command 'Connect-IPPSSession' -Parameter 'DisableWAM'
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)][string]$Command,
        [Parameter(Mandatory = $true)][string]$Parameter
    )
    $info = Get-Command -Name $Command -ErrorAction SilentlyContinue
    return (($null -ne $info) -and $info.Parameters.ContainsKey($Parameter))
}

function Get-RawPath {
    <#
    .SYNOPSIS
        Returns the path of a file in the Purview raw folder.
    .PARAMETER File
        File name.
    .EXAMPLE
        Get-RawPath -File 'Labels.csv'
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][string]$File
    )
    Join-Path -Path $rawFolder -ChildPath $File
}

try {
    Import-Module -Name 'ExchangeOnlineManagement' -MinimumVersion '3.0.0' -MaximumVersion '3.999.999'

    # VERIFY: -DisableWAM on Connect-ExchangeOnline and Connect-IPPSSession (ExchangeOnlineManagement 3.7 and later).
    $exchangeNoWam = $false
    $ippsNoWam = $false
    if ($BrowserAuth) {
        $exchangeNoWam = Test-CommandParameter -Command 'Connect-ExchangeOnline' -Parameter 'DisableWAM'
        $ippsNoWam = Test-CommandParameter -Command 'Connect-IPPSSession' -Parameter 'DisableWAM'
        if (-not ($exchangeNoWam -and $ippsNoWam)) {
            Write-Warn -Message 'BrowserAuth was set, but this ExchangeOnlineManagement version has no -DisableWAM on every connect. Update the module (3.7 or later) if WAM sign-in keeps failing.'
        }
    }

    # 1. Exchange Online.
    try {
        Write-Step -Message ('Signing in to Exchange Online as {0}' -f $AdminUpn)
        if ($exchangeNoWam) {
            Connect-ExchangeOnline -UserPrincipalName $AdminUpn -ShowBanner:$false -DisableWAM
        }
        else {
            Connect-ExchangeOnline -UserPrincipalName $AdminUpn -ShowBanner:$false
        }
        $exchangeConnected = $true
        Write-DataPointResult -Status $status -Name 'Exchange Online sign-in' -Result Success
        Write-Step -Message 'Signed in to Exchange Online.' -Level Ok
    }
    catch {
        Write-DataPointResult -Status $status -Name 'Exchange Online sign-in' -Result Failed -Cmdlet 'Connect-ExchangeOnline' -ErrorMessage $_.Exception.Message
        Write-Warn -Message ('Exchange Online sign-in failed: {0}' -f $_.Exception.Message)
        Write-RerunHint -Section $sectionName -RunFolder $OutputPath -Reason ('Exchange Online sign-in failed: {0}' -f $_.Exception.Message) -TenantName $TenantName -AdminUpn $AdminUpn
    }

    if ($exchangeConnected) {
        $auditRaw = Invoke-DataPoint -Name 'Audit config (raw)' -OutFile (Get-RawPath -File 'AuditConfig_Full.json') -Status $status -PassThru -ScriptBlock {
            Get-AdminAuditLogConfig
        }
        $auditOk = Test-DataPointSucceeded -Name 'Audit config (raw)'
        Invoke-DataPoint -Name 'Audit config' -OutFile (Get-RawPath -File 'AuditConfig.csv') -Status $status -Columns (Get-PurviewColumn -File 'AuditConfig.csv') -ScriptBlock {
            if (-not $auditOk) { throw (Get-DependencyMessage -Name 'Audit config (raw)' -Cmdlet 'Get-AdminAuditLogConfig') }
            ConvertTo-AuditConfigRow -Config @($auditRaw)
        }

        $irmRaw = Invoke-DataPoint -Name 'IRM config (raw)' -OutFile (Get-RawPath -File 'IRMConfig_Full.json') -Status $status -PassThru -ScriptBlock {
            Get-IRMConfiguration
        }
        $irmOk = Test-DataPointSucceeded -Name 'IRM config (raw)'
        Invoke-DataPoint -Name 'IRM config' -OutFile (Get-RawPath -File 'IRMConfig.csv') -Status $status -Columns (Get-PurviewColumn -File 'IRMConfig.csv') -ScriptBlock {
            if (-not $irmOk) { throw (Get-DependencyMessage -Name 'IRM config (raw)' -Cmdlet 'Get-IRMConfiguration') }
            ConvertTo-IrmConfigRow -Config @($irmRaw)
        }

        $groups = Invoke-DataPoint -Name 'Mail-enabled security groups (raw)' -OutFile (Get-RawPath -File 'MailEnabledSecurityGroups_Full.json') -Status $status -PassThru -ScriptBlock {
            Get-DistributionGroup -RecipientTypeDetails MailUniversalSecurityGroup -ResultSize Unlimited
        }
        $groupsOk = Test-DataPointSucceeded -Name 'Mail-enabled security groups (raw)'
        Invoke-DataPoint -Name 'Mail-enabled security groups' -OutFile (Get-RawPath -File 'MailEnabledSecurityGroups.csv') -Status $status -Columns (Get-PurviewColumn -File 'MailEnabledSecurityGroups.csv') -ScriptBlock {
            if (-not $groupsOk) { throw 'Get-DistributionGroup failed, so this file cannot be built.' }
            $counts = @{}
            foreach ($group in @($groups)) {
                $key = Get-MailGroupKey -Group $group
                try {
                    $counts[$key] = [int]@(Get-DistributionGroupMember -Identity $key -ResultSize Unlimited).Count
                }
                catch {
                    $counts[$key] = $_.Exception.Message
                    Write-Warn -Message ('Could not count members of {0}: {1}' -f $key, $_.Exception.Message)
                }
            }
            ConvertTo-MailSecurityGroupRow -Groups @($groups) -MemberCount $counts
        }
    }
    else {
        foreach ($name in $exchangePoints) {
            Write-DataPointResult -Status $status -Name $name -Result Failed -ErrorMessage 'Skipped: Exchange Online sign-in failed.'
        }
    }

    # 2. Security and Compliance (IPPS). Connect-IPPSSession has no -Device parameter.
    try {
        Write-Step -Message ('Signing in to Security and Compliance (IPPS) as {0}' -f $AdminUpn)
        if ($ippsNoWam) {
            Connect-IPPSSession -UserPrincipalName $AdminUpn -ShowBanner:$false -DisableWAM
        }
        else {
            Connect-IPPSSession -UserPrincipalName $AdminUpn -ShowBanner:$false
        }
        $ippsConnected = $true
        Write-DataPointResult -Status $status -Name 'IPPS sign-in' -Result Success
        Write-Step -Message 'Signed in to Security and Compliance.' -Level Ok
    }
    catch {
        Write-DataPointResult -Status $status -Name 'IPPS sign-in' -Result Failed -Cmdlet 'Connect-IPPSSession' -ErrorMessage $_.Exception.Message
        Write-Warn -Message ('IPPS sign-in failed: {0}' -f $_.Exception.Message)
        Write-RerunHint -Section $sectionName -RunFolder $OutputPath -Reason ('IPPS sign-in failed: {0}' -f $_.Exception.Message) -TenantName $TenantName -AdminUpn $AdminUpn
    }

    if ($ippsConnected) {
        # Labels first: every other file refers to labels by 'Path (guid)'.
        $labels = Invoke-DataPoint -Name 'Labels (raw)' -OutFile (Get-RawPath -File 'Labels_Full.json') -Status $status -PassThru -ScriptBlock {
            Get-Label
        }
        $labelsOk = Test-DataPointSucceeded -Name 'Labels (raw)'
        $lookup = $null
        if ($labelsOk) { $lookup = Get-LabelLookup -Labels @($labels) }
        $noLabels = 'Get-Label failed, so label references cannot be resolved and this file is not built.'

        Invoke-DataPoint -Name 'Labels' -OutFile (Get-RawPath -File 'Labels.csv') -Status $status -Columns (Get-PurviewColumn -File 'Labels.csv') -ScriptBlock {
            if (-not $labelsOk) { throw $noLabels }
            ConvertTo-LabelRow -Labels @($labels) -Lookup $lookup
        }

        $labelPolicies = Invoke-DataPoint -Name 'Label policies (raw)' -OutFile (Get-RawPath -File 'LabelPolicies_Full.json') -Status $status -PassThru -ScriptBlock {
            Get-LabelPolicy
        }
        $labelPoliciesOk = Test-DataPointSucceeded -Name 'Label policies (raw)'
        if ($labelPoliciesOk) {
            $notLabelPolicies = @(Get-NonLabelPolicyName -Policies @($labelPolicies))
            if ($notLabelPolicies.Count -gt 0) {
                Write-Warn -Message ('Get-LabelPolicy returned {0} object(s) that are not label policies, left out of LabelPolicies.csv and LabelPolicySettings.csv (kept in LabelPolicies_Full.json): {1}' -f $notLabelPolicies.Count, ($notLabelPolicies -join '; '))
            }
        }
        Invoke-DataPoint -Name 'Label policies' -OutFile (Get-RawPath -File 'LabelPolicies.csv') -Status $status -Columns (Get-PurviewColumn -File 'LabelPolicies.csv') -ScriptBlock {
            if (-not $labelsOk) { throw $noLabels }
            if (-not $labelPoliciesOk) { throw (Get-DependencyMessage -Name 'Label policies (raw)' -Cmdlet 'Get-LabelPolicy') }
            ConvertTo-LabelPolicyRow -Policies @($labelPolicies) -Lookup $lookup
        }
        Invoke-DataPoint -Name 'Label policy settings' -OutFile (Get-RawPath -File 'LabelPolicySettings.csv') -Status $status -Columns (Get-PurviewColumn -File 'LabelPolicySettings.csv') -ScriptBlock {
            if (-not $labelsOk) { throw $noLabels }
            if (-not $labelPoliciesOk) { throw (Get-DependencyMessage -Name 'Label policies (raw)' -Cmdlet 'Get-LabelPolicy') }
            ConvertTo-LabelPolicySettingRow -Policies @($labelPolicies) -Lookup $lookup
        }

        $dlpPolicies = Invoke-DataPoint -Name 'DLP policies (raw)' -OutFile (Get-RawPath -File 'DlpPolicies_Full.json') -Status $status -PassThru -ScriptBlock {
            Get-DlpCompliancePolicy
        }
        $dlpPoliciesOk = Test-DataPointSucceeded -Name 'DLP policies (raw)'
        Invoke-DataPoint -Name 'DLP policies' -OutFile (Get-RawPath -File 'DlpPolicies.csv') -Status $status -Columns (Get-PurviewColumn -File 'DlpPolicies.csv') -ScriptBlock {
            if (-not $dlpPoliciesOk) { throw (Get-DependencyMessage -Name 'DLP policies (raw)' -Cmdlet 'Get-DlpCompliancePolicy') }
            ConvertTo-DlpPolicyRow -Policies @($dlpPolicies)
        }

        $dlpRules = Invoke-DataPoint -Name 'DLP rules (raw)' -OutFile (Get-RawPath -File 'DlpRules_Full.json') -Status $status -PassThru -ScriptBlock {
            Get-DlpComplianceRule
        }
        $dlpRulesOk = Test-DataPointSucceeded -Name 'DLP rules (raw)'
        Invoke-DataPoint -Name 'DLP rules' -OutFile (Get-RawPath -File 'DlpRules.csv') -Status $status -Columns (Get-PurviewColumn -File 'DlpRules.csv') -ScriptBlock {
            if (-not $dlpRulesOk) { throw (Get-DependencyMessage -Name 'DLP rules (raw)' -Cmdlet 'Get-DlpComplianceRule') }
            ConvertTo-DlpRuleRow -Rules @($dlpRules)
        }
        Invoke-DataPoint -Name 'DLP rule label check' -OutFile (Get-RawPath -File 'DlpRules_LabelCheck.csv') -Status $status -Columns (Get-PurviewColumn -File 'DlpRules_LabelCheck.csv') -ScriptBlock {
            if (-not $labelsOk) { throw $noLabels }
            if (-not $dlpRulesOk) { throw (Get-DependencyMessage -Name 'DLP rules (raw)' -Cmdlet 'Get-DlpComplianceRule') }
            ConvertTo-DlpRuleLabelCheckRow -Rules @($dlpRules) -Lookup $lookup
        }

        $autoPolicies = Invoke-DataPoint -Name 'Auto-labeling policies (raw)' -Capability 'AutoLabeling' -OutFile (Get-RawPath -File 'AutoLabelPolicies_Full.json') -Status $status -PassThru -ScriptBlock {
            Get-AutoSensitivityLabelPolicy
        }
        $autoPoliciesOk = Test-DataPointSucceeded -Name 'Auto-labeling policies (raw)'
        Invoke-DataPoint -Name 'Auto-labeling policies' -Capability 'AutoLabeling' -OutFile (Get-RawPath -File 'AutoLabelPolicies.csv') -Status $status -Columns (Get-PurviewColumn -File 'AutoLabelPolicies.csv') -ScriptBlock {
            if (-not $labelsOk) { throw $noLabels }
            if (-not $autoPoliciesOk) { throw (Get-DependencyMessage -Name 'Auto-labeling policies (raw)' -Cmdlet 'Get-AutoSensitivityLabelPolicy') }
            ConvertTo-AutoLabelPolicyRow -Policies @($autoPolicies) -Lookup $lookup
        }

        $autoRules = Invoke-DataPoint -Name 'Auto-labeling rules (raw)' -Capability 'AutoLabeling' -OutFile (Get-RawPath -File 'AutoLabelRules_Full.json') -Status $status -PassThru -ScriptBlock {
            Get-AutoSensitivityLabelRule
        }
        $autoRulesOk = Test-DataPointSucceeded -Name 'Auto-labeling rules (raw)'
        Invoke-DataPoint -Name 'Auto-labeling rules' -Capability 'AutoLabeling' -OutFile (Get-RawPath -File 'AutoLabelRules.csv') -Status $status -Columns (Get-PurviewColumn -File 'AutoLabelRules.csv') -ScriptBlock {
            if (-not $autoRulesOk) { throw (Get-DependencyMessage -Name 'Auto-labeling rules (raw)' -Cmdlet 'Get-AutoSensitivityLabelRule') }
            ConvertTo-AutoLabelRuleRow -Rules @($autoRules)
        }

        $customSits = Invoke-DataPoint -Name 'Custom sensitive information types (raw)' -OutFile (Get-RawPath -File 'CustomSITs_Full.json') -Status $status -PassThru -ScriptBlock {
            Select-CustomSensitiveType -SensitiveTypes @(Get-DlpSensitiveInformationType)
        }
        $customSitsOk = Test-DataPointSucceeded -Name 'Custom sensitive information types (raw)'
        Invoke-DataPoint -Name 'Custom sensitive information types' -OutFile (Get-RawPath -File 'CustomSITs.csv') -Status $status -Columns (Get-PurviewColumn -File 'CustomSITs.csv') -ScriptBlock {
            if (-not $customSitsOk) { throw (Get-DependencyMessage -Name 'Custom sensitive information types (raw)' -Cmdlet 'Get-DlpSensitiveInformationType') }
            ConvertTo-CustomSitRow -SensitiveTypes @($customSits)
        }

        $retentionPolicies = Invoke-DataPoint -Name 'Retention policies (raw)' -OutFile (Get-RawPath -File 'RetentionPolicies_Full.json') -Status $status -PassThru -ScriptBlock {
            Get-RetentionCompliancePolicy
        }
        $retentionPoliciesOk = Test-DataPointSucceeded -Name 'Retention policies (raw)'
        Invoke-DataPoint -Name 'Retention policies' -OutFile (Get-RawPath -File 'RetentionPolicies.csv') -Status $status -Columns (Get-PurviewColumn -File 'RetentionPolicies.csv') -ScriptBlock {
            if (-not $retentionPoliciesOk) { throw (Get-DependencyMessage -Name 'Retention policies (raw)' -Cmdlet 'Get-RetentionCompliancePolicy') }
            ConvertTo-RetentionPolicyRow -Policies @($retentionPolicies)
        }

        $retentionRules = Invoke-DataPoint -Name 'Retention rules (raw)' -OutFile (Get-RawPath -File 'RetentionRules_Full.json') -Status $status -PassThru -ScriptBlock {
            Get-RetentionComplianceRule
        }
        $retentionRulesOk = Test-DataPointSucceeded -Name 'Retention rules (raw)'
        Invoke-DataPoint -Name 'Retention rules' -OutFile (Get-RawPath -File 'RetentionRules.csv') -Status $status -Columns (Get-PurviewColumn -File 'RetentionRules.csv') -ScriptBlock {
            if (-not $retentionRulesOk) { throw (Get-DependencyMessage -Name 'Retention rules (raw)' -Cmdlet 'Get-RetentionComplianceRule') }
            ConvertTo-RetentionRuleRow -Rules @($retentionRules) -Policies @($retentionPolicies)
        }

        $policyConfig = Invoke-DataPoint -Name 'Policy config (raw)' -OutFile (Get-RawPath -File 'PolicyConfig_Full.json') -Status $status -PassThru -ScriptBlock {
            Get-PolicyConfig
        }
        $policyConfigOk = Test-DataPointSucceeded -Name 'Policy config (raw)'
        Invoke-DataPoint -Name 'Policy config' -OutFile (Get-RawPath -File 'PolicyConfig.csv') -Status $status -Columns (Get-PurviewColumn -File 'PolicyConfig.csv') -ScriptBlock {
            if (-not $policyConfigOk) { throw (Get-DependencyMessage -Name 'Policy config (raw)' -Cmdlet 'Get-PolicyConfig') }
            ConvertTo-PolicyConfigRow -Config @($policyConfig)
        }
    }
    else {
        foreach ($name in $ippsPoints) {
            Write-DataPointResult -Status $status -Name $name -Result Failed -ErrorMessage 'Skipped: IPPS sign-in failed.'
        }
    }
}
catch {
    $forcedResult = 'Failed'
    $status.Error = $_.Exception.Message
    Write-Warn -Message ('Purview collector stopped: {0}' -f $_.Exception.Message)
    Write-RerunHint -Section $sectionName -RunFolder $OutputPath -Reason $_.Exception.Message -TenantName $TenantName -AdminUpn $AdminUpn
}
finally {
    if ($exchangeConnected -or $ippsConnected) {
        try {
            # Disconnect-ExchangeOnline ends both the Exchange Online and the IPPS session.
            Disconnect-ExchangeOnline -Confirm:$false | Out-Null
            Write-Step -Message 'Disconnected from Exchange Online and Security and Compliance.' -Level Detail
        }
        catch {
            Write-Warn -Message ('Disconnect-ExchangeOnline: {0}' -f $_.Exception.Message)
        }
    }
    # The orchestrator prints the rerun hint for a Partial or Failed result.
    if ($forcedResult) {
        Write-SectionStatus -Status $status -Final -Result $forcedResult
    }
    else {
        Write-SectionStatus -Status $status -Final
    }
    Stop-Transcript | Out-Null
}
