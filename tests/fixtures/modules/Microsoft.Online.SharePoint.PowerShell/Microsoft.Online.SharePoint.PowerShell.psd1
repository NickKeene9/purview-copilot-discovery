@{
    # Test double for the SharePoint collector tests. It is never published and never talks to a tenant.
    RootModule        = 'Microsoft.Online.SharePoint.PowerShell.psm1'
    ModuleVersion     = '16.99.0'
    GUID              = '7e57c0de-0000-4000-8000-00000000590e'
    Author            = 'purview-copilot-discovery tests'
    Description       = 'Fake SharePoint Online module that serves contoso fixtures. Tests only.'
    PowerShellVersion = '5.1'
    FunctionsToExport = @('Connect-SPOService', 'Disconnect-SPOService', 'Get-SPOTenant', 'Get-SPOSite')
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()
}
