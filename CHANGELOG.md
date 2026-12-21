# Changelog

All notable changes to this project are recorded here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project uses
[Semantic Versioning](https://semver.org/).

## [Unreleased]

### Added

- `collectors/Purview.ps1` and `lib/Purview.psm1`: Exchange Online and IPPS collector (Get cmdlets only, one process, Exchange reads before the IPPS sign-in). Writes every Purview file in CLAUDE.md, each with a `_Full.json` raw export. Parses LabelActions, policy Settings, and DLP conditions in every form seen so far, resolves every label reference to `Path (guid)` (by Guid, ImmutableId, or unique name; ambiguous names are reported, not guessed), flags `IPC_USER_ID_OWNER` entries, and finds DLP rule label references by searching each serialized rule for every label Guid and ImmutableId. If one sign-in fails, the other session still runs.
- `Write-DataPointResult` in `lib/Common.psm1`, for sign-in steps and skipped data points.
- Contoso Purview fixtures: cmdlet output in `tests/fixtures/exchange/contoso` (including duplicate sub-label names under different parents), expected output in `tests/fixtures/contoso/raw/Purview`, and a fake `ExchangeOnlineManagement` module in `tests/fixtures/modules`.
- `tests/Purview.Tests.ps1`: parser unit tests, collector runs against the fake module (output must match the fixtures), failure handling, and one orchestrator run with the real collector.
- `collectors/Licensing.ps1` and `lib/Licensing.psm1`: Graph collector (read scopes only, GET requests only, token kept in the process) that writes `Licenses.csv`, `ServicePlans.csv`, `CopilotUsers.csv`, `PurviewSuiteUsers.csv`, `EntraP1.csv`, `DynamicGroupRule.txt`, `TenantInfo.csv`, `LicenseGroups.csv`, and the raw Graph objects as JSON. Assignment source (Direct or group name) comes from `licenseAssignmentStates`. The MIP_S_CLP2 plan ID is read from the tenant's SKUs.
- Contoso fixtures: Graph responses in `tests/fixtures/graph/contoso`, expected Licensing output in `tests/fixtures/contoso/raw/Licensing`, and a fake `Microsoft.Graph.Authentication` module in `tests/fixtures/modules` that serves them.
- `tests/Licensing.Tests.ps1`: unit tests for the data shaping, collector runs against the fake module (output must match the fixtures), failure handling, and one orchestrator run with the real collector.
- `lib/Common.psm1`: console helpers (`Write-Section`, `Write-Step`, `Write-Warn`, `Write-RerunHint`), `Invoke-DataPoint`, `Save-Csv`, `Save-Json`, `Save-Text`, section status read and write helpers, `New-RunFolder`, `Get-PropertyValue`, `Get-LabelPathMap`, and `Get-LabelReference`.
- `lib/Preflight.ps1`: Windows PowerShell 5.1 check, module checks with `-InstallMissing` (CurrentUser scope), Graph sub-module version check, `Unblock-File`, and the roles and sign-in notice.
- `Invoke-PurviewDiscovery.ps1`: parameters, pasted-script detection, run folder creation, one child process per collector with a timeout, status collection, `-Section`, `-ResumeFolder` with a tenant check, and `status/Run.json`.
- Tests: `Common.Tests.ps1`, `Preflight.Tests.ps1`, and `Orchestrator.Tests.ps1` (end to end with a stub collector).
- Repository scaffold: folder layout, `VERSION`, `LICENSE`, `.gitignore`, `.gitattributes`, README stub.
- Read-only guardrail test (`tests/ReadOnly.Tests.ps1`) with its allowlist (`tests/allowlist.json`) and AST scanner (`tests/helpers/Guardrails.psm1`).
- No em dash test (`tests/NoEmDash.Tests.ps1`).
- Windows PowerShell 5.1 compatibility test (`tests/Compatibility.Tests.ps1`).
- Test runner (`tests/Invoke-Tests.ps1`) for Pester and PSScriptAnalyzer.

### Changed

- Read-only scanner: a command with forbidden parameters (Connect-IPPSSession) may not be splatted, because splatting would hide them.
- `Save-Csv`: `-Columns` sets the order and the empty-file header, and columns not in the list are kept after it.
- Read-only scanner: a constrained command such as `Invoke-MgGraphRequest` may be named in a string (mocks, log records). Its calls are still checked against the constraint.
- `Save-Csv` passes `-NoTypeInformation` only on Windows PowerShell 5.1, where it is needed. PowerShell 7 warns that it is obsolete.
