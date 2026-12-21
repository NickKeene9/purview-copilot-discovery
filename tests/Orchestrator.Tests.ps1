#Requires -Version 5.1
<#
.SYNOPSIS
    End-to-end tests for Invoke-PurviewDiscovery.ps1 with stub collectors. No tenant connection.

.DESCRIPTION
    Copies tests\fixtures\collectors\StubCollector.ps1 into a temporary collector folder
    as Licensing.ps1, Purview.ps1, and so on, then runs the real orchestrator with
    -CollectorRoot pointing there and -SkipPreflight. Each stub runs in its own child
    powershell.exe process, exactly like a real collector.

    On Linux and macOS test machines there is no powershell.exe, so a two-line shim that
    forwards to pwsh is put first on PATH for these tests only.

    Stub behavior per section comes from PURVIEW_DISCOVERY_STUB_BEHAVIOR (see the stub).
#>

BeforeAll {
    $script:repoRoot = Split-Path -Path $PSScriptRoot -Parent
    Import-Module -Name (Join-Path -Path $script:repoRoot -ChildPath 'lib/Common.psm1') -Force

    $script:collectorFolder = Join-Path -Path $TestDrive -ChildPath 'collectors'
    New-Item -ItemType Directory -Path $script:collectorFolder -Force | Out-Null
    $stub = Join-Path -Path $PSScriptRoot -ChildPath 'fixtures/collectors/StubCollector.ps1'
    foreach ($name in (Get-SectionName)) {
        Copy-Item -LiteralPath $stub -Destination (Join-Path -Path $script:collectorFolder -ChildPath ($name + '.ps1'))
    }
    $script:emptyCollectorFolder = Join-Path -Path $TestDrive -ChildPath 'no-collectors'
    New-Item -ItemType Directory -Path $script:emptyCollectorFolder -Force | Out-Null

    $script:savedPath = $env:PATH
    if ([System.IO.Path]::DirectorySeparatorChar -ne '\') {
        $bin = Join-Path -Path $TestDrive -ChildPath 'bin'
        New-Item -ItemType Directory -Path $bin -Force | Out-Null
        $shim = Join-Path -Path $bin -ChildPath 'powershell.exe'
        [System.IO.File]::WriteAllText($shim, "#!/bin/sh`nPOWERSHELL_TELEMETRY_OPTOUT=1 exec pwsh `"`$@`"`n")
        & chmod +x $shim
        $env:PATH = $bin + [System.IO.Path]::PathSeparator + $env:PATH
    }
    $env:PURVIEW_DISCOVERY_STUB_REPO = $script:repoRoot

    function Get-DiscoveryRunResult {
        param(
            [hashtable]$Extra = @{},
            [string]$Behavior = '',
            [string]$OutputRoot,
            [string]$CollectorFolder = $script:collectorFolder
        )
        $env:PURVIEW_DISCOVERY_STUB_BEHAVIOR = $Behavior
        $arguments = @{
            TenantName    = 'contoso'
            AdminUpn      = 'admin@contoso.com'
            CollectorRoot = $CollectorFolder
            SkipPreflight = $true
        }
        if ($OutputRoot) { $arguments['OutputRoot'] = $OutputRoot }
        foreach ($key in $Extra.Keys) { $arguments[$key] = $Extra[$key] }
        $output = & "$PSScriptRoot/../Invoke-PurviewDiscovery.ps1" @arguments *>&1 | Out-String
        [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = $output }
    }

    function Get-OnlyRunFolder {
        param([string]$OutputRoot)
        $folders = @(Get-ChildItem -LiteralPath $OutputRoot -Directory)
        if ($folders.Count -ne 1) { throw ('Expected one run folder in {0}, found {1}.' -f $OutputRoot, $folders.Count) }
        $folders[0].FullName
    }

    function Get-StubArgument {
        param([string]$RunFolder, [string]$Section)
        Import-Csv -LiteralPath (Join-Path -Path $RunFolder -ChildPath ('raw/{0}/StubArguments.csv' -f $Section))
    }
}

