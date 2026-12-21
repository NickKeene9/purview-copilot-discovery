# PSScriptAnalyzer settings for the Windows PowerShell 5.1 compatibility pass.
# Used by tests\Invoke-Tests.ps1 in addition to the default rules.
@{
    IncludeRules = @(
        'PSUseCompatibleSyntax',
        'PSUseCompatibleCommands',
        'PSUseCompatibleTypes'
    )
    Rules        = @{
        PSUseCompatibleSyntax   = @{
            Enable         = $true
            TargetVersions = @('5.1')
        }
        PSUseCompatibleCommands = @{
            Enable         = $true
            TargetProfiles = @('win-8_x64_10.0.17763.0_5.1.17763.316_x64_4.0.30319.42000_framework')
        }
        PSUseCompatibleTypes    = @{
            Enable         = $true
            TargetProfiles = @('win-8_x64_10.0.17763.0_5.1.17763.316_x64_4.0.30319.42000_framework')
        }
    }
}
