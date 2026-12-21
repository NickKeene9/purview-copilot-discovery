# Changelog

All notable changes to this project are recorded here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project uses
[Semantic Versioning](https://semver.org/).

## [Unreleased]

### Added

- `lib/Common.psm1`: console helpers (`Write-Section`, `Write-Step`, `Write-Warn`, `Write-RerunHint`), `Invoke-DataPoint`, `Save-Csv`, `Save-Json`, `Save-Text`, section status read and write helpers, `New-RunFolder`, `Get-PropertyValue`, `Get-LabelPathMap`, and `Get-LabelReference`.
- `lib/Preflight.ps1`: Windows PowerShell 5.1 check, module checks with `-InstallMissing` (CurrentUser scope), Graph sub-module version check, `Unblock-File`, and the roles and sign-in notice.
- `Invoke-PurviewDiscovery.ps1`: parameters, pasted-script detection, run folder creation, one child process per collector with a timeout, status collection, `-Section`, `-ResumeFolder` with a tenant check, and `status/Run.json`.
- Tests: `Common.Tests.ps1`, `Preflight.Tests.ps1`, and `Orchestrator.Tests.ps1` (end to end with a stub collector).
- Repository scaffold: folder layout, `VERSION`, `LICENSE`, `.gitignore`, `.gitattributes`, README stub.
- Read-only guardrail test (`tests/ReadOnly.Tests.ps1`) with its allowlist (`tests/allowlist.json`) and AST scanner (`tests/helpers/Guardrails.psm1`).
- No em dash test (`tests/NoEmDash.Tests.ps1`).
- Windows PowerShell 5.1 compatibility test (`tests/Compatibility.Tests.ps1`).
- Test runner (`tests/Invoke-Tests.ps1`) for Pester and PSScriptAnalyzer.
