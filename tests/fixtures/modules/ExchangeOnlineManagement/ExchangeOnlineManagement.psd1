@{
    # Test double for the Purview collector tests. It is never published and never talks to a tenant.
    RootModule        = 'ExchangeOnlineManagement.psm1'
    ModuleVersion     = '3.99.0'
    GUID              = '7e57c0de-0000-4000-8000-00000000e0e0'
    Author            = 'purview-copilot-discovery tests'
    Description       = 'Fake ExchangeOnlineManagement module that serves contoso fixtures. Tests only.'
    PowerShellVersion = '5.1'
    FunctionsToExport = @(
        'Connect-ExchangeOnline', 'Connect-IPPSSession', 'Disconnect-ExchangeOnline',
        'Get-AdminAuditLogConfig', 'Get-IRMConfiguration', 'Get-PolicyConfig', 'Get-DistributionGroup', 'Get-DistributionGroupMember',
        'Get-Label', 'Get-LabelPolicy', 'Get-DlpCompliancePolicy', 'Get-DlpComplianceRule',
        'Get-AutoSensitivityLabelPolicy', 'Get-AutoSensitivityLabelRule', 'Get-DlpSensitiveInformationType',
        'Get-RetentionCompliancePolicy', 'Get-RetentionComplianceRule',
        'Export-ContentExplorerData', 'Export-ActivityExplorerData'
    )
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()
}