AfterAll {
    $env:PATH = $script:savedPath
    $env:PURVIEW_DISCOVERY_STUB_BEHAVIOR = $null
    $env:PURVIEW_DISCOVERY_STUB_REPO = $null
}

Describe 'A default run' {

    BeforeAll {
        # The space in the folder name proves paths are quoted for the child process.
        $script:defaultRoot = Join-Path -Path $TestDrive -ChildPath 'Output Default'
        $script:defaultRun = Get-DiscoveryRunResult -OutputRoot $script:defaultRoot -Extra @{ TenantName = 'Contoso.onmicrosoft.com' }
        $script:defaultFolder = Get-OnlyRunFolder -OutputRoot $script:defaultRoot
    }

    It 'exits 0 when every section succeeds' {
        $script:defaultRun.ExitCode | Should -Be 0 -Because $script:defaultRun.Output
    }

    It 'names the run folder tenant_yyyyMMdd-HHmm with .onmicrosoft.com stripped' {
        Split-Path -Path $script:defaultFolder -Leaf | Should -Match '^contoso_\d{8}-\d{4}$'
    }

    It 'creates the standard layout' {
        foreach ($name in @('status', 'logs', 'Imports', 'raw/Licensing', 'raw/Purview', 'raw/SharePoint', 'raw/ContentExplorer', 'raw/ActivityExplorer')) {
            Test-Path -LiteralPath (Join-Path -Path $script:defaultFolder -ChildPath $name) -PathType Container | Should -BeTrue
        }
    }

    It 'runs Licensing, Purview, and SharePoint, and not the optional collectors' {
        foreach ($name in @('Licensing', 'Purview', 'SharePoint')) {
            (Read-SectionStatus -OutputPath $script:defaultFolder -Section $name).Result | Should -BeExactly 'Success'
        }
        Read-SectionStatus -OutputPath $script:defaultFolder -Section 'ContentExplorer' | Should -BeNullOrEmpty
        Read-SectionStatus -OutputPath $script:defaultFolder -Section 'ActivityExplorer' | Should -BeNullOrEmpty
    }

    It 'runs the sections one at a time in order' {
        $licensing = ConvertTo-UtcDateTime -Value (Read-SectionStatus -OutputPath $script:defaultFolder -Section 'Licensing').EndTimeUtc
        $purviewStart = ConvertTo-UtcDateTime -Value (Read-SectionStatus -OutputPath $script:defaultFolder -Section 'Purview').StartTimeUtc
        $purviewEnd = ConvertTo-UtcDateTime -Value (Read-SectionStatus -OutputPath $script:defaultFolder -Section 'Purview').EndTimeUtc
        $sharePoint = ConvertTo-UtcDateTime -Value (Read-SectionStatus -OutputPath $script:defaultFolder -Section 'SharePoint').StartTimeUtc
        $purviewStart | Should -BeGreaterThan $licensing
        $sharePoint | Should -BeGreaterThan $purviewEnd
    }

    It 'passes the collector contract parameters to each child process' {
        $arguments = Get-StubArgument -RunFolder $script:defaultFolder -Section 'Purview'
        $arguments.TenantName | Should -BeExactly 'contoso'
        $arguments.AdminUpn | Should -BeExactly 'admin@contoso.com'
        $arguments.OutputPath | Should -BeExactly $script:defaultFolder
        $arguments.BrowserAuth | Should -BeExactly 'False'
    }

    It 'writes the collector transcripts and the orchestrator transcript' {
        foreach ($name in @('Orchestrator', 'Licensing', 'Purview', 'SharePoint')) {
            Test-Path -LiteralPath (Join-Path -Path $script:defaultFolder -ChildPath ('logs/{0}.transcript.txt' -f $name)) | Should -BeTrue
        }
    }

    It 'records the tenant and the invocation in status/Run.json' {
        $runInfo = [System.IO.File]::ReadAllText((Join-Path -Path $script:defaultFolder -ChildPath 'status/Run.json')) | ConvertFrom-Json
        $runInfo.TenantName | Should -BeExactly 'contoso'
        $runInfo.RunId | Should -Match '^[0-9a-f-]{36}$'
        @($runInfo.Invocations).Count | Should -Be 1
        @(@($runInfo.Invocations)[0].Sections | ForEach-Object { $_.Section }) -join ',' | Should -BeExactly 'Licensing,Purview,SharePoint'
    }
}

