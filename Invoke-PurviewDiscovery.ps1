#Requires -Version 5.1
<#
.SYNOPSIS
    Read-only discovery for Purview, SharePoint Online, Exchange Online, and Entra ID.

.DESCRIPTION
    Runs each collector in its own Windows PowerShell 5.1 child process (Graph,
    Exchange plus IPPS, and SharePoint modules never share a session), one at a time,
    with a timeout per collector. Every collector writes its data to
    <run folder>\raw\<Section>\ and its result to <run folder>\status\<Section>.json.

    Nothing in this tool changes tenant state, and nothing leaves this machine. The run
    folder contains client data: store it per the engagement's retention rules and
    delete it at close-out.

    Run order: Licensing (Graph), Purview (Exchange + IPPS), SharePoint (SPO), then the
    optional ContentExplorer and ActivityExplorer collectors.

.PARAMETER TenantName
    Tenant prefix before .onmicrosoft.com, for example contoso. Builds the SharePoint admin
    URL https://<TenantName>-admin.sharepoint.com.

.PARAMETER AdminUpn
    UPN of the signing-in admin. Passed to every sign-in to skip the account picker.

.PARAMETER OutputRoot
    Parent folder for run folders. Default: <repo>\Output. The run folder is
    <OutputRoot>\<TenantName>_<yyyyMMdd-HHmm>.

.PARAMETER Section
    Run only these collectors: Licensing, Purview, SharePoint, ContentExplorer,
    ActivityExplorer. Use with -ResumeFolder to rerun a failed section.

.PARAMETER ResumeFolder
    Write into an existing run folder instead of creating a new one. The folder must
    belong to the same tenant.

.PARAMETER IncludeOneDrive
    Include OneDrive personal sites in the SharePoint collector.

.PARAMETER IncludeContentExplorer
    Run the optional (experimental) label item count collector.

.PARAMETER IncludeActivityExplorer
    Run the optional (experimental) label activity collector (last 30 days).

.PARAMETER BrowserAuth
    Fallback sign-in: adds -DisableWAM to Exchange and IPPS sign-ins and -UseSystemBrowser
    to SharePoint. The default is WAM.

.PARAMETER InstallMissing
    Install missing modules for the current user during preflight.

.PARAMETER Zip
    Zip the run folder after packaging, to <run folder>.zip next to the folder.

.PARAMETER CollectorTimeoutMinutes
    Minutes each collector may run before it is stopped and marked TimedOut. Default 30.

.PARAMETER CollectorRoot
    Folder that holds the collector scripts. Default: <repo>\collectors. For tests only.

.PARAMETER SkipPreflight
    Skip the runtime and module checks. For tests only. Never use it against a tenant.

.EXAMPLE
    .\Invoke-PurviewDiscovery.ps1 -TenantName contoso -AdminUpn admin@contoso.com

.EXAMPLE
    .\Invoke-PurviewDiscovery.ps1 -TenantName contoso -AdminUpn admin@contoso.com -Section Purview -ResumeFolder .\Output\contoso_20260101-0900 -BrowserAuth

.NOTES
    After the collectors, the findings engine and packaging rebuild Findings.md,
    Findings.csv, Summary.md, Summary.csv, ManualSteps.md, RunManifest.json, and Hashes.csv
    from every file in the run folder, so a -Section rerun into a -ResumeFolder updates them.
    Hashes.csv is written after the transcript stops, so it covers the final transcript.

    Exit codes: 0 every section, the findings, and packaging succeeded; 1 something did not
    succeed (see the summary); 2 preflight or input failed before any section ran.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9-]*(\.onmicrosoft\.com)?$')]
    [string]$TenantName,

    [Parameter(Mandatory = $true)]
    [ValidatePattern('^[^@\s"'']+@[^@\s"'']+\.[^@\s"'']+$')]
    [string]$AdminUpn,

    [string]$OutputRoot,

    [ValidateSet('Licensing', 'Purview', 'SharePoint', 'ContentExplorer', 'ActivityExplorer')]
    [string[]]$Section,

    [string]$ResumeFolder,

    [switch]$IncludeOneDrive,
    [switch]$IncludeContentExplorer,
    [switch]$IncludeActivityExplorer,
    [switch]$BrowserAuth,
    [switch]$InstallMissing,
    [switch]$Zip,

    [ValidateRange(0.05, 1440)]
    [double]$CollectorTimeoutMinutes = 30,

    [string]$CollectorRoot,
    [switch]$SkipPreflight
)

