# Changelog

All notable changes to this project are recorded here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project uses
[Semantic Versioning](https://semver.org/).

## [Unreleased]

### Added

- `lib/Package.ps1`: packaging, rebuilt from the whole run folder after every invocation, so a `-Section -ResumeFolder` rerun updates it. Writes `Summary.md` and `Summary.csv` (run details, the merged result of every section with failed data point names, key counts for labels, label policies, DLP policies and rules, sites, Copilot users, and Purview Suite users, finding counts by severity, and the rerun command for any section that did not succeed), `ManualSteps.md`, and `RunManifest.json` (tool version, run ID, UTC start and end, operator, machine, PowerShell edition and version, module versions across invocations, parameters, section results, findings counts, and every invocation). Each output is built in its own try/catch.
- `Hashes.csv`: SHA-256, size, and last write time of every file in the run folder except itself, in ordinal path order. It is written after the orchestrator transcript stops, so it covers every file in its final form. The SHA-256 of `Hashes.csv` is printed.
- `-Zip`: `Compress-Archive` of the run folder to `<run folder>.zip` next to it (never inside it), replaced on a rerun. The zip's SHA-256 is printed.
- `templates/Summary.md.template`, and `templates/ManualSteps.md` with the portal-only steps: Content explorer and Activity explorer (only when their optional collectors did not succeed), SharePoint Advanced Management data access governance reports, the DSPM for AI oversharing assessment, label and DLP policy screenshots, and the Rights Management super user feature, each with the `Imports\` subfolder to save it in. Packaging creates those subfolders.
- `status/Run.json` invocations now record `PSEdition`, the module versions from preflight, and the packaging result.
- Package fixtures (`tests/fixtures/package`: section status files and a two-invocation `Run.json` for the contoso run) and the expected `Summary.md`, `Summary.csv`, `ManualSteps.md`, and `RunManifest.json`.
- `tests/Package.Tests.ps1`: templates, golden outputs, key count and section state edge cases, a failed output that does not stop the others, `Hashes.csv` checks (every file, ordinal order, hashes match), zip checks, and an orchestrator run that reruns one section into the same folder and checks that every packaged file, `Hashes.csv`, and the zip are rebuilt.
- `rules/findings.json`: the 31 initial rules from CLAUDE.md (LIC, AUD, LBL, DLP, SPO), each with severity, source, evidence columns, impact, recommendation, and a phase reference from the engagement's Discovery, Taxonomy, and Policies steps.
- `lib/Findings.psm1`: findings engine. Simple checks are parsed by a fixed grammar (`Column -op value`, joined with `-and` / `-or`) and evaluated by comparing CSV cells in code; no script block is built from rule text and nothing in a rule is ever run. Each rule ends as Fired, NotFired, NotEvaluated (its data is missing, with the section result), or Error (invalid rule, or a column it reads is missing). Sources are limited to `<Section>/<File>.csv` under the run folder's `raw` folder. Writes `Findings.md` (grouped by severity, with evidence, impact, recommendation, and phase; tenant values are escaped) and `Findings.csv` (one row per rule).
- `lib/Checks.ps1`: named checks for LIC-004, LBL-001, LBL-004, LBL-007, DLP-004, and SPO-010, called only through a literal dispatch switch.
- `templates/Findings.md.template`.
- `Invoke-PurviewDiscovery.ps1` builds the findings after the collectors, from every raw file in the run folder, so a `-Section -ResumeFolder` rerun rebuilds them. A findings failure is reported and sets exit code 1; the raw data is unaffected.
- Findings fixtures: `tests/fixtures/findings/remediated` and `tests/fixtures/findings/unconfigured` (with the collector fixtures in `tests/fixtures/contoso`, every rule fires in at least one and stays quiet in at least one), and the expected contoso `Findings.md` and `Findings.csv` in `tests/fixtures/findings/expected/contoso`.
- `tests/Findings.Tests.ps1`: rules file checks, exact fired sets per scenario, evaluator and named check unit tests, rule validation (including path traversal and unknown functions), missing data, reports, and an orchestrator run that rebuilds findings after a rerun.
- `collectors/SharePoint.ps1` and `lib/SharePoint.psm1`: SharePoint Online collector (`Connect-SPOService`, `Get-SPOTenant`, `Get-SPOSite -Limit All -Detailed`, with `-IncludePersonalSite $true` only when `-IncludeOneDrive` is set). Writes `SPOTenant.csv` (missing tenant properties are listed in `MissingProperties` instead of failing), `SPOTenant_Full.json`, `SPOSites.csv`, `SPOSites_Full.json`, and `SPOSites_Summary.csv` (totals, then counts by template and by sharing capability). Site labels are resolved to `Path (guid)` from the run's `raw/Purview/Labels_Full.json`; without it, the GUID is kept and a warning is shown. `-BrowserAuth` adds `-UseSystemBrowser $true` when the module has it.
- Contoso SharePoint fixtures: cmdlet output in `tests/fixtures/sharepoint/contoso`, expected output in `tests/fixtures/contoso/raw/SharePoint` (with OneDrive) and `tests/fixtures/sharepoint/expected-no-onedrive`, and a fake `Microsoft.Online.SharePoint.PowerShell` module in `tests/fixtures/modules`.
- `tests/SharePoint.Tests.ps1`: unit tests, collector runs against the fake module, failure handling, and one orchestrator run with `-ResumeFolder` and `-IncludeOneDrive`.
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

- The orchestrator exit code is 0 only when every section, the findings, packaging, `Hashes.csv`, and the zip (when requested) succeed.
- `ConvertTo-MarkdownText` moved from `lib/Findings.psm1` to `lib/Common.psm1`, so packaging can escape tenant values without the findings engine.
- `ConvertTo-BoolValue`, `ConvertTo-TextValue`, and `ConvertTo-DateText` moved from `lib/Purview.psm1` to `lib/Common.psm1`, so the SharePoint collector can use them.
- Golden file tests compare JSON files after a parse and a compact rewrite, because Windows PowerShell 5.1 and PowerShell 7 indent `ConvertTo-Json` output differently.
- Read-only scanner: a command with forbidden parameters (Connect-IPPSSession) may not be splatted, because splatting would hide them.
- `Save-Csv`: `-Columns` sets the order and the empty-file header, and columns not in the list are kept after it.
- Read-only scanner: a constrained command such as `Invoke-MgGraphRequest` may be named in a string (mocks, log records). Its calls are still checked against the constraint.
- `Save-Csv` passes `-NoTypeInformation` only on Windows PowerShell 5.1, where it is needed. PowerShell 7 warns that it is obsolete.
