# Changelog

All notable changes to this project are recorded here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project uses
[Semantic Versioning](https://semver.org/).

## [Unreleased]

## [0.3.0] - 2026-12-21

SharePoint Advanced Management imports and a client-facing workbook.

### Added

- `lib/Imports.psm1` and `rules/imports-map.json`: reads the data access governance reports saved as CSV in `<run folder>\Imports\SharePointAdvancedManagement\` on every run and with `-ReportOnly`. Files are matched to a report by file name and their columns are mapped through header aliases (`# VERIFY:` file names and headers). Writes `raw/Imports/ReportFiles.csv` and, for each imported report, `AnyoneLinks.csv`, `OrganizationLinks.csv`, `ExternalLinks.csv`, `SitePermissions.csv`, and `EveryoneGrants.csv`, with `status/Imports.json`. Lines above the header, totals rows, counts with commas, and duplicate sites across files are handled. A report whose sites are all on another tenant's SharePoint is refused.
- Rules SAM-001 (sites shared with Everyone or Everyone except external users, High), SAM-002 (sites with Anyone links, High), and SAM-003 (sites with organization-wide links, Medium). Until a report is imported its rule shows Not checked, never passed (50 rules in all).
- `Findings-Client.xlsx`: the workbook for the client's IT contact, with a short Cover sheet, no Command or Rule ID columns, evidence keyed by issue number, and Not checked reasons with no file paths or rerun commands.
- `tests/Imports.Tests.ps1`, contoso report files in `tests/fixtures/imports/`, and client workbook tests.

### Changed

- The LIC-004 and SPO-009 fix text no longer names other rule IDs, and a test keeps rule text free of them.
- `ManualSteps.md` says how to name the downloaded reports and rebuild with `-ReportOnly`.
- `.gitignore` re-includes `tests/fixtures/**/Imports/` (contoso data only), so the import fixtures are tracked. Every other `Imports/` folder stays ignored.
- The orchestrator records the Imports and client workbook results in `status/Run.json`, prints them in the summary, and exits 1 when an imported report could not be read.

## [0.2.0] - 2026-12-21

Fixes from the first live run, a remediation workbook, and new rules.

### Added

- `rules/license-map.json`: capabilities (CopilotDlp, AutoLabeling, TeamsDlp, AuditPremium, SensitivityLabelsBasic, DlpExchangeSpoOdb, EntraP1), each with the service plans that unlock it. Every entry is marked `verified: false` until it is checked against Microsoft's service description.
- `raw/Licensing/Capabilities.csv`: each capability, whether the tenant has it, and the matching plans. LIC-003, LIC-004, and the dynamic group rule read plans through the map.
- `NotLicensed` data point result. A collector skips a cmdlet when Capabilities.csv says the tenant lacks the capability, and an error that matches a "not licensed" pattern (`Test-NotLicensedError` in `lib/Common.psm1`, patterns marked `# VERIFY:`) is recorded as `NotLicensed` with the raw error kept. A section with only `Success` and `NotLicensed` data points is `Success`. Findings show "Not licensed" and never say "failed".
- `lib/OutputColumns.json`: one registry of the columns of every raw CSV, so a data point with zero rows writes a header-only file and is `Success` with 0 rows, not a failure.
- `raw/Licensing/GroupOwners.csv` (Microsoft 365 group owners, owner count, member and guest counts) and `raw/Licensing/Guests.csv` (guest accounts, without last sign-in).
- `raw/Purview/PolicyConfig.csv` from `Get-PolicyConfig`.
- `lib/Join.psm1` and `raw/Joined/Sites.csv`: SharePoint sites joined with group owners, with `IsSystemSite`, `EffectiveOwner`, and `IsOwnerless`. `rules/system-sites.json` lists the system site templates and URL patterns.
- `-ReportOnly` with `-ResumeFolder`: rebuilds the join, findings, workbook, and packaging from an existing run folder with no sign-in and no collector. The tenant is read from `status/Run.json` or the folder name.
- `Findings.xlsx` (`lib/Workbook.psm1`): Summary, Findings, Evidence, Passed, and Not checked sheets, with severity fills, a Status list (Open, In progress, Done, Accepted risk), Owner and Notes columns, frozen headers, filters, and print settings. Written through ImportExcel's EPPlus library, cell values only, so tenant text that starts with `=` never becomes a formula. ImportExcel is optional: preflight reports it, `-InstallMissing` installs it, and without it the run warns once with the install command.
- `findings/<RuleId>.csv`: every evidence item for each fired rule. Inline evidence is capped at 10 items, then "plus N more (see Evidence sheet)".
- New rules: SPO-013, SPO-014, SPO-015, DLP-008, DLP-009, DLP-010, DLP-011, DLP-012, LBL-008, LBL-009, LBL-010, LBL-011, RET-001, RET-002, IRM-001, ID-001 (47 rules in all).
- Named checks `Test-CopilotDlpEnforcement`, `Test-DisabledRuleInEnabledPolicy`, `Test-DlpSitCoverage`, `Test-HighlyConfidentialOrgWideAccess`, `Test-LabelPolicyDefault`, and `Test-RetentionLocationCoverage`.
- A `variant` findings scenario, and `tests/Columns.Tests.ps1`, `tests/Join.Tests.ps1`, `tests/Workbook.Tests.ps1`.

### Changed

- Rules use a plain-language schema: a title of 8 words or fewer, one-sentence `impact` and `fix` of 25 words or fewer, a separate `command`, `area` and `effort` values, and `found` and `pass` text. `recommendation` is gone. Tests enforce the limits.
- `Findings.md` is a short read (counts, top issues, other issues, not checked). `Findings.csv` keeps every field.
- SPO-011 fires only for non-system sites with no effective owner, or a group with 0 owners. SPO-009, SPO-010, and SPO-012 skip system sites.
- DLP-006 now means no Copilot location policy at all. DLP-008 covers Copilot policies that exist but only in test mode, or only as a Microsoft default policy.
- LBL-005 reads only label policies: `Get-LabelPolicy` output is filtered to sensitivity label policies, and other policy types are reported, not mixed in.
- Summary finding counts add Not licensed, Not checked, and Passed rows.
- `-TenantName` and `-AdminUpn` may be empty only with `-ReportOnly`.

## [0.1.0] - 2026-12-21

### Added

- `docs/Roles.md`: sign-ins and roles for each section, least-privilege equivalents, the Graph consent prompt, the Content Explorer List Viewer requirement, and the roles for each manual step.
- `docs/Troubleshooting.md`: pasted script, Connect-IPPSSession hangs and sign-in loops, `-Device` on Connect-IPPSSession, the SharePoint module under PowerShell 7, the Graph consent prompt, execution policy and `Unblock-File`, and a table of other console messages and section states.
- `docs/Output.md`: the run folder layout, conventions (label references, raw JSON, empty cells), and every file and column, including status files, transcripts, and `Imports\`.
- `docs/AddingRules.md`: the rule schema, the check grammar, named checks, the three fixture scenarios, and the steps (with tested commands) to regenerate the expected findings and packaging files.
- `docs/FirstRun.md`: checklist for the first live tenant, covering every `# VERIFY:` item by section and what to compare in the output and the portals, plus a read-only confirmation from the audit log.
- `collectors/ContentExplorer.ps1` (experimental, `-IncludeContentExplorer`): label item counts by workload through `Export-ContentExplorerData -TagType Sensitivity -PageSize 1`, one query per label display name and workload (Exchange, SharePoint, OneDrive, Teams), keeping only the summary record of each response, never item names. Writes `LabelItemCounts.csv` (label path and GUID, workload, count, IsAmbiguousName, IsExternalLabel, IsDirectEncryption, Result, Error), `LabelItemCounts_Full.json`, and `Labels_Full.json`. The tenant ID from `raw/Licensing/TenantInfo.csv` is also queried, as direct encryption. One failed or unparsed query never stops the others; the section ends Partial and the count says how many.
- `collectors/ActivityExplorer.ps1` (experimental, `-IncludeActivityExplorer`): label applied, changed, and removed events over the last 30 days (`-Days`, 1 to 30) through `Export-ActivityExplorerData -OutputFormat Json -PageSize 5000`, following the page watermark. Paging stops at the last page, at `-MaxRecords` (default 200000), or when the service repeats a watermark, and any early stop is recorded as a failed data point. Writes `LabelActivity.csv` (timestamp, activity, user, workload, label and old label as `Path (guid)`, IsExternalLabel, IsDirectEncryption), `LabelActivity_Summary.csv` (counts and distinct users by label, old label, activity, and workload, so downgrades stand out), `LabelActivity_Full.json`, and `Labels_Full.json`. If `Get-Label` fails, the activity is still exported with labels shown as unresolved, never guessed as external.
- `lib/Explorer.psm1`: label reference resolution for both collectors (tenant label, external label, direct encryption, ambiguous or unknown name), the content explorer tag list and count rows, and the activity explorer page parser, rows, and summary. Every cmdlet parameter and output property that has not been checked against a real tenant is marked `# VERIFY:`.
- The fake `ExchangeOnlineManagement` module serves `Export-ContentExplorerData` and `Export-ActivityExplorerData` (with paging, throttling, unparsed responses, and a repeated watermark), with contoso data in `tests/fixtures/exchange/contoso` and expected output in `tests/fixtures/contoso/raw/ContentExplorer` and `tests/fixtures/contoso/raw/ActivityExplorer`.
- `tests/Explorer.Tests.ps1`: unit tests for `lib/Explorer.psm1`, collector runs against the fake module (output must match the fixtures), paging and failure handling, and one orchestrator run with both real collectors.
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

- `README.md`: complete, with what the tool does and never does, requirements, quick start, parameters, exit codes, output, rerunning a section, the optional collectors, roles, data handling, and links to the docs.
- `templates/ManualSteps.md`: when the ContentExplorer collector ran, the portal steps now ask the operator to check external labels (shown as GUIDs) and sub-labels that share a display name; when the ActivityExplorer collector ran, the step describes its output.
- The orchestrator exit code is 0 only when every section, the findings, packaging, `Hashes.csv`, and the zip (when requested) succeed.
- `ConvertTo-MarkdownText` moved from `lib/Findings.psm1` to `lib/Common.psm1`, so packaging can escape tenant values without the findings engine.
- `ConvertTo-BoolValue`, `ConvertTo-TextValue`, and `ConvertTo-DateText` moved from `lib/Purview.psm1` to `lib/Common.psm1`, so the SharePoint collector can use them.
- Golden file tests compare JSON files after a parse and a compact rewrite, because Windows PowerShell 5.1 and PowerShell 7 indent `ConvertTo-Json` output differently.
- Read-only scanner: a command with forbidden parameters (Connect-IPPSSession) may not be splatted, because splatting would hide them.
- `Save-Csv`: `-Columns` sets the order and the empty-file header, and columns not in the list are kept after it.
- Read-only scanner: a constrained command such as `Invoke-MgGraphRequest` may be named in a string (mocks, log records). Its calls are still checked against the constraint.
- `Save-Csv` passes `-NoTypeInformation` only on Windows PowerShell 5.1, where it is needed. PowerShell 7 warns that it is obsolete.