Describe 'Switches passed to collectors' {

    BeforeAll {
        $script:switchRoot = Join-Path -Path $TestDrive -ChildPath 'Output Switches'
        $script:switchRun = Get-DiscoveryRunResult -OutputRoot $script:switchRoot -Extra @{ BrowserAuth = $true; IncludeOneDrive = $true; IncludeActivityExplorer = $true }
        $script:switchFolder = Get-OnlyRunFolder -OutputRoot $script:switchRoot
    }

    It 'passes -BrowserAuth to every collector' {
        foreach ($name in @('Licensing', 'Purview', 'SharePoint', 'ActivityExplorer')) {
            (Get-StubArgument -RunFolder $script:switchFolder -Section $name).BrowserAuth | Should -BeExactly 'True'
        }
    }

    It 'passes -IncludeOneDrive to SharePoint only' {
        (Get-StubArgument -RunFolder $script:switchFolder -Section 'SharePoint').IncludeOneDrive | Should -BeExactly 'True'
        (Get-StubArgument -RunFolder $script:switchFolder -Section 'Licensing').IncludeOneDrive | Should -BeExactly 'False'
    }

    It 'runs ActivityExplorer with -IncludeActivityExplorer, and not ContentExplorer' {
        (Read-SectionStatus -OutputPath $script:switchFolder -Section 'ActivityExplorer').Result | Should -BeExactly 'Success'
        Read-SectionStatus -OutputPath $script:switchFolder -Section 'ContentExplorer' | Should -BeNullOrEmpty
    }
}

Describe 'Timeouts' {

    BeforeAll {
        $script:timeoutRoot = Join-Path -Path $TestDrive -ChildPath 'Output Timeout'
        $script:timeoutWatch = [System.Diagnostics.Stopwatch]::StartNew()
        $script:timeoutRun = Get-DiscoveryRunResult -OutputRoot $script:timeoutRoot -Behavior 'Purview=Hang' -Extra @{ Section = @('Purview', 'SharePoint'); CollectorTimeoutMinutes = 0.1 }
        $script:timeoutWatch.Stop()
        $script:timeoutFolder = Get-OnlyRunFolder -OutputRoot $script:timeoutRoot
    }

    It 'stops a hung collector and marks it TimedOut' {
        $status = Read-SectionStatus -OutputPath $script:timeoutFolder -Section 'Purview'
        $status.Result | Should -BeExactly 'TimedOut'
        $status.Error | Should -Match 'Stopped after'
        $script:timeoutWatch.Elapsed.TotalSeconds | Should -BeLessThan 120
    }

    It 'keeps the data points saved before the timeout' {
        @((Read-SectionStatus -OutputPath $script:timeoutFolder -Section 'Purview').DataPoints | ForEach-Object { $_.Name }) | Should -Contain 'Arguments'
    }

    It 'continues with the next section' {
        (Read-SectionStatus -OutputPath $script:timeoutFolder -Section 'SharePoint').Result | Should -BeExactly 'Success'
    }

    It 'exits 1 and prints the rerun command' {
        $script:timeoutRun.ExitCode | Should -Be 1
        $script:timeoutRun.Output | Should -Match '-Section Purview -ResumeFolder'
        $script:timeoutRun.Output | Should -Match 'Close all PowerShell windows'
    }
}