# A pasted script has no file path, and cannot find lib\. Stop with the exact commands to run it as a file.
if ([string]::IsNullOrEmpty($PSCommandPath) -or ($null -eq $MyInvocation.MyCommand.Path)) {
    Write-Warning 'This script must be run as a file. It looks like it was pasted into the console.'
    Write-Warning '  1. Download or clone the repo to a folder, for example C:\Tools\purview-copilot-discovery'
    Write-Warning '  2. Open Windows PowerShell 5.1 (powershell.exe, not pwsh.exe), then run:'
    Write-Warning '       Set-Location C:\Tools\purview-copilot-discovery'
    Write-Warning '       Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass'
    Write-Warning ('       .\Invoke-PurviewDiscovery.ps1 -TenantName {0} -AdminUpn {1}' -f $TenantName, $AdminUpn)
    return
}

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

$repoRoot = $PSScriptRoot
Import-Module -Name (Join-Path -Path $repoRoot -ChildPath 'lib/Common.psm1') -Force
. "$PSScriptRoot/lib/Preflight.ps1"
. "$PSScriptRoot/lib/Package.ps1"

function Invoke-Collector {
    <#
    .SYNOPSIS
        Runs one collector in a child Windows PowerShell process with a timeout, and returns its result.
    .DESCRIPTION
        Starts powershell.exe -NoProfile -ExecutionPolicy Bypass -File <collector> with the
        collector contract parameters. On timeout the child is stopped and the section is
        marked TimedOut. A status file older than this launch (left by an earlier run in a
        resumed folder) is ignored.
    .PARAMETER Name
        Section name.
    .PARAMETER ScriptFolder
        Folder that holds <Name>.ps1.
    .PARAMETER RunFolder
        Run folder.
    .PARAMETER Tenant
        Tenant name.
    .PARAMETER Upn
        Admin UPN.
    .PARAMETER UseBrowserAuth
        Pass -BrowserAuth to the collector.
    .PARAMETER WithOneDrive
        Pass -IncludeOneDrive (SharePoint only).
    .PARAMETER TimeoutMinutes
        Timeout in minutes.
    .OUTPUTS
        PSCustomObject with Section, Result, Error, ExitCode, and DurationSeconds.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string]$ScriptFolder,
        [Parameter(Mandatory = $true)][string]$RunFolder,
        [Parameter(Mandatory = $true)][string]$Tenant,
        [Parameter(Mandatory = $true)][string]$Upn,
        [bool]$UseBrowserAuth,
        [bool]$WithOneDrive,
        [Parameter(Mandatory = $true)][double]$TimeoutMinutes
    )

    Write-Section -Title ('Section: {0}' -f $Name)
    # Any status file that started before this moment was left by an earlier run.
    $launchedUtc = [DateTime]::UtcNow
    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $scriptPath = Join-Path -Path $ScriptFolder -ChildPath ($Name + '.ps1')
    $exitCode = $null
    $finalStatus = $null
    $reason = $null

    if (-not (Test-Path -LiteralPath $scriptPath -PathType Leaf)) {
        $reason = 'Collector script not found: {0}' -f $scriptPath
        $finalStatus = New-SectionStatus -Section $Name -OutputPath $RunFolder
        Write-SectionStatus -Status $finalStatus -Final -Result Failed -ErrorMessage $reason
        Write-Warn -Message $reason
    }
    else {
        # Start-Process joins arguments with spaces and does not quote them, so paths are quoted here.
        $argumentList = @(
            '-NoProfile', '-ExecutionPolicy', 'Bypass',
            '-File', ('"{0}"' -f $scriptPath),
            '-OutputPath', ('"{0}"' -f $RunFolder),
            '-TenantName', $Tenant,
            '-AdminUpn', $Upn
        )
        if ($UseBrowserAuth) { $argumentList += '-BrowserAuth' }
        if ($WithOneDrive -and ($Name -eq 'SharePoint')) { $argumentList += '-IncludeOneDrive' }

        $process = $null
        try {
            $process = Start-Process -FilePath 'powershell.exe' -ArgumentList $argumentList -PassThru -NoNewWindow
            # Windows PowerShell 5.1 only reports ExitCode reliably if the handle is read once after start.
            $null = $process.Handle
        }
        catch {
            $reason = 'Could not start powershell.exe for this collector: {0}' -f $_.Exception.Message
        }

        if ($null -ne $process) {
            $timeoutMs = [int][Math]::Ceiling($TimeoutMinutes * 60000)
            if ($process.WaitForExit($timeoutMs)) {
                $process.WaitForExit()
                $exitCode = $process.ExitCode
                $finalStatus = Read-SectionStatus -OutputPath $RunFolder -Section $Name -NotBeforeUtc $launchedUtc
                if ($null -eq $finalStatus) {
                    $reason = 'The collector exited (code {0}) without writing a status file.' -f $exitCode
                }
                elseif ($finalStatus.Result -eq 'Running') {
                    $reason = 'The collector exited (code {0}) before it finished.' -f $exitCode
                }
            }
            else {
                try {
                    $process.Kill()
                    $null = $process.WaitForExit(15000)
                }
                catch {
                    Write-Warn -Message ('Could not stop the collector process: {0}' -f $_.Exception.Message)
                }
                $finalStatus = Read-SectionStatus -OutputPath $RunFolder -Section $Name -NotBeforeUtc $launchedUtc
                if ($null -eq $finalStatus) { $finalStatus = New-SectionStatus -Section $Name -OutputPath $RunFolder }
                $timeoutText = 'Stopped after {0} minute(s) with no result. The sign-in may be waiting, or a module may be hung.' -f $TimeoutMinutes
                Write-SectionStatus -Status $finalStatus -OutputPath $RunFolder -Final -Result TimedOut -ErrorMessage $timeoutText
                $finalStatus = Read-SectionStatus -OutputPath $RunFolder -Section $Name
            }
        }

        if ($reason) {
            if ($null -eq $finalStatus) { $finalStatus = New-SectionStatus -Section $Name -OutputPath $RunFolder }
            Write-SectionStatus -Status $finalStatus -OutputPath $RunFolder -Final -Result Failed -ErrorMessage $reason
            $finalStatus = Read-SectionStatus -OutputPath $RunFolder -Section $Name
        }
    }

    $stopwatch.Stop()
    $result = 'Failed'
    $errorText = $reason
    if ($null -ne $finalStatus) {
        $result = [string](Get-PropertyValue -InputObject $finalStatus -Name 'Result' -Default 'Failed')
        $errorText = Get-PropertyValue -InputObject $finalStatus -Name 'Error'
    }

    switch ($result) {
        'Success' { Write-Step -Message ('{0} finished: Success' -f $Name) -Level Ok }
        'Partial' {
            Write-RerunHint -Section $Name -RunFolder $RunFolder -TenantName $Tenant -AdminUpn $Upn `
                -Reason 'Finished with some data points failed. See the warnings above and the status file.'
        }
        default {
            $hintReason = $errorText
            if (-not $hintReason) { $hintReason = 'Result: {0}.' -f $result }
            Write-RerunHint -Section $Name -RunFolder $RunFolder -TenantName $Tenant -AdminUpn $Upn -Reason $hintReason
        }
    }

    [pscustomobject]@{
        Section         = $Name
        Result          = $result
        Error           = $errorText
        ExitCode        = $exitCode
        DurationSeconds = [Math]::Round($stopwatch.Elapsed.TotalSeconds, 1)
    }
}

# ---- Inputs ---------------------------------------------------------------------------

$TenantName = $TenantName.Trim().ToLowerInvariant()
if ($TenantName.EndsWith('.onmicrosoft.com')) {
    $TenantName = $TenantName.Substring(0, $TenantName.Length - '.onmicrosoft.com'.Length)
}
$invocationStartUtc = Get-UtcTimestamp
$toolVersion = '0.0.0'
$versionFile = Join-Path -Path $repoRoot -ChildPath 'VERSION'
if (Test-Path -LiteralPath $versionFile -PathType Leaf) {
    $toolVersion = ([System.IO.File]::ReadAllText($versionFile)).Trim()
}

$allSections = @(Get-SectionName)
if ($Section) {
    $selected = @($allSections | Where-Object { $Section -contains $_ })
}
else {
    $selected = @('Licensing', 'Purview', 'SharePoint')
    if ($IncludeContentExplorer) { $selected += 'ContentExplorer' }
    if ($IncludeActivityExplorer) { $selected += 'ActivityExplorer' }
}

if (-not $CollectorRoot) { $CollectorRoot = Join-Path -Path $repoRoot -ChildPath 'collectors' }
$CollectorRoot = Get-FullPath -Path $CollectorRoot

Write-Section -Title ('purview-copilot-discovery {0} (read-only)' -f $toolVersion)
Write-Step -Message ('Tenant: {0}   Admin: {1}' -f $TenantName, $AdminUpn)
Write-Step -Message ('Sections: {0}' -f ($selected -join ', '))

# ---- Preflight (before any sign-in) ----------------------------------------------------

$preflight = $null
if ($SkipPreflight) {
    Write-Warn -Message 'Preflight skipped (-SkipPreflight). This switch is for tests only.'
}
else {
    $preflight = Invoke-Preflight -RepoRoot $repoRoot -Section $selected -TenantName $TenantName -InstallMissing:$InstallMissing
    if (-not $preflight.Passed) {
        Write-Warn -Message 'Preflight failed. Fix the items above and run the command again. Nothing was signed in to and no run folder was created.'
        exit 2
    }
}

# ---- Run folder ------------------------------------------------------------------------

if ($ResumeFolder) {
    $resumePath = Get-FullPath -Path $ResumeFolder
    if (-not (Test-Path -LiteralPath $resumePath -PathType Container)) {
        Write-Warn -Message ('Resume folder not found: {0}' -f $resumePath)
        exit 2
    }
    $runInfoPath = Join-Path -Path (Join-Path -Path $resumePath -ChildPath 'status') -ChildPath 'Run.json'
    if (Test-Path -LiteralPath $runInfoPath -PathType Leaf) {
        $existing = [System.IO.File]::ReadAllText($runInfoPath) | ConvertFrom-Json
        $existingTenant = [string](Get-PropertyValue -InputObject $existing -Name 'TenantName')
        if ($existingTenant -and ($existingTenant -ne $TenantName)) {
            Write-Warn -Message ('The resume folder belongs to tenant "{0}", not "{1}". Data from two tenants must never be mixed. Nothing was run.' -f $existingTenant, $TenantName)
            exit 2
        }
    }
    else {
        Write-Warn -Message 'The resume folder has no status\Run.json. Continuing, but check that it belongs to this tenant.'
    }
    $runFolder = New-RunFolder -ExistingPath $resumePath
}
else {
    if (-not $OutputRoot) { $OutputRoot = Join-Path -Path $repoRoot -ChildPath 'Output' }
    $runFolder = New-RunFolder -OutputRoot $OutputRoot -TenantName $TenantName
}
$statusFolder = Join-Path -Path $runFolder -ChildPath 'status'
$transcriptPath = Join-Path -Path (Join-Path -Path $runFolder -ChildPath 'logs') -ChildPath 'Orchestrator.transcript.txt'

$transcribing = $false
try {
    Start-Transcript -Path $transcriptPath -Append | Out-Null
    $transcribing = $true
}
catch {
    Write-Warn -Message ('Could not start the transcript: {0}' -f $_.Exception.Message)
}

$exitCode = 1
$readyToHash = $false
$failed = @()
$findingsResult = 'Failed'
$packagingResult = 'Failed'
try {
    Write-Step -Message ('Run folder: {0}' -f $runFolder)

    # Run.json identifies the tenant and keeps one entry per invocation, so a resumed
    # folder records every rerun. Packaging builds RunManifest.json from it.
    $runInfoPath = Join-Path -Path $statusFolder -ChildPath 'Run.json'
    $runInfo = Get-RunInfo -RunFolder $runFolder
    if ($null -eq $runInfo) {
        $runInfo = [pscustomobject]@{
            TenantName   = $TenantName
            RunId        = [guid]::NewGuid().ToString()
            CreatedUtc   = $invocationStartUtc
            ToolVersion  = $toolVersion
            Invocations  = @()
        }
    }

    $parameters = [ordered]@{}
    foreach ($key in $PSBoundParameters.Keys) {
        $value = $PSBoundParameters[$key]
        if ($value -is [System.Management.Automation.SwitchParameter]) { $value = [bool]$value }
        $parameters[$key] = $value
    }

    if ($null -ne $preflight) {
        Save-Json -InputObject $preflight -Path (Join-Path -Path $statusFolder -ChildPath 'Preflight.json') -Depth 6
    }

    $results = @()
    foreach ($name in $selected) {
        $results += Invoke-Collector -Name $name -ScriptFolder $CollectorRoot -RunFolder $runFolder `
            -Tenant $TenantName -Upn $AdminUpn -UseBrowserAuth ([bool]$BrowserAuth) -WithOneDrive ([bool]$IncludeOneDrive) `
            -TimeoutMinutes $CollectorTimeoutMinutes
    }

    # Findings are rebuilt from every raw file in the run folder, so a -Section rerun into a
    # -ResumeFolder updates them. A failure here is reported and never loses the raw data.
    $findingsResult = 'Success'
    try {
        Import-Module -Name (Join-Path -Path $repoRoot -ChildPath 'lib/Findings.psm1') -Force
        Write-Section -Title 'Findings'
        $findingResults = @(Export-FindingReport -RunFolder $runFolder -TenantName $TenantName)
        foreach ($row in @(Get-FindingCountRow -Results $findingResults)) {
            Write-Step -Message ('{0,-14} {1,4}' -f $row.Name, $row.Count)
        }
        foreach ($item in @($findingResults | Where-Object { $_.Status -eq 'Error' })) {
            Write-Warn -Message ('Rule {0} could not run: {1}' -f $item.Id, $item.Detail)
        }
        if (@($findingResults | Where-Object { $_.Status -eq 'Error' }).Count -gt 0) { $findingsResult = 'Partial' }
        Write-Step -Message 'Wrote Findings.md and Findings.csv.' -Level Ok
    }
    catch {
        $findingsResult = 'Failed'
        Write-Warn -Message ('Findings could not be built: {0}' -f $_.Exception.Message)
        Write-Step -Message 'The raw data is unaffected. Fix the cause, then rerun one section with -Section and -ResumeFolder to rebuild the findings.' -Level Detail
    }

    $modules = @()
    if ($null -ne $preflight) {
        $modules = @($preflight.Modules | ForEach-Object { [pscustomobject][ordered]@{ Name = $_.Name; Version = $_.Version; Status = $_.Status } })
    }
    $invocation = [pscustomobject][ordered]@{
        StartUtc     = $invocationStartUtc
        EndUtc       = Get-UtcTimestamp
        ToolVersion  = $toolVersion
        Operator     = $AdminUpn
        MachineName  = [Environment]::MachineName
        PSVersion    = $PSVersionTable.PSVersion.ToString()
        PSEdition    = [string]$PSVersionTable.PSEdition
        Parameters   = [pscustomobject]$parameters
        Modules      = [object[]]$modules
        Sections     = @($results | Select-Object -Property Section, Result, Error, DurationSeconds)
        Findings     = $findingsResult
        Packaging    = $null
    }
    $runInfo.Invocations = @(@($runInfo.Invocations) + $invocation)

    # Packaging is rebuilt from the whole folder, like the findings. Export-RunPackage never
    # throws and sets $invocation.Packaging before it writes the manifest.
    Write-Section -Title 'Packaging'
    $package = Export-RunPackage -RunFolder $runFolder -RunInfo $runInfo -TenantName $TenantName
    foreach ($step in @($package.Steps)) {
        $level = 'Ok'
        if ($step.Result -ne 'Success') { $level = 'Info' }
        Write-Step -Message ('{0,-28} {1}' -f $step.Name, $step.Result) -Level $level
    }
    $packagingResult = $package.Result
    Save-Json -InputObject $runInfo -Path $runInfoPath -Depth 8

    Write-Section -Title 'Summary'
    foreach ($row in $results) {
        $level = 'Info'
        if ($row.Result -eq 'Success') { $level = 'Ok' }
        Write-Step -Message ('{0,-17} {1,-9} {2,7}s' -f $row.Section, $row.Result, $row.DurationSeconds) -Level $level
    }
    Write-Step -Message ('{0,-17} {1}' -f 'Findings', $findingsResult)
    Write-Step -Message ('{0,-17} {1}' -f 'Packaging', $packagingResult)
    Write-Step -Message ('Run folder: {0}' -f $runFolder)
    Write-Step -Message 'Open Summary.md first, then Findings.md and ManualSteps.md.' -Level Detail
    Write-Step -Message 'The run folder contains client data. Store it per the engagement retention rules and delete it at close-out.' -Level Detail

    $failed = @($results | Where-Object { $_.Result -ne 'Success' })
    $readyToHash = $true
}
finally {
    if ($transcribing) {
        try { Stop-Transcript | Out-Null } catch { Write-Warn -Message ('Could not stop the transcript: {0}' -f $_.Exception.Message) }
    }
}

# Hashes.csv and the zip come last, after the transcript has stopped, so the hashes cover
# every file in its final form. Their console lines are not in the transcript.
$hashResult = 'Failed'
$zipResult = 'Success'
if ($readyToHash) {
    $hashes = Export-FileHashList -RunFolder $runFolder
    $hashResult = $hashes.Result
    if ($hashes.Result -eq 'Failed') {
        Write-Warn -Message 'Hashes.csv was not written. Rerun one section with -Section and -ResumeFolder to rebuild it.'
    }
    else {
        Write-Step -Message ('Hashes.csv: {0} file(s). SHA-256 of Hashes.csv: {1}' -f $hashes.Files, $hashes.Sha256) -Level Ok
        if ($hashes.Unreadable -gt 0) { Write-Warn -Message ('{0} file(s) could not be hashed. See the Error column in Hashes.csv.' -f $hashes.Unreadable) }
    }
    if ($Zip) {
        $archive = Export-RunArchive -RunFolder $runFolder
        $zipResult = $archive.Result
        if ($archive.Result -eq 'Success') {
            Write-Step -Message ('Zip: {0}' -f $archive.Path) -Level Ok
            Write-Step -Message ('SHA-256 of the zip: {0}' -f $archive.Sha256) -Level Detail
            Write-Step -Message 'The zip contains client data. Move it only to storage the engagement approves.' -Level Detail
        }
    }
    if (($failed.Count -eq 0) -and ($findingsResult -eq 'Success') -and ($packagingResult -eq 'Success') -and
        ($hashResult -eq 'Success') -and ($zipResult -eq 'Success')) {
        $exitCode = 0
    }
}
exit $exitCode
