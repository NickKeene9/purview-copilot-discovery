#Requires -Version 5.1
<#
.SYNOPSIS
    Tests for lib\Package.ps1, the packaging templates, and packaging in the orchestrator. No tenant connection.

.DESCRIPTION
    The golden run folder is built from the contoso collector fixtures (tests\fixtures\contoso\raw),
    the package fixtures (tests\fixtures\package\contoso\status: four section status files
    and a Run.json with two invocations, the second a -Section ContentExplorer rerun), and
    the expected Findings.csv from the findings tests. Its outputs are compared with
    tests\fixtures\package\expected.

    The orchestrator tests run the stub collectors, then rerun one section into the same
    folder with -ResumeFolder, and check that every packaged file and Hashes.csv is rebuilt.
#>

BeforeAll {
    $script:RepoRoot = Split-Path -Path $PSScriptRoot -Parent
    Import-Module -Name (Join-Path -Path $script:RepoRoot -ChildPath 'lib/Common.psm1') -Force
    Import-Module -Name (Join-Path -Path $PSScriptRoot -ChildPath 'helpers/Guardrails.psm1') -Force
    . "$PSScriptRoot/../lib/Package.ps1"

    $script:ExpectedFolder = Join-Path -Path $PSScriptRoot -ChildPath 'fixtures/package/expected'
    $script:GeneratedUtc = '2026-12-02T14:21:05Z'

    function Get-NormalizedText {
        param([string]$Path)
        $text = [System.IO.File]::ReadAllText($Path)
        if ($text.Length -gt 0 -and $text[0] -eq [char]0xFEFF) { $text = $text.Substring(1) }
        return ($text -replace "`r`n", "`n")
    }

    function Get-CompactJson {
        param([string]$Path)
        $parsed = (Get-NormalizedText -Path $Path) | ConvertFrom-Json
        return (ConvertTo-Json -InputObject $parsed -Depth 20 -Compress)
    }

    # Returns a fresh copy of the golden run folder. -WithoutStatus leaves out status files, -WithoutFindings leaves out Findings.csv.
    function Get-GoldenRunFolder {
        param(
            [Parameter(Mandatory = $true)][string]$Name,
            [string[]]$WithoutStatus = @(),
            [switch]$WithoutFindings
        )
        $folder = Join-Path -Path $TestDrive -ChildPath ('{0}/contoso_20261201-0900' -f $Name)
        New-Item -ItemType Directory -Path $folder -Force | Out-Null
        Copy-Item -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath 'fixtures/contoso/raw') -Destination $folder -Recurse
        Copy-Item -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath 'fixtures/package/contoso/status') -Destination $folder -Recurse
        foreach ($item in $WithoutStatus) {
            [System.IO.File]::Delete((Join-Path -Path $folder -ChildPath ('status/{0}.json' -f $item)))
        }
        if (-not $WithoutFindings) {
            Copy-Item -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath 'fixtures/findings/expected/contoso/Findings.csv') -Destination $folder
        }
        return $folder
    }

    function Get-RelativeFileList {
        param([string]$Folder)
        $root = (Get-FullPath -Path $Folder).TrimEnd('\', '/')
        $list = New-Object System.Collections.Generic.List[string]
        foreach ($file in @(Get-ChildItem -LiteralPath $root -Recurse -File -Force)) {
            $relative = $file.FullName.Substring($root.Length + 1).Replace('/', '\')
            if ($relative -ne 'Hashes.csv') { $list.Add($relative) }
        }
        $list.Sort([System.StringComparer]::Ordinal)
        $list.ToArray()
    }

    function Test-HashListMatch {
        param([string]$Folder)
        $rows = @(Import-Csv -LiteralPath (Join-Path -Path $Folder -ChildPath 'Hashes.csv'))
        $problems = New-Object System.Collections.Generic.List[string]
        $expected = @(Get-RelativeFileList -Folder $Folder)
        $listed = @($rows | ForEach-Object { $_.Path })
        if (($listed -join '|') -ne ($expected -join '|')) { $problems.Add('File list differs.') }
        foreach ($row in $rows) {
            $path = Join-Path -Path $Folder -ChildPath ($row.Path.Replace('\', [string][System.IO.Path]::DirectorySeparatorChar))
            $actual = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
            if ($actual -ne $row.SHA256) { $problems.Add(('Hash differs: {0}' -f $row.Path)) }
        }
        $problems.ToArray()
    }
}

Describe 'Package templates' {
    It 'has the Summary template with every placeholder' {
        $text = [System.IO.File]::ReadAllText((Get-PackageTemplatePath -Name 'Summary.md.template'))
        foreach ($name in @('TenantName', 'GeneratedUtc', 'RunTable', 'SectionTable', 'RerunNote', 'KeyCountTable', 'FindingTable')) {
            $text | Should -BeLike ('*{{' + $name + '}}*')
        }
    }

    It 'lists every portal-only item in the ManualSteps template' {
        $text = [System.IO.File]::ReadAllText((Get-PackageTemplatePath -Name 'ManualSteps.md'))
        foreach ($phrase in @('Content explorer', 'Activity explorer', 'Data access governance', 'oversharing baseline', 'DSPM for AI', 'oversharing assessment',
                'Label publishing policies', 'Data loss prevention, Policies', 'Rights Management super user', 'AIPService')) {
            $text | Should -BeLike ('*' + $phrase + '*') -Because $phrase
        }
        foreach ($folder in @(Get-ImportFolderName)) {
            $text | Should -BeLike ('*Imports\' + $folder + '\*') -Because $folder
        }
    }

    It 'fills the ManualSteps template for every combination of conditions with no leftovers' {
        $template = [System.IO.File]::ReadAllText((Get-PackageTemplatePath -Name 'ManualSteps.md'))
        foreach ($content in @($true, $false)) {
            foreach ($activity in @($true, $false)) {
                $conditions = @{
                    ContentExplorerCollected     = $content
                    ContentExplorerNotCollected  = -not $content
                    ActivityExplorerCollected    = $activity
                    ActivityExplorerNotCollected = -not $activity
                }
                $text = ConvertFrom-ManualStepTemplate -Text $template -TenantName 'contoso' -RunFolderName 'contoso_20261201-0900' -Condition $conditions
                $text | Should -Not -BeLike '*<!--*'
                $text | Should -Not -BeLike '*{{*'
                $text | Should -Not -Match "`n`n`n"
                $text | Should -BeLike '*https://contoso-admin.sharepoint.com*'
                $text.Contains('Save to `Imports\ContentExplorer\`') | Should -Be (-not $content)
                $text.Contains('Save to `Imports\ActivityExplorer\`') | Should -Be (-not $activity)
                $text.Contains('Collected by the optional ContentExplorer collector') | Should -Be $content
            }
        }
    }

    It 'never tells the operator to change tenant settings in the ManualSteps template' {
        $text = [System.IO.File]::ReadAllText((Get-PackageTemplatePath -Name 'ManualSteps.md'))
        $text | Should -BeLike '*Only view and export*'
        $text | Should -Not -Match '(?m)^\s*(Set|New|Remove|Enable|Disable|Add|Update)-AipService'
    }
}

Describe 'ConvertFrom-ManualStepTemplate' {
    It 'keeps a block whose condition is true and drops one that is false' {
        $text = "# T`n<!-- if A -->`nkept`n<!-- endif -->`n<!-- if B -->`ndropped`n<!-- endif -->`nend"
        $result = ConvertFrom-ManualStepTemplate -Text $text -TenantName 'contoso' -RunFolderName 'f' -Condition @{ A = $true; B = $false }
        $result | Should -BeExactly "# T`nkept`nend`n"
    }

    It 'removes maintainer comment lines and replaces placeholders' {
        $text = "<!-- note for maintainers -->`r`n# {{TenantName}} in {{RunFolderName}}`r`n"
        ConvertFrom-ManualStepTemplate -Text $text -TenantName 'contoso' -RunFolderName 'contoso_20261201-0900' -Condition @{} |
            Should -BeExactly "# contoso in contoso_20261201-0900`n"
    }

    It 'refuses <Case>' -ForEach @(
        @{ Case = 'an unknown condition'; Text = "<!-- if Unknown -->`nx`n<!-- endif -->"; Message = '*unknown condition*' }
        @{ Case = 'a nested block'; Text = "<!-- if A -->`n<!-- if A -->`nx`n<!-- endif -->`n<!-- endif -->"; Message = '*cannot nest*' }
        @{ Case = 'an endif without if'; Text = "x`n<!-- endif -->"; Message = '*endif without if*' }
        @{ Case = 'a block that is not closed'; Text = "<!-- if A -->`nx"; Message = '*not closed*' }
    ) {
        { ConvertFrom-ManualStepTemplate -Text $Text -TenantName 'contoso' -RunFolderName 'f' -Condition @{ A = $true } } | Should -Throw -ExpectedMessage $Message
    }
}

Describe 'Golden package for the contoso run folder' {
    BeforeAll {
        $script:Golden = Get-GoldenRunFolder -Name 'golden'
        $script:GoldenInfo = Get-RunInfo -RunFolder $script:Golden
        $script:GoldenPackage = Export-RunPackage -RunFolder $script:Golden -RunInfo $script:GoldenInfo -TenantName 'contoso' -GeneratedUtc $script:GeneratedUtc
    }

    It 'reports every step as Success' {
        $script:GoldenPackage.Result | Should -Be 'Success'
        @($script:GoldenPackage.Steps | ForEach-Object { $_.Name }) | Should -Be @('ManualSteps.md', 'Summary.md and Summary.csv', 'RunManifest.json')
        @($script:GoldenPackage.Steps | Where-Object { $_.Result -ne 'Success' }).Count | Should -Be 0
    }

    It 'matches the expected <File>' -ForEach @(
        @{ File = 'Summary.md' }
        @{ File = 'Summary.csv' }
        @{ File = 'ManualSteps.md' }
    ) {
        Get-NormalizedText -Path (Join-Path -Path $script:Golden -ChildPath $File) |
            Should -BeExactly (Get-NormalizedText -Path (Join-Path -Path $script:ExpectedFolder -ChildPath $File))
    }

    It 'matches the expected RunManifest.json' {
        Get-CompactJson -Path (Join-Path -Path $script:Golden -ChildPath 'RunManifest.json') |
            Should -BeExactly (Get-CompactJson -Path (Join-Path -Path $script:ExpectedFolder -ChildPath 'RunManifest.json'))
    }

    It 'records the packaging result on the newest invocation' {
        $script:GoldenInfo.Invocations[1].Packaging | Should -Be 'Success'
        $script:GoldenInfo.Invocations[0].Packaging | Should -Be 'Success'
    }

    It 'creates the Imports folders that ManualSteps.md names' {
        foreach ($name in @(Get-ImportFolderName)) {
            Test-Path -LiteralPath (Join-Path -Path $script:Golden -ChildPath ('Imports/' + $name)) -PathType Container | Should -BeTrue -Because $name
        }
    }

    It 'puts the CLAUDE.md manifest fields in RunManifest.json' {
        $manifest = Get-NormalizedText -Path (Join-Path -Path $script:Golden -ChildPath 'RunManifest.json') | ConvertFrom-Json
        foreach ($name in @('ToolVersion', 'RunId', 'StartUtc', 'EndUtc', 'Operator', 'MachineName', 'PSVersion', 'Modules', 'Parameters', 'Sections', 'Invocations')) {
            $manifest.PSObject.Properties.Name | Should -Contain $name
        }
        $manifest.ToolVersion | Should -Be '0.1.0'
        @($manifest.Invocations).Count | Should -Be 2
        @($manifest.Modules | Where-Object { $_.Name -eq 'ExchangeOnlineManagement' })[0].Version | Should -Be '3.7.1'
        @($manifest.Modules | Where-Object { $_.Name -eq 'Microsoft.Graph.Users' }).Count | Should -Be 1
    }

    It 'shows the merged section state of the resumed folder' {
        $summary = Get-NormalizedText -Path (Join-Path -Path $script:Golden -ChildPath 'Summary.md')
        $summary | Should -BeLike '*| Licensing | Success |*'
        $summary | Should -BeLike '*| ContentExplorer | Success |*'
        $summary | Should -BeLike '*| ActivityExplorer | Not run |*'
        $summary | Should -BeLike '*| Invocations | 2 |*'
    }

    It 'contains no em dash in <File>' -ForEach @(
        @{ File = 'Summary.md' }
        @{ File = 'Summary.csv' }
        @{ File = 'ManualSteps.md' }
        @{ File = 'RunManifest.json' }
    ) {
        @(Get-EmDashMatch -Path (Join-Path -Path $script:Golden -ChildPath $File) -IncludeEscapes) | Should -BeNullOrEmpty
    }
}

Describe 'Get-RunInfo' {
    It 'returns null when Run.json is missing' {
        $folder = Join-Path -Path $TestDrive -ChildPath 'no-run-info'
        New-Item -ItemType Directory -Path (Join-Path -Path $folder -ChildPath 'status') -Force | Out-Null
        Get-RunInfo -RunFolder $folder | Should -BeNullOrEmpty
    }

    It 'throws on a damaged Run.json, so the history is never silently replaced' {
        $folder = Join-Path -Path $TestDrive -ChildPath 'bad-run-info'
        New-Item -ItemType Directory -Path (Join-Path -Path $folder -ChildPath 'status') -Force | Out-Null
        [System.IO.File]::WriteAllText((Join-Path -Path $folder -ChildPath 'status/Run.json'), '{ not json')
        { Get-RunInfo -RunFolder $folder } | Should -Throw
    }

    It 'normalizes timestamps to ISO 8601 UTC text and fills missing fields' {
        $folder = Join-Path -Path $TestDrive -ChildPath 'old-run-info'
        New-Item -ItemType Directory -Path (Join-Path -Path $folder -ChildPath 'status') -Force | Out-Null
        $json = '{"TenantName":"contoso","RunId":"r1","CreatedUtc":"2026-12-01T09:00:00Z","Invocations":[{"StartUtc":"2026-12-01T09:00:00Z","EndUtc":"2026-12-01T10:00:00Z","Operator":"admin@contoso.com"}]}'
        [System.IO.File]::WriteAllText((Join-Path -Path $folder -ChildPath 'status/Run.json'), $json)
        $info = Get-RunInfo -RunFolder $folder
        $info.CreatedUtc | Should -BeExactly '2026-12-01T09:00:00.0000000Z'
        $info.Invocations[0].EndUtc | Should -BeExactly '2026-12-01T10:00:00.0000000Z'
        $info.Invocations[0].Packaging | Should -BeNullOrEmpty
        @($info.Invocations[0].Modules).Count | Should -Be 0
    }
}

Describe 'Get-SectionSummary' {
    BeforeAll {
        $script:SectionFolder = Get-GoldenRunFolder -Name 'sections' -WithoutStatus 'SharePoint'
        $status = Get-NormalizedText -Path (Join-Path -Path $script:SectionFolder -ChildPath 'status/Purview.json') | ConvertFrom-Json
        $status.Result = 'Partial'
        $status.DataPoints[0].Result = 'Failed'
        $status.DataPoints[0].Error = 'Get-AdminAuditLogConfig: simulated'
        $status.Error = 'Simulated | failure [x](y)'
        Save-Json -InputObject $status -Path (Join-Path -Path $script:SectionFolder -ChildPath 'status/Purview.json') -Depth 6
        $script:Sections = @(Get-SectionSummary -RunFolder $script:SectionFolder)
    }

    It 'returns one row per section in run order' {
        @($script:Sections | ForEach-Object { $_.Section }) | Should -Be @(Get-SectionName)
    }

    It 'marks a core section with no status file as not run yet' {
        $row = @($script:Sections | Where-Object { $_.Section -eq 'SharePoint' })[0]
        $row.Result | Should -Be 'Not run'
        $row.Optional | Should -BeFalse
        $row.Note | Should -Be 'Not run yet.'
    }

    It 'marks an optional section with no status file as not requested' {
        $row = @($script:Sections | Where-Object { $_.Section -eq 'ActivityExplorer' })[0]
        $row.Optional | Should -BeTrue
        $row.Note | Should -Be 'Optional. Not requested.'
    }

    It 'names the failed data points' {
        $row = @($script:Sections | Where-Object { $_.Section -eq 'Purview' })[0]
        $row.Result | Should -Be 'Partial'
        $row.FailedDataPoints | Should -Be 1
        $row.FailedNames | Should -Be @('AuditConfig')
        $row.Note | Should -BeLike '*Failed data points: AuditConfig.*'
    }

    It 'suggests a rerun for the failed and missing core sections only' {
        @(Get-RerunSectionName -Sections $script:Sections) | Should -Be @('Purview', 'SharePoint')
    }

    It 'writes the rerun command and escapes tenant text in Summary.md' {
        $info = Get-RunInfo -RunFolder $script:SectionFolder
        Export-RunSummary -RunFolder $script:SectionFolder -RunInfo $info -GeneratedUtc $script:GeneratedUtc
        $text = Get-NormalizedText -Path (Join-Path -Path $script:SectionFolder -ChildPath 'Summary.md')
        $text | Should -BeLike ('*-Section Purview,SharePoint -ResumeFolder "{0}"*' -f (Get-FullPath -Path $script:SectionFolder).TrimEnd('\', '/'))
        $text | Should -BeLike '*-AdminUpn admin@contoso.com*'
        $text.Contains('Simulated \| failure \[x\](y)') | Should -BeTrue
        $text | Should -Not -BeLike '*Every section that was run succeeded*'
    }
}

Describe 'Get-RunKeyCount' {
    BeforeAll {
        $script:CountFolder = Get-GoldenRunFolder -Name 'counts' -WithoutStatus 'Licensing'
        $status = Get-NormalizedText -Path (Join-Path -Path $script:CountFolder -ChildPath 'status/Purview.json') | ConvertFrom-Json
        foreach ($point in $status.DataPoints) {
            if ($point.Name -eq 'Labels') { $point.Result = 'Failed'; $point.Error = 'Get-Label: simulated failure' }
            if ($point.Name -eq 'DlpRules') { $point.RowCount = 99 }
        }
        $status.DataPoints = @($status.DataPoints | Where-Object { $_.Name -ne 'LabelPolicies' })
        Save-Json -InputObject $status -Path (Join-Path -Path $script:CountFolder -ChildPath 'status/Purview.json') -Depth 6
        [System.IO.File]::Delete((Join-Path -Path $script:CountFolder -ChildPath 'raw/Purview/LabelPolicies.csv'))
        [System.IO.File]::Delete((Join-Path -Path $script:CountFolder -ChildPath 'raw/Licensing/PurviewSuiteUsers.csv'))
        Get-ChildItem -LiteralPath (Join-Path -Path $script:CountFolder -ChildPath 'raw/SharePoint') -File | ForEach-Object { [System.IO.File]::Delete($_.FullName) }
        [System.IO.File]::Delete((Join-Path -Path $script:CountFolder -ChildPath 'status/SharePoint.json'))
        $script:Counts = @{}
        foreach ($row in @(Get-RunKeyCount -RunFolder $script:CountFolder)) { $script:Counts[$row.Name] = $row }
    }

    It 'lists the key counts that CLAUDE.md names' {
        @(Get-PackageKeyCountDefinition | ForEach-Object { $_.Name }) |
            Should -Be @('Labels', 'Label policies', 'DLP policies', 'DLP rules', 'Sites', 'Copilot users', 'Purview Suite users')
    }

    It 'uses the row count from a data point that succeeded' {
        $script:Counts['DLP rules'].State | Should -Be 'Collected'
        $script:Counts['DLP rules'].Count | Should -Be 99
        $script:Counts['DLP policies'].Count | Should -Be 3
    }

    It 'reports a failed data point as failed, even though an older file is on disk' {
        Test-Path -LiteralPath (Join-Path -Path $script:CountFolder -ChildPath 'raw/Purview/Labels.csv') | Should -BeTrue
        $script:Counts['Labels'].State | Should -Be 'Failed'
        $script:Counts['Labels'].Count | Should -BeNullOrEmpty
        $script:Counts['Labels'].Detail | Should -BeLike '*simulated failure*'
    }

    It 'reports a file with no data point and no file as not collected, with the section result' {
        $script:Counts['Label policies'].State | Should -Be 'NotCollected'
        $script:Counts['Label policies'].Detail | Should -BeLike '*Purview result: Success*'
    }

    It 'counts the file when the section has no status file' {
        $script:Counts['Copilot users'].State | Should -Be 'Collected'
        $script:Counts['Copilot users'].Count | Should -Be 4
        $script:Counts['Copilot users'].Detail | Should -BeLike '*Counted from the file*'
    }

    It 'reports a section that was not run' {
        $script:Counts['Sites'].State | Should -Be 'NotCollected'
        $script:Counts['Sites'].Detail | Should -Be 'The SharePoint section was not run.'
        $script:Counts['Purview Suite users'].State | Should -Be 'NotCollected'
    }

    It 'shows the states in Summary.csv' {
        Export-RunSummary -RunFolder $script:CountFolder -RunInfo (Get-RunInfo -RunFolder $script:CountFolder) -GeneratedUtc $script:GeneratedUtc
        $rows = @(Import-Csv -LiteralPath (Join-Path -Path $script:CountFolder -ChildPath 'Summary.csv') | Where-Object { $_.Category -eq 'Count' })
        @($rows | Where-Object { $_.Name -eq 'Labels' })[0].Value | Should -Be ''
        @($rows | Where-Object { $_.Name -eq 'Labels' })[0].Detail | Should -BeLike 'Failed.*'
        @($rows | Where-Object { $_.Name -eq 'DLP rules' })[0].Value | Should -Be '99'
    }
}

Describe 'Get-FindingSeverityCount' {
    It 'counts fired findings by severity and the other states' {
        $folder = Get-GoldenRunFolder -Name 'finding-counts'
        $counts = Get-FindingSeverityCount -RunFolder $folder
        $counts.Available | Should -BeTrue
        $map = @{}
        foreach ($row in $counts.Rows) { $map[$row.Name] = $row.Count }
        $map['High'] + $map['Medium'] + $map['Low'] + $map['Info'] | Should -Be 34
        $map['Passed'] | Should -Be 13
        $map['Not licensed'] | Should -Be 0
        $map['Not checked'] | Should -Be 0
    }

    It 'says so when Findings.csv is missing, in the counts and in Summary.md' {
        $folder = Get-GoldenRunFolder -Name 'no-findings' -WithoutFindings
        $counts = Get-FindingSeverityCount -RunFolder $folder
        $counts.Available | Should -BeFalse
        $counts.Detail | Should -BeLike '*Findings.csv was not found*'
        Export-RunSummary -RunFolder $folder -RunInfo (Get-RunInfo -RunFolder $folder) -GeneratedUtc $script:GeneratedUtc
        Get-NormalizedText -Path (Join-Path -Path $folder -ChildPath 'Summary.md') | Should -BeLike '*Findings.csv was not found*Rerun one section*'
        @(Import-Csv -LiteralPath (Join-Path -Path $folder -ChildPath 'Summary.csv') | Where-Object { $_.Category -eq 'Findings' -and $_.Value -ne '' }).Count | Should -Be 0
    }
}

Describe 'Export-RunPackage when one output fails' {
    BeforeAll {
        $script:FailFolder = Get-GoldenRunFolder -Name 'package-fail'
        # A folder where Summary.md should go makes that one write fail.
        New-Item -ItemType Directory -Path (Join-Path -Path $script:FailFolder -ChildPath 'Summary.md') -Force | Out-Null
        $script:FailInfo = Get-RunInfo -RunFolder $script:FailFolder
        $script:FailPackage = Export-RunPackage -RunFolder $script:FailFolder -RunInfo $script:FailInfo -TenantName 'contoso' -GeneratedUtc $script:GeneratedUtc 3>$null
    }

    It 'does not throw, and reports Partial' {
        $script:FailPackage.Result | Should -Be 'Partial'
        @($script:FailPackage.Steps | Where-Object { $_.Result -eq 'Failed' } | ForEach-Object { $_.Name }) | Should -Be @('Summary.md and Summary.csv')
        @($script:FailPackage.Steps | Where-Object { $_.Result -eq 'Failed' })[0].Error | Should -Not -BeNullOrEmpty
    }

    It 'still writes the other outputs' {
        Test-Path -LiteralPath (Join-Path -Path $script:FailFolder -ChildPath 'ManualSteps.md') -PathType Leaf | Should -BeTrue
        Test-Path -LiteralPath (Join-Path -Path $script:FailFolder -ChildPath 'RunManifest.json') -PathType Leaf | Should -BeTrue
    }

    It 'records Partial on the newest invocation and in the manifest' {
        $script:FailInfo.Invocations[1].Packaging | Should -Be 'Partial'
        $manifest = Get-NormalizedText -Path (Join-Path -Path $script:FailFolder -ChildPath 'RunManifest.json') | ConvertFrom-Json
        $manifest.Invocations[1].Packaging | Should -Be 'Partial'
    }
}

Describe 'Export-FileHashList' {
    BeforeAll {
        $script:HashFolder = Get-GoldenRunFolder -Name 'hashes'
        Export-RunPackage -RunFolder $script:HashFolder -RunInfo (Get-RunInfo -RunFolder $script:HashFolder) -TenantName 'contoso' -GeneratedUtc $script:GeneratedUtc | Out-Null
        # A stale Hashes.csv from an earlier invocation must be replaced, not listed.
        [System.IO.File]::WriteAllText((Join-Path -Path $script:HashFolder -ChildPath 'Hashes.csv'), 'stale')
        $script:HashResult = Export-FileHashList -RunFolder $script:HashFolder
        $script:HashRows = @(Import-Csv -LiteralPath (Join-Path -Path $script:HashFolder -ChildPath 'Hashes.csv'))
    }

    It 'reports Success with the file count and the hash of Hashes.csv' {
        $script:HashResult.Result | Should -Be 'Success'
        $script:HashResult.Files | Should -Be $script:HashRows.Count
        $script:HashResult.Sha256 | Should -Be (Get-FileHash -LiteralPath (Join-Path -Path $script:HashFolder -ChildPath 'Hashes.csv') -Algorithm SHA256).Hash
    }

    It 'lists every file except Hashes.csv, in ordinal order, with backslash paths' {
        @($script:HashRows | ForEach-Object { $_.Path }) | Should -Be @(Get-RelativeFileList -Folder $script:HashFolder)
        @($script:HashRows | Where-Object { $_.Path -like '*Hashes.csv' }).Count | Should -Be 0
        @($script:HashRows | Where-Object { $_.Path -like '*/*' }).Count | Should -Be 0
        @($script:HashRows | ForEach-Object { $_.Path }) | Should -Contain 'raw\Purview\Labels.csv'
        @($script:HashRows | ForEach-Object { $_.Path }) | Should -Contain 'status\Run.json'
    }

    It 'records the SHA-256 and size of each file' {
        @(Test-HashListMatch -Folder $script:HashFolder) | Should -BeNullOrEmpty
        $row = @($script:HashRows | Where-Object { $_.Path -eq 'Summary.md' })[0]
        [long]$row.Bytes | Should -Be (Get-Item -LiteralPath (Join-Path -Path $script:HashFolder -ChildPath 'Summary.md')).Length
        $row.SHA256 | Should -Match '^[0-9A-F]{64}$'
    }

    It 'detects a file changed after hashing' {
        $path = Join-Path -Path $script:HashFolder -ChildPath 'raw/Purview/Labels.csv'
        $before = [System.IO.File]::ReadAllText($path)
        try {
            [System.IO.File]::AppendAllText($path, 'x')
            @(Test-HashListMatch -Folder $script:HashFolder) | Should -Contain 'Hash differs: raw\Purview\Labels.csv'
        }
        finally {
            [System.IO.File]::WriteAllText($path, $before)
        }
    }

    It 'returns Failed and does not throw when the folder is missing' {
        $result = Export-FileHashList -RunFolder (Join-Path -Path $TestDrive -ChildPath 'does-not-exist') 3>$null
        $result.Result | Should -Be 'Failed'
        $result.Error | Should -Not -BeNullOrEmpty
    }
}

Describe 'Export-RunArchive' {
    BeforeAll {
        $script:ZipFolder = Get-GoldenRunFolder -Name 'zip'
        Export-RunPackage -RunFolder $script:ZipFolder -RunInfo (Get-RunInfo -RunFolder $script:ZipFolder) -TenantName 'contoso' -GeneratedUtc $script:GeneratedUtc | Out-Null
        Export-FileHashList -RunFolder $script:ZipFolder | Out-Null
        $script:ZipResult = Export-RunArchive -RunFolder $script:ZipFolder
    }

    It 'writes the zip next to the run folder, named after it' {
        $script:ZipResult.Result | Should -Be 'Success'
        $script:ZipResult.Path | Should -Be ((Get-FullPath -Path $script:ZipFolder).TrimEnd('\', '/') + '.zip')
        Test-Path -LiteralPath $script:ZipResult.Path -PathType Leaf | Should -BeTrue
        @(Get-ChildItem -LiteralPath $script:ZipFolder -Recurse -File -Filter '*.zip').Count | Should -Be 0
        $script:ZipResult.Sha256 | Should -Be (Get-FileHash -LiteralPath $script:ZipResult.Path -Algorithm SHA256).Hash
    }

    It 'holds the run folder as its top folder, with every file' {
        $extracted = Join-Path -Path $TestDrive -ChildPath 'zip-extracted'
        Expand-Archive -LiteralPath $script:ZipResult.Path -DestinationPath $extracted -Force
        @(Get-ChildItem -LiteralPath $extracted | ForEach-Object { $_.Name }) | Should -Be @('contoso_20261201-0900')
        $inner = Join-Path -Path $extracted -ChildPath 'contoso_20261201-0900'
        @(Get-RelativeFileList -Folder $inner) | Should -Be @(Get-RelativeFileList -Folder $script:ZipFolder)
        Test-Path -LiteralPath (Join-Path -Path $inner -ChildPath 'Hashes.csv') -PathType Leaf | Should -BeTrue
        # The hashes inside the zip still match the files inside the zip.
        @(Test-HashListMatch -Folder $inner) | Should -BeNullOrEmpty
    }

    It 'replaces an existing zip' {
        [System.IO.File]::WriteAllText($script:ZipResult.Path, 'old')
        $again = Export-RunArchive -RunFolder $script:ZipFolder
        $again.Result | Should -Be 'Success'
        (Get-Item -LiteralPath $again.Path).Length | Should -BeGreaterThan 3
    }

    It 'refuses a destination inside the run folder and does not throw' {
        $result = Export-RunArchive -RunFolder $script:ZipFolder -DestinationPath (Join-Path -Path $script:ZipFolder -ChildPath 'inside.zip') 3>$null
        $result.Result | Should -Be 'Failed'
        $result.Error | Should -BeLike '*outside the run folder*'
        Test-Path -LiteralPath (Join-Path -Path $script:ZipFolder -ChildPath 'inside.zip') | Should -BeFalse
    }
}

Describe 'Orchestrator packages the run, and rebuilds the package after a section rerun' {
    BeforeAll {
        $script:SavedPath = $env:PATH
        if ([System.IO.Path]::DirectorySeparatorChar -ne '\') {
            $bin = Join-Path -Path $TestDrive -ChildPath 'bin'
            New-Item -ItemType Directory -Path $bin -Force | Out-Null
            $shim = Join-Path -Path $bin -ChildPath 'powershell.exe'
            [System.IO.File]::WriteAllText($shim, "#!/bin/sh`nPOWERSHELL_TELEMETRY_OPTOUT=1 exec pwsh `"`$@`"`n")
            & chmod +x $shim
            $env:PATH = $bin + [System.IO.Path]::PathSeparator + $env:PATH
        }
        $script:Collectors = Join-Path -Path $TestDrive -ChildPath 'stub-collectors'
        New-Item -ItemType Directory -Path $script:Collectors -Force | Out-Null
        foreach ($name in (Get-SectionName)) {
            Copy-Item -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath 'fixtures/collectors/StubCollector.ps1') -Destination (Join-Path -Path $script:Collectors -ChildPath ($name + '.ps1'))
        }
        $env:PURVIEW_DISCOVERY_STUB_REPO = $script:RepoRoot
        $outputRoot = Join-Path -Path $TestDrive -ChildPath 'orchestrated'

        # First run: SharePoint finishes Partial.
        $env:PURVIEW_DISCOVERY_STUB_BEHAVIOR = 'SharePoint=Partial'
        $arguments = @{ TenantName = 'contoso'; AdminUpn = 'admin@contoso.com'; CollectorRoot = $script:Collectors; SkipPreflight = $true; OutputRoot = $outputRoot; Zip = $true }
        $script:FirstOutput = & "$PSScriptRoot/../Invoke-PurviewDiscovery.ps1" @arguments *>&1 | Out-String
        $script:FirstExit = $LASTEXITCODE
        $script:Run = @(Get-ChildItem -LiteralPath $outputRoot -Directory)[0].FullName
        $script:Zip = $script:Run + '.zip'
        $script:FirstSummary = Get-NormalizedText -Path (Join-Path -Path $script:Run -ChildPath 'Summary.md')
        $script:FirstHashProblems = @(Test-HashListMatch -Folder $script:Run)
        $script:FirstZipHash = (Get-FileHash -LiteralPath $script:Zip -Algorithm SHA256).Hash

        # Rerun only SharePoint into the same folder; it succeeds this time.
        $env:PURVIEW_DISCOVERY_STUB_BEHAVIOR = ''
        $rerun = @{ TenantName = 'contoso'; AdminUpn = 'admin@contoso.com'; CollectorRoot = $script:Collectors; SkipPreflight = $true; Section = @('SharePoint'); ResumeFolder = $script:Run; Zip = $true }
        $script:SecondOutput = & "$PSScriptRoot/../Invoke-PurviewDiscovery.ps1" @rerun *>&1 | Out-String
        $script:SecondExit = $LASTEXITCODE
    }

    AfterAll {
        $env:PATH = $script:SavedPath
        foreach ($name in @('PURVIEW_DISCOVERY_STUB_REPO', 'PURVIEW_DISCOVERY_STUB_BEHAVIOR')) { [Environment]::SetEnvironmentVariable($name, $null) }
    }

    It 'writes the full CLAUDE.md layout on the first run' {
        foreach ($name in @('Summary.md', 'Summary.csv', 'Findings.md', 'Findings.csv', 'ManualSteps.md', 'RunManifest.json', 'Hashes.csv')) {
            Test-Path -LiteralPath (Join-Path -Path $script:Run -ChildPath $name) -PathType Leaf | Should -BeTrue -Because $name
        }
        foreach ($name in @('raw', 'status', 'logs', 'Imports')) {
            Test-Path -LiteralPath (Join-Path -Path $script:Run -ChildPath $name) -PathType Container | Should -BeTrue -Because $name
        }
        Test-Path -LiteralPath $script:Zip -PathType Leaf | Should -BeTrue
    }

    It 'exits 1 when a section is Partial, and shows it in Summary.md with the rerun command' {
        $script:FirstExit | Should -Be 1
        $script:FirstSummary | Should -BeLike '*| SharePoint | Partial |*'
        $script:FirstSummary | Should -BeLike '*-Section SharePoint -ResumeFolder*'
        $script:FirstOutput | Should -BeLike '*Packaging*Success*'
    }

    It 'hashes every file in its final form, the orchestrator transcript included' {
        $script:FirstHashProblems | Should -BeNullOrEmpty
        $script:FirstOutput | Should -BeLike '*SHA-256 of Hashes.csv*'
    }

    It 'exits 0 after the rerun succeeds' {
        $script:SecondExit | Should -Be 0
    }

    It 'rebuilds Summary.md and Summary.csv with the merged section state' {
        $summary = Get-NormalizedText -Path (Join-Path -Path $script:Run -ChildPath 'Summary.md')
        $summary | Should -BeLike '*| SharePoint | Success |*'
        $summary | Should -BeLike '*| Licensing | Success |*'
        $summary | Should -BeLike '*| Invocations | 2 |*'
        $summary | Should -BeLike '*Every section that was run succeeded.*'
        $rows = @(Import-Csv -LiteralPath (Join-Path -Path $script:Run -ChildPath 'Summary.csv'))
        @($rows | Where-Object { $_.Category -eq 'Section' -and $_.Name -eq 'SharePoint' })[0].Value | Should -Be 'Success'
        @($rows | Where-Object { $_.Category -eq 'Section' -and $_.Name -eq 'Purview' })[0].Value | Should -Be 'Success'
    }

    It 'rebuilds RunManifest.json with both invocations and their parameters' {
        $manifest = Get-NormalizedText -Path (Join-Path -Path $script:Run -ChildPath 'RunManifest.json') | ConvertFrom-Json
        @($manifest.Invocations).Count | Should -Be 2
        @($manifest.Invocations[1].Parameters.Section) | Should -Be @('SharePoint')
        $manifest.Invocations[1].Parameters.ResumeFolder | Should -Be $script:Run
        $manifest.Invocations[0].Packaging | Should -Be 'Success'
        $manifest.Invocations[1].Packaging | Should -Be 'Success'
        @($manifest.Sections | Where-Object { $_.Section -eq 'SharePoint' })[0].Result | Should -Be 'Success'
        $manifest.ModulesNote | Should -BeLike '*preflight was skipped*'
    }

    It 'keeps both invocations in status\Run.json, with the packaging result' {
        $info = Get-RunInfo -RunFolder $script:Run
        @($info.Invocations).Count | Should -Be 2
        @($info.Invocations | ForEach-Object { $_.Packaging }) | Should -Be @('Success', 'Success')
        @($info.Invocations | ForEach-Object { $_.PSEdition }) | Should -Not -Contain $null
    }

    It 'rebuilds Hashes.csv to match every file after the rerun' {
        @(Test-HashListMatch -Folder $script:Run) | Should -BeNullOrEmpty
    }

    It 'replaces the zip with one that holds the rebuilt files' {
        (Get-FileHash -LiteralPath $script:Zip -Algorithm SHA256).Hash | Should -Not -Be $script:FirstZipHash
        $extracted = Join-Path -Path $TestDrive -ChildPath 'rerun-zip'
        Expand-Archive -LiteralPath $script:Zip -DestinationPath $extracted -Force
        $inner = Join-Path -Path $extracted -ChildPath (Split-Path -Path $script:Run -Leaf)
        Get-NormalizedText -Path (Join-Path -Path $inner -ChildPath 'Summary.md') | Should -BeLike '*| SharePoint | Success |*'
        @(Test-HashListMatch -Folder $inner) | Should -BeNullOrEmpty
    }
}