Describe 'Collector failures' {

    BeforeAll {
        $script:failRoot = Join-Path -Path $TestDrive -ChildPath 'Output Failures'
        $script:failRun = Get-DiscoveryRunResult -OutputRoot $script:failRoot -Behavior 'Licensing=Crash;Purview=NoStatus;SharePoint=Partial;ContentExplorer=ConnectFail' -Extra @{ IncludeContentExplorer = $true }
        $script:failFolder = Get-OnlyRunFolder -OutputRoot $script:failRoot
    }

    It 'marks a collector that crashed mid-run as Failed with its exit code' {
        $status = Read-SectionStatus -OutputPath $script:failFolder -Section 'Licensing'
        $status.Result | Should -BeExactly 'Failed'
        $status.Error | Should -Match 'code 3'
    }

    It 'marks a collector that wrote no status file as Failed' {
        $status = Read-SectionStatus -OutputPath $script:failFolder -Section 'Purview'
        $status.Result | Should -BeExactly 'Failed'
        $status.Error | Should -Match 'without writing a status file'
    }

    It 'marks a collector with some failed data points as Partial' {
        (Read-SectionStatus -OutputPath $script:failFolder -Section 'SharePoint').Result | Should -BeExactly 'Partial'
    }

    It 'records a sign-in failure reported by the collector' {
        $status = Read-SectionStatus -OutputPath $script:failFolder -Section 'ContentExplorer'
        $status.Result | Should -BeExactly 'Failed'
        $status.Error | Should -BeExactly 'Simulated sign-in failure.'
    }

    It 'runs every section even though earlier ones failed, and exits 1' {
        $script:failRun.ExitCode | Should -Be 1
    }

    It 'marks a missing collector script as Failed' {
        $root = Join-Path -Path $TestDrive -ChildPath 'Output Missing'
        $run = Get-DiscoveryRunResult -OutputRoot $root -CollectorFolder $script:emptyCollectorFolder -Extra @{ Section = @('SharePoint') }
        $run.ExitCode | Should -Be 1
        $status = Read-SectionStatus -OutputPath (Get-OnlyRunFolder -OutputRoot $root) -Section 'SharePoint'
        $status.Result | Should -BeExactly 'Failed'
        $status.Error | Should -Match 'Collector script not found'
    }
}

Describe 'Rerunning a section with -Section and -ResumeFolder' {

    BeforeAll {
        $script:resumeRoot = Join-Path -Path $TestDrive -ChildPath 'Output Resume'
        Get-DiscoveryRunResult -OutputRoot $script:resumeRoot | Out-Null
        $script:resumeFolder = Get-OnlyRunFolder -OutputRoot $script:resumeRoot
        $script:licensingBefore = [System.IO.File]::ReadAllText((Get-SectionStatusPath -OutputPath $script:resumeFolder -Section 'Licensing'))
        $script:sharePointBefore = Read-SectionStatus -OutputPath $script:resumeFolder -Section 'SharePoint'
        Start-Sleep -Seconds 1
        $script:resumeRun = Get-DiscoveryRunResult -OutputRoot $script:resumeRoot -Extra @{ Section = @('SharePoint'); ResumeFolder = $script:resumeFolder }
    }

    It 'writes into the same folder instead of creating a new one' {
        @(Get-ChildItem -LiteralPath $script:resumeRoot -Directory).Count | Should -Be 1
        $script:resumeRun.ExitCode | Should -Be 0 -Because $script:resumeRun.Output
    }

    It 'reruns only the named section' {
        [System.IO.File]::ReadAllText((Get-SectionStatusPath -OutputPath $script:resumeFolder -Section 'Licensing')) | Should -BeExactly $script:licensingBefore
        $after = Read-SectionStatus -OutputPath $script:resumeFolder -Section 'SharePoint'
        (ConvertTo-UtcDateTime -Value $after.StartTimeUtc) | Should -BeGreaterThan (ConvertTo-UtcDateTime -Value $script:sharePointBefore.StartTimeUtc)
    }

    It 'adds a second invocation to status/Run.json' {
        $runInfo = [System.IO.File]::ReadAllText((Join-Path -Path $script:resumeFolder -ChildPath 'status/Run.json')) | ConvertFrom-Json
        @($runInfo.Invocations).Count | Should -Be 2
        @(@($runInfo.Invocations)[1].Sections | ForEach-Object { $_.Section }) -join ',' | Should -BeExactly 'SharePoint'
    }

    It 'does not accept the old status file when the rerun writes none' {
        $run = Get-DiscoveryRunResult -OutputRoot $script:resumeRoot -Behavior 'SharePoint=NoStatus' -Extra @{ Section = @('SharePoint'); ResumeFolder = $script:resumeFolder }
        $run.ExitCode | Should -Be 1
        (Read-SectionStatus -OutputPath $script:resumeFolder -Section 'SharePoint').Result | Should -BeExactly 'Failed'
    }

    It 'refuses a resume folder that belongs to another tenant' {
        $before = [System.IO.File]::ReadAllText((Join-Path -Path $script:resumeFolder -ChildPath 'status/Run.json'))
        $run = Get-DiscoveryRunResult -OutputRoot $script:resumeRoot -Extra @{ TenantName = 'fabrikam'; Section = @('SharePoint'); ResumeFolder = $script:resumeFolder }
        $run.ExitCode | Should -Be 2
        $run.Output | Should -Match 'must never be mixed'
        [System.IO.File]::ReadAllText((Join-Path -Path $script:resumeFolder -ChildPath 'status/Run.json')) | Should -BeExactly $before
    }

    It 'fails with exit code 2 when the resume folder does not exist' {
        $run = Get-DiscoveryRunResult -Extra @{ Section = @('SharePoint'); ResumeFolder = (Join-Path -Path $TestDrive -ChildPath 'missing-folder') }
        $run.ExitCode | Should -Be 2
        $run.Output | Should -Match 'Resume folder not found'
    }
}

