@{
    # Test double for the Licensing collector tests. It is never published and never talks to a tenant.
    RootModule        = 'Microsoft.Graph.Authentication.psm1'
    ModuleVersion     = '2.99.0'
    GUID              = '7e57c0de-0000-4000-8000-00000000f00d'
    Author            = 'purview-copilot-discovery tests'
    Description       = 'Fake Graph authentication module that serves contoso fixtures. Tests only.'
    PowerShellVersion = '5.1'
    FunctionsToExport = @('Connect-MgGraph', 'Disconnect-MgGraph', 'Get-MgContext', 'Invoke-MgGraphRequest')
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()
}