Describe 'Rebuilding the report with -ReportOnly' {

    BeforeAll {
        $script:reportRoot = Join-Path -Path $TestDrive -ChildPath 'Output Report'
        Get-DiscoveryRunResult -OutputRoot $script:reportRoot | Out-Null
        $script:reportFolder = Get-OnlyRunFolder -OutputRoot $script:reportRoot
        # Every raw section except Joined, which -ReportOnly must rebuild.
        Get-ChildItem -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath 'fixtures/contoso/raw') -Directory | Where-Object { $_.Name -ne 'Joined' } | ForEach-Object {
            Copy-Item -LiteralPath $_.FullName -Destination (Join-Path -Path $script:reportFolder -ChildPath 'raw') -Recurse -Force
        }
        # The SharePoint Advanced Management reports, as the operator saves them (see ManualSteps.md).
        $imports = Join-Path -Path $script:reportFolder -ChildPath 'Imports/SharePointAdvancedManagement'
        New-Item -ItemType Directory -Path $imports -Force | Out-Null
        Copy-Item -Path (Join-Path -Path $PSScriptRoot -ChildPath 'fixtures/imports/contoso/*') -Destination $imports
        $script:licensingBefore = [System.IO.File]::ReadAllText((Get-SectionStatusPath -OutputPath $script:reportFolder -Section 'Licensing'))
        $script:invocationsBefore = @(([System.IO.File]::ReadAllText((Join-Path -Path $script:reportFolder -ChildPath 'status/Run.json')) | ConvertFrom-Json).Invocations).Count
        # No collector exists in this folder, so any attempt to run one would fail the run.
        $output = & "$PSScriptRoot/../Invoke-PurviewDiscovery.ps1" -ReportOnly -ResumeFolder $script:reportFolder -CollectorRoot $script:emptyCollectorFolder *>&1 | Out-String
        $script:report = [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = $output }
    }

    It 'signs in to nothing and runs no collector' {
        $script:report.ExitCode | Should -Be 0 -Because $script:report.Output
        $script:report.Output | Should -Match 'Report only: no sign-in, no collectors'
        $script:report.Output | Should -Not -Match 'Section: Licensing'
        [System.IO.File]::ReadAllText((Get-SectionStatusPath -OutputPath $script:reportFolder -Section 'Licensing')) | Should -BeExactly $script:licensingBefore
    }

    It 'rebuilds the join, the findings, and the evidence files from the raw data' {
        Test-Path -LiteralPath (Join-Path -Path $script:reportFolder -ChildPath 'raw/Joined/Sites.csv') | Should -BeTrue
        $findings = @(Import-Csv -LiteralPath (Join-Path -Path $script:reportFolder -ChildPath 'Findings.csv'))
        @($findings | Where-Object { $_.Status -eq 'Fired' }).Count | Should -Be 37
        @($findings | Where-Object { $_.Id -like 'SAM-*' -and $_.Status -eq 'Fired' }).Count | Should -Be 3
        Test-Path -LiteralPath (Join-Path -Path $script:reportFolder -ChildPath 'raw/Imports/EveryoneGrants.csv') | Should -BeTrue
        @($findings | Where-Object { $_.Status -eq 'NotEvaluated' }).Count | Should -Be 0
        Test-Path -LiteralPath (Join-Path -Path $script:reportFolder -ChildPath 'findings/SPO-011.csv') | Should -BeTrue
        [System.IO.File]::ReadAllText((Join-Path -Path $script:reportFolder -ChildPath 'Findings.md')) | Should -BeLike '# Findings: contoso*'
    }

    It 'records the rebuild as an invocation, and rebuilds the hashes' {
        $runInfo = [System.IO.File]::ReadAllText((Join-Path -Path $script:reportFolder -ChildPath 'status/Run.json')) | ConvertFrom-Json
        @($runInfo.Invocations).Count | Should -Be ($script:invocationsBefore + 1)
        [System.IO.File]::ReadAllText((Join-Path -Path $script:reportFolder -ChildPath 'Hashes.csv')) | Should -Match 'Findings\.csv'
    }

    It 'refuses a -TenantName that does not match the run folder' {
        $output = & "$PSScriptRoot/../Invoke-PurviewDiscovery.ps1" -ReportOnly -ResumeFolder $script:reportFolder -TenantName 'fabrikam' -CollectorRoot $script:emptyCollectorFolder *>&1 | Out-String
        $LASTEXITCODE | Should -Be 2
        $output | Should -Match 'belongs to tenant "contoso"'
    }

    It 'reads the tenant from the folder name when there is no status/Run.json' {
        $folder = Join-Path -Path $TestDrive -ChildPath 'bare/contoso_20261201-0900'
        New-Item -ItemType Directory -Path $folder -Force | Out-Null
        Copy-Item -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath 'fixtures/contoso/raw') -Destination $folder -Recurse
        $output = & "$PSScriptRoot/../Invoke-PurviewDiscovery.ps1" -ReportOnly -ResumeFolder $folder -CollectorRoot $script:emptyCollectorFolder *>&1 | Out-String
        $LASTEXITCODE | Should -Be 0 -Because $output
        [System.IO.File]::ReadAllText((Join-Path -Path $folder -ChildPath 'Findings.md')) | Should -BeLike '# Findings: contoso*'
    }

    It 'stops when the tenant cannot be read from the folder and no -TenantName is given' {
        $folder = Join-Path -Path $TestDrive -ChildPath 'bare/some-folder'
        New-Item -ItemType Directory -Path $folder -Force | Out-Null
        $output = & "$PSScriptRoot/../Invoke-PurviewDiscovery.ps1" -ReportOnly -ResumeFolder $folder -CollectorRoot $script:emptyCollectorFolder *>&1 | Out-String
        $LASTEXITCODE | Should -Be 2
        $output | Should -Match 'Add -TenantName'
    }
}

Describe 'Input validation' {

    It 'rejects a tenant name with invalid characters' {
        { & "$PSScriptRoot/../Invoke-PurviewDiscovery.ps1" -TenantName 'contoso tenant' -AdminUpn 'admin@contoso.com' -SkipPreflight } | Should -Throw
    }

    It 'rejects an admin UPN without a domain' {
        { & "$PSScriptRoot/../Invoke-PurviewDiscovery.ps1" -TenantName 'contoso' -AdminUpn 'admin' -SkipPreflight } | Should -Throw
    }
}
