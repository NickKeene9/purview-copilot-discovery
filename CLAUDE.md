# CLAUDE.md: purview-copilot-discovery

Build rules for this repository. Read this file fully before writing code. These rules apply to every phase.

## What this repo is

A public, read-only PowerShell toolkit that runs one command against a Microsoft 365 tenant and collects everything needed to plan a Purview sensitivity label simplification, DLP rollout, SharePoint oversharing cleanup, and Microsoft 365 Copilot readiness engagement.

```powershell
.\Invoke-PurviewDiscovery.ps1 -TenantName contoso -AdminUpn admin@contoso.com
```

Output goes to a timestamped folder on the machine that runs the script. Output is never committed, uploaded, or sent anywhere.

## Non-negotiable rules

1. **Read-only, always.** No script in this repo may change tenant state. Tenant cmdlets are limited to the verbs `Get`, `Export`, `Connect`, `Disconnect`, and `Test`. `Invoke-MgGraphRequest` may only use `-Method GET`. The operator signs in as a Global Administrator, so the code itself has to enforce read-only. A Pester test enforces this (see Testing).
2. **No client data in the repo.** All examples, test fixtures, mocks, and docs use the fictional tenant `contoso` and fictional names only. Never add real tenant names, domains, UPNs, GUIDs from a real tenant, counts, or findings. `Output/` and `Imports/` are gitignored (only `tests/fixtures/**/Imports/`, which holds contoso data, is re-included).
3. **Never use em dashes** (U+2014) in code, comments, docs, generated reports, or console output. Use commas, colons, parentheses, or separate sentences. A Pester test scans the repo for U+2014 and fails on any match.
4. **Windows PowerShell 5.1** is the target runtime. The SharePoint Online module is most reliable there. Do not use PowerShell 7-only syntax (no `??`, no `?.`, no ternary, no `ForEach-Object -Parallel`, no `&&` or `||` chaining).
5. **One failure never stops the run.** Every data point is collected in its own try/catch. Failures are logged as warnings with the cmdlet and error message, recorded in the section status, and the run continues.
6. **Do not guess property names.** Several Purview objects (Get-Label LabelActions and Settings, DLP rule conditions) have nested or JSON-string properties. Write the parser defensively, export the full raw object as JSON alongside any flattened CSV, and mark any property path that has not been verified against a real object with a `# VERIFY:` comment so the operator can confirm on first run.

## Architecture

### One command, separate processes

The orchestrator never imports ExchangeOnlineManagement, Microsoft.Online.SharePoint.PowerShell, and Microsoft.Graph into the same session. Loading them together causes MSAL assembly conflicts, sign-in loops, and hangs. Each collector runs as a child process:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\collectors\<Name>.ps1 -OutputPath <run folder> -TenantName <t> -AdminUpn <upn> [-BrowserAuth]
```

The orchestrator:
- Runs collectors one at a time in this order: Licensing (Graph), Purview (Exchange + IPPS), SharePoint (SPO), then optional collectors.
- Applies a per-collector timeout (default 30 minutes, parameter `-CollectorTimeoutMinutes`). On timeout it kills the child process, marks the section `TimedOut`, and continues.
- Reads each collector's `status\<Name>.json` when it finishes.
- Once all collectors have finished, builds the joined site data (`lib\Join.psm1`), reads the imported SharePoint Advanced Management reports (`lib\Imports.psm1`), runs the findings engine, writes `Findings.xlsx` and `Findings-Client.xlsx` (`lib\Workbook.psm1`), and packages the run.

### Orchestrator parameters

| Parameter | Purpose |
|---|---|
| `-TenantName` (mandatory) | Tenant prefix before `.onmicrosoft.com`. Builds the SPO admin URL `https://<TenantName>-admin.sharepoint.com`. Optional with `-ReportOnly`, where it must match the run folder's tenant. |
| `-AdminUpn` (mandatory) | UPN of the signing-in admin. Passed to every connect call to skip the account picker. Not used with `-ReportOnly`. |
| `-OutputRoot` | Default `<repo>\Output`. The run folder is `<OutputRoot>\<TenantName>_<yyyyMMdd-HHmm>`. |
| `-Section` | Run only the named collectors (`Licensing`, `Purview`, `SharePoint`, `ContentExplorer`, `ActivityExplorer`). Used to rerun a failed section. |
| `-ResumeFolder` | Write into an existing run folder instead of creating a new one. Used with `-Section`. Findings and packaging are rebuilt afterward. |
| `-IncludeOneDrive` | Include OneDrive personal sites in the SharePoint collector. |
| `-IncludeContentExplorer` | Run the optional label item count collector. |
| `-IncludeActivityExplorer` | Run the optional label activity collector (last 30 days). |
| `-BrowserAuth` | Fallback: add `-DisableWAM` to Exchange/IPPS connects and `-UseSystemBrowser $true` to SPO. Default is WAM. |
| `-ReportOnly` | With `-ResumeFolder` (mandatory then): no sign-in, no preflight, no collector. Rebuilds the join, the imported reports, findings, both workbooks, and packaging from the data in the folder. The tenant comes from `status\Run.json` or the folder name; a mismatch with `-TenantName`, or no tenant at all, exits 2. |
| `-InstallMissing` | Install missing modules (CurrentUser scope) during preflight, including the optional ImportExcel. |
| `-Zip` | Zip the run folder after packaging. |
| `-CollectorTimeoutMinutes` | Default 30. |

### Preflight (runs before any sign-in)

Fail fast with a clear message if:
- `$PSVersionTable.PSEdition` is not `Desktop` or the version is not 5.1.
- The script was pasted into the console instead of run as a file (`$PSCommandPath` is empty or `$MyInvocation.MyCommand.Path` is null). Print the exact commands to run it as a file.
- Required modules are missing (install them if `-InstallMissing` is set):
  - `ExchangeOnlineManagement` (3.x)
  - `Microsoft.Online.SharePoint.PowerShell`
  - `Microsoft.Graph.Authentication`, `Microsoft.Graph.Identity.DirectoryManagement`, `Microsoft.Graph.Users`, `Microsoft.Graph.Groups` (sub-modules only, never the full `Microsoft.Graph` bundle)

Optional module: `ImportExcel` (7.x), used only to write `Findings.xlsx`. Preflight reports it as missing and installs it with `-InstallMissing`, but never fails on it. Without it the run writes everything else and warns once with `Install-Module ImportExcel -Scope CurrentUser`.

Also:
- Run `Unblock-File` on every `.ps1` and `.psm1` in the repo.
- Print the roles each section needs and the sign-in prompts to expect (Graph, Exchange, IPPS, SharePoint).
- Record module versions for the run manifest.

### Authentication

- Default is WAM interactive sign-in as the tenant's Global Administrator, always passing `-UserPrincipalName $AdminUpn` (or the equivalent) to skip the account picker.
- Graph: `Connect-MgGraph -Scopes <read-only scopes> -NoWelcome -TenantId <TenantName>.onmicrosoft.com`. Read scopes only: `Organization.Read.All`, `User.Read.All`, `Group.Read.All`, `Directory.Read.All`. Print a note before connecting: if a consent prompt appears, do not check "Consent on behalf of your organization." This avoids leaving a tenant-wide grant in a client tenant.
- Exchange: `Connect-ExchangeOnline -UserPrincipalName $AdminUpn -ShowBanner:$false`.
- IPPS: `Connect-IPPSSession -UserPrincipalName $AdminUpn -ShowBanner:$false`. `Connect-IPPSSession` has no `-Device` parameter, so never use it.
- SPO: `Connect-SPOService -Url https://<TenantName>-admin.sharepoint.com` (add `-UseSystemBrowser $true` only with `-BrowserAuth`).
- Every collector disconnects in a `finally` block.
- If a connect throws or the collector times out, the console message must tell the operator to close all PowerShell windows and sign-in tabs, open a fresh window, and rerun just that section: `-Section <Name> -ResumeFolder <path>`, adding `-BrowserAuth` if WAM keeps failing.

### Collector contract

Every collector script:
- Accepts `-OutputPath`, `-TenantName`, `-AdminUpn`, and `-BrowserAuth`, plus any collector-specific switches.
- Imports `lib\Common.psm1`.
- Writes data files to `<OutputPath>\raw\<Section>\`.
- Writes `<OutputPath>\status\<Section>.json` with: section name, start and end time (UTC ISO 8601), overall result (`Success`, `Partial`, `Failed`, `TimedOut`), and one entry per data point (name, result `Success`, `Failed`, or `NotLicensed`, row count, output file, error message if any).
- Zero rows is not a failure. Every CSV's columns are defined once in `lib\OutputColumns.json` (`Get-OutputColumn`), so a read that returns nothing writes a header-only file and is `Success` with 0 rows. A missing file means the read did not run or failed.
- `NotLicensed`: when `raw\Licensing\Capabilities.csv` says the tenant lacks a capability, `Invoke-DataPoint -Capability <Name>` skips the cmdlet and records `NotLicensed`. When the cmdlet runs and throws an error matching `Test-NotLicensedError` (patterns marked `# VERIFY:`), it is also `NotLicensed`, with the raw error kept. A section whose data points are all `Success` or `NotLicensed` is `Success`.
- Appends to the shared transcript at `<OutputPath>\logs\<Section>.transcript.txt`.

### lib\Common.psm1

Shared helpers, at minimum:
- `Write-Section`, `Write-Step`, `Write-Warn` for consistent console output.
- `Invoke-DataPoint -Name -ScriptBlock -OutFile`: runs the block in try/catch, saves the result as CSV (and JSON when `-Raw` is set), records status, and never throws.
- `Save-Csv` and `Save-Json` (UTF-8, `-NoTypeInformation`, depth 20 for JSON).
- `Get-LabelPathMap`: builds a GUID-to-`Parent/Child` display path map. Sub-label names repeat across parents, so every label reference in any output uses the path plus the GUID, never the display name alone.
- Status file read and write helpers.

## Data to collect

File names are fixed so the findings engine can rely on them.

### Licensing collector (Graph)

| File | Contents |
|---|---|
| `Licenses.csv` | Every subscribed SKU: SkuPartNumber, SkuId, CapabilityStatus, ConsumedUnits, PrepaidUnits enabled, suspended, warning |
| `ServicePlans.csv` | Every service plan in every SKU: SkuPartNumber, ServicePlanName, ServicePlanId, ProvisioningStatus |
| `CopilotUsers.csv` | Users holding any Copilot SKU or service plan (match on SkuPartNumber or ServicePlanName containing `COPILOT`; `# VERIFY:` the match list), with UPN, account enabled, user type, and assignment source (Direct or the group name, from `licenseAssignmentStates.assignedByGroup`) |
| `PurviewSuiteUsers.csv` | Same shape, for users with the `MIP_S_CLP2` service plan enabled. Look up the plan ID from the tenant's SKUs. Do not hardcode it. |
| `EntraP1.csv` | Whether `AAD_PREMIUM` or `AAD_PREMIUM_P2` exists, and the seat counts |
| `DynamicGroupRule.txt` | The ready-to-paste dynamic membership rule using the tenant's MIP_S_CLP2 plan ID, plus a note that dynamic groups need Entra ID P1 for each member. If no P1 exists, state that and suggest a static group. |
| `TenantInfo.csv` | Tenant ID, display name, verified domains, default domain |
| `Capabilities.csv` | One row per capability in `rules\license-map.json` (CopilotDlp, AutoLabeling, TeamsDlp, AuditPremium, SensitivityLabelsBasic, DlpExchangeSpoOdb, EntraP1): Available, UnlockingPlansFound, Skus, LicensedUserCount, PlansInMap, Verified, Description. LIC-003, LIC-004, the dynamic group rule, and the collectors' capability pre-checks read plans through the map. Every map entry starts `verified: false` with a blank source. |
| `LicenseGroups.csv` | Groups that assign licenses |
| `GroupOwners.csv` | Every Microsoft 365 group: GroupId, DisplayName, Visibility, OwnerCount, OwnerUPNs, MemberCount, GuestMemberCount, CreatedDateTime |
| `Guests.csv` | Guest accounts: UPN, display name, mail, enabled, created, HasLicense, AssignedSkus. No last sign-in (that needs `AuditLog.Read.All`, which is not in the scope list). |

Keep the tenant ID: the findings engine and Content Explorer parsing need it, because a label GUID equal to the tenant ID means direct encryption, not a label.

### Purview collector (Exchange Online + IPPS, same child process)

| File | Contents |
|---|---|
| `Labels.csv` | One row per label: Path (Parent/Child), DisplayName, Name, Guid, ImmutableId, ParentId, Priority, ContentType, Disabled, IsParent, HasEncryption, EncryptionType (Template, UserDefined, None), RightsDefinitions (flattened), OfflineAccessDays, ContentExpiration, HeaderText, FooterText, WatermarkText, HasLegacyOwnerEntry |
| `Labels_Full.json` | Full raw `Get-Label` output |
| `LabelPolicies.csv` | Name, Mode, Labels (as paths), ExchangeLocation, ModernGroupLocation, Enabled |
| `LabelPolicySettings.csv` | One row per policy setting key/value. Highlight `mandatory`, `defaultlabelid` (resolved to a path), `requiredowngradejustification`, `outlookdefaultlabel`, `teamworkdefaultlabelid`, `siteandgroupdefaultlabelid`, `disablemandatoryinoutlook` |
| `DlpPolicies.csv` | Name, Mode, Enabled, Workload, every location property, CreatedBy, WhenCreated |
| `DlpRules.csv` | ParentPolicyName, Name, Disabled, Priority, SITs referenced (names and min/max counts), AccessScope, BlockAccess, BlockAccessScope, NotifyUser, NotifyPolicyTipCustomText, GenerateIncidentReport, IncidentReportContent, ReportSeverityLevel, overrides allowed |
| `DlpRules_Full.json` | Full raw rule output |
| `DlpRules_LabelCheck.csv` | Rule, policy, ReferencesLabels (bool), referenced label paths. Detect by searching the serialized rule for every label GUID and ImmutableId. |
| `AutoLabelPolicies.csv` / `AutoLabelRules.csv` | Name, Mode, label applied (path), locations, conditions |
| `CustomSITs.csv` | `Get-DlpSensitiveInformationType` where Publisher is not Microsoft Corporation |
| `RetentionPolicies.csv` / `RetentionRules.csv` | Name, Enabled, Mode, locations, duration, action |
| `AuditConfig.csv` | `Get-AdminAuditLogConfig` UnifiedAuditLogIngestionEnabled |
| `IRMConfig.csv` | `Get-IRMConfiguration`: AzureRMSLicensingEnabled, SimplifiedClientAccessEnabled, DecryptAttachmentsForEncryptOnly |
| `PolicyConfig.csv` | `Get-PolicyConfig`: EnableLabelCoauth, EnableSpoAipMigration (`# VERIFY:` property names) |
| `MailEnabledSecurityGroups.csv` | `Get-DistributionGroup -RecipientTypeDetails MailUniversalSecurityGroup`: Name, PrimarySmtpAddress, HiddenFromAddressListsEnabled, MemberJoinRestriction, ManagedBy, member count. These are the candidate Highly Confidential encryption groups. |

`Get-LabelPolicy` can return other policy types. `LabelPolicies.csv` and `LabelPolicySettings.csv` keep only sensitivity label policies (`Test-LabelPolicyObject`, `# VERIFY:` the Type value), and the names of any others are reported in the data point detail, never mixed in.

`HasLegacyOwnerEntry` is true when the encryption rights include an `IPC_USER_ID_OWNER` custom entry. That entry greys out the "add users or groups" options in the portal.

### SharePoint collector (SPO)

| File | Contents |
|---|---|
| `SPOTenant.csv` | Flattened key settings: SharingCapability, OneDriveSharingCapability, DefaultSharingLinkType, DefaultLinkPermission, RequireAnonymousLinksExpireInDays, FileAnonymousLinkType, FolderAnonymousLinkType, ExternalUserExpirationRequired, ExternalUserExpireInDays, PreventExternalUsersFromResharing, ShowEveryoneClaim, ShowEveryoneExceptExternalUsersClaim, ShowAllUsersClaim, ConditionalAccessPolicy, EnableAIPIntegration, EnableSensitivityLabelforPDF, SharingDomainRestrictionMode, EmailAttestationRequired |
| `SPOTenant_Full.json` | Full raw `Get-SPOTenant` output |
| `SPOSites.csv` | `Get-SPOSite -Limit All -Detailed` (add personal sites with `-IncludeOneDrive`): Url, Title, Template, Owner, IsTeamsConnected, GroupId, SharingCapability, SensitivityLabel (resolved to a path where possible), StorageUsageCurrent, LastContentModifiedDate, LockState, ConditionalAccessPolicy, plus Restricted Content Discovery and Restricted Access Control state where the property exists (`# VERIFY:` property names) |
| `SPOSites_Summary.csv` | Counts by template, by sharing capability, sites with no label, ownerless sites, sites with no content change in 180 or more days |

### Joined data (after the collectors)

`lib\Join.psm1` writes `raw\Joined\Sites.csv` and `status\Joined.json`: every SharePoint site joined with its Microsoft 365 group from `GroupOwners.csv`, plus `IsSystemSite` (from `rules\system-sites.json`, templates and URL patterns SharePoint manages itself), `EffectiveOwner`, `NoEffectiveOwner`, `IsGroupSite`, `GroupVisibility`, `GroupOwnerCount`, and `GroupGuestCount`. The site rules (SPO-009 to SPO-015) read this file, and system sites are left out of the ownerless, stale, label, and sharing rules. The join reruns with findings on every invocation.

### Imported reports (after the join)

The SharePoint Advanced Management data access governance reports have no read-only cmdlet. The operator downloads them as CSV into `<run folder>\Imports\SharePointAdvancedManagement\` (ManualSteps.md says how), and `lib\Imports.psm1` reads them on every invocation, including `-ReportOnly`:

- Each file is classified by its file name (`fileKeywords` in `rules\imports-map.json`), and its columns are mapped to fixed names through header aliases in the same file (`# VERIFY:` the real file names and headers). Lines above the header row and rows with no site URL are skipped.
- Output, in `raw\Imports\`: `ReportFiles.csv` (every file, the report it was read as, the columns used and not used, and a note for an unrecognized or unreadable file), and one file per imported report: `AnyoneLinks.csv`, `OrganizationLinks.csv`, `ExternalLinks.csv`, `SitePermissions.csv`, and `EveryoneGrants.csv` (from the EEEU report and the Everyone columns of the site permissions report). Status in `status\Imports.json`.
- A report file exists only when that report was imported, so a missing file means Not checked and an empty one means passed. Earlier output is removed first.
- A report whose sites are all outside `<TenantName>.sharepoint.*` fails its data point (another tenant's report is never mixed in); a few outside sites (multi-geo) only warn. A report that cannot be read fails its own data point and names the file.

### Optional collectors (opt-in, mark as experimental in docs)

- **ContentExplorer** (`-IncludeContentExplorer`, IPPS session): label item counts by workload through `Export-ContentExplorerData -TagType Sensitivity`. Fetch counts with the smallest page size the cmdlet allows instead of paging every item. Output `LabelItemCounts.csv` (label path or raw GUID, workload, count, IsExternalLabel, IsDirectEncryption). An unresolvable GUID is an external organization's label. A GUID equal to the tenant ID is direct encryption. `# VERIFY:` paging and count behavior and the role required (Content Explorer List Viewer).
- **ActivityExplorer** (`-IncludeActivityExplorer`, IPPS session): `Export-ActivityExplorerData` for label applied, changed, and removed events over the last 30 days. Output `LabelActivity.csv` (label path, activity, user, workload, timestamp). `# VERIFY:` filter syntax and paging.

## Findings engine

`lib\Findings.psm1` loads `rules\findings.json` and evaluates each rule against the raw files. Rules are data, not code, so new rules can be added without touching collectors.

Rule schema (plain language, so the workbook reads well for a non-specialist):

```json
{
  "id": "SPO-001",
  "title": "Labels not integrated with SharePoint",
  "severity": "High",
  "area": "SharePoint",
  "effort": "Quick",
  "source": "SharePoint/SPOTenant.csv",
  "check": "EnableAIPIntegration -eq $false",
  "evidence": ["EnableAIPIntegration"],
  "found": "EnableAIPIntegration is false.",
  "pass": "Sensitivity labels are integrated with SharePoint.",
  "impact": "SharePoint, search, DLP, eDiscovery, and Copilot cannot read inside encrypted files.",
  "fix": "Turn on label integration once the label menu is clean.",
  "command": "Set-SPOTenant -EnableAIPIntegration $true",
  "phase": "Taxonomy step 7"
}
```

- No rule text names another rule ID, because the client workbook shows none.
- Sources are `<Section>/<File>.csv` under `raw\`, where the section is a collector, `Joined`, or `Imports`.
- `title`: 8 words or fewer. `impact` and `fix`: one sentence of 25 words or fewer each, no cmdlets. Tests enforce these limits.
- `area`: Licensing, Audit, Labels, DLP, SharePoint, Retention, Identity. `effort`: Quick, Moderate, Project.
- `found` (`{count}` and `{s}` placeholders) and `pass` are the text shown when the rule fires and when it passes.
- `command`: the change cmdlet, shown as advice in its own column. The engine never runs it.
- `capability`: optional. When the tenant lacks it (Capabilities.csv), the rule is Not licensed instead of evaluated.
- `match` (`any` or `none`), `item` (the column naming each evidence item), `optionalColumns`, and `function` with `parameters` for named checks. `phase` is optional.

Evaluate checks with a small, safe evaluator, never `Invoke-Expression` on arbitrary strings. Simple checks use a fixed grammar (`-eq`, `-ne`, `-gt`, `-lt`, `-like`, joined with `-and` / `-or`) compared in code. Complex checks are named PowerShell functions in `lib\Checks.ps1`, called only through a literal dispatch switch.

Evidence: at most 10 items inline, then "plus N more (see Evidence sheet)". Every item is written to `findings\<RuleId>.csv` and the workbook's Evidence sheet.

Initial rules (Severity: High, Medium, Low, Info):

| ID | Condition | Severity |
|---|---|---|
| LIC-001 | No Entra ID P1 or P2: dynamic licensed-user group not possible | Medium |
| LIC-002 | Copilot assigned directly to one or more users instead of by group | Medium |
| LIC-003 | Copilot users who lack Purview Suite (outside Copilot DLP and auto-labeling scope) | High |
| LIC-004 | Purview Suite seats purchased vs assigned mismatch | Info |
| AUD-001 | Unified audit log ingestion disabled | High |
| LBL-001 | More than 4 labels published, or any sub-labels published | Info |
| LBL-002 | Encrypted labels using user-defined permissions (auto-labeling cannot apply them) | Medium |
| LBL-003 | Label with a legacy IPC_USER_ID_OWNER entry | Low |
| LBL-004 | Default label is a sub-label (note that renaming keeps the ID, so items and defaults follow) | Info |
| LBL-005 | No downgrade justification | Low |
| LBL-006 | No auto-labeling policies | Info |
| LBL-007 | Highly Confidential tier encrypted to individuals instead of a mail-enabled security group | Medium |
| DLP-001 | No DLP policies | High |
| DLP-002 | DLP policy or rule in test mode with no review owner (flag only test mode; owner is a manual check) | Medium |
| DLP-003 | No rule blocks (all rules notify or report only) | High |
| DLP-004 | Incident reports include original content or matched items | High |
| DLP-005 | Teams not covered by any DLP policy | Medium |
| DLP-006 | No enabled DLP policy covers the Copilot location | Medium |
| DLP-007 | DLP rules reference labels (label changes will require rule edits) | Info |
| DLP-008 | Copilot DLP exists but only in test mode, or only as a Microsoft default policy (`# VERIFY:` modes and default naming) | Medium |
| DLP-009 | Disabled rules inside enabled DLP policies | Medium |
| DLP-010 | No enabled DLP rule covers U.S. SSN | High |
| DLP-011 | No enabled DLP rule covers credentials | High |
| DLP-012 | No enabled DLP rule covers financial data | Medium |
| LBL-008 | Highly Confidential encrypted to the whole organization | Medium |
| LBL-009 | Labels use owner-only encryption or watermarks | Low |
| LBL-010 | No label policy sets mandatory labeling or a default label | Info |
| LBL-011 | Co-authoring for encrypted files is off (`EnableLabelCoauth`) | Low |
| RET-001 | No enabled retention policies | Medium |
| RET-002 | No retention policy covers Copilot interactions (Teams chats location) | Low |
| IRM-001 | Azure RMS licensing is off | High |
| ID-001 | A guest holds a Copilot license | High |
| SAM-001 | Imported reports: sites with content shared with Everyone or Everyone except external users | High |
| SAM-002 | Imported reports: sites with Anyone links | High |
| SAM-003 | Imported reports: sites with People in your organization links | Medium |
| SPO-001 | EnableAIPIntegration false | High |
| SPO-002 | Tenant sharing allows Anyone links | High |
| SPO-003 | Default link type is Anyone or Organization-wide, or default permission is Edit | High |
| SPO-004 | Anyone links never expire or expire after more than 30 days | Medium |
| SPO-005 | Guest access never expires | Medium |
| SPO-006 | Guests can reshare | Medium |
| SPO-007 | "Everyone except external users" visible in the people picker | High |
| SPO-008 | Unmanaged devices have full access | Medium |
| SPO-009 | No non-system sites have sensitivity labels | Info |
| SPO-010 | Sites with external sharing and names matching sensitive keywords (HR, Finance, Exec, Legal, Contract, Payroll, Budget; keyword list in the rules file) | High |
| SPO-011 | Non-system sites with no effective owner, or whose group has 0 owners | Medium |
| SPO-012 | Non-system sites with no content change in 180 or more days | Low |
| SPO-013 | Non-system sites that allow Anyone sharing | High |
| SPO-014 | Group sites whose group is Public | Medium |
| SPO-015 | Group sites with guest members | Info |

Outputs:
- `Findings.xlsx` (optional, ImportExcel): the remediation tracker. Sheets Summary, Findings (one row per issue with severity fill, area, effort, found, impact, fix, command, and Owner, Status, Notes columns; Status is a list: Open, In progress, Done, Accepted risk), Evidence, Passed, and Not checked. Written with EPPlus cell values only (never formulas, no COM), so tenant text starting with `=` stays text.
- `Findings-Client.xlsx` (optional, ImportExcel): the copy for the client's IT contact. A short Cover sheet (tenant, date, read-only method, a confidentiality note, how to use the sheets, counts, status legend) in place of Summary, no Command or Rule ID columns, the Evidence sheet keyed by the issue number on the Findings sheet, and Not checked reasons in plain words with no file paths or rerun commands.
- `Findings.md`: a short read (counts, top issues, other issues, not checked).
- `Findings.csv`: every field of every rule. `findings\<RuleId>.csv`: every evidence item.
- Rule results: Fired, NotFired, NotLicensed (shown as Not licensed), NotEvaluated, Error (both shown as Not checked). Text never says a check "failed".

## Packaging

After findings:
- `Summary.md` and `Summary.csv`: tenant, run time, operator UPN, section results, key counts (labels, label policies, DLP policies and rules, sites, Copilot users, Purview Suite users), finding counts by severity, plus Not licensed, Not checked, and Passed.
- `ManualSteps.md`, copied from `templates\` with the tenant name filled in. It lists the portal-only items and where to save each export, in `<run folder>\Imports\`:
  - Content explorer label counts and export (if the optional collector was not run)
  - Activity explorer label activity (if the optional collector was not run)
  - SharePoint Advanced Management data access governance reports (site permissions, sharing links, oversharing baseline). Saved CSVs are read into `raw\Imports\` by the next run or `-ReportOnly`.
  - DSPM for AI oversharing assessment
  - Screenshots of the Global label policy settings page and each DLP policy summary
  - Rights Management super user feature status (requires the AIPService module, out of scope for v1)
- `RunManifest.json`: tool version (from `VERSION` file), run ID, UTC start and end, operator UPN, machine name, PowerShell version, module versions, parameters used, and section results.
- `Hashes.csv`: SHA-256 of every file in the run folder except Hashes.csv itself, so the folder can serve as timestamped evidence.
- Optional zip with `-Zip`.

Final run folder layout:

```
<TenantName>_<yyyyMMdd-HHmm>\
  Summary.md  Summary.csv  Findings.xlsx  Findings-Client.xlsx  Findings.md  Findings.csv  ManualSteps.md
  RunManifest.json  Hashes.csv
  findings\<RuleId>.csv
  raw\Licensing\  raw\Purview\  raw\SharePoint\  raw\Joined\  raw\Imports\  raw\ContentExplorer\  raw\ActivityExplorer\
  status\  logs\  Imports\
```

## Repository layout

```
purview-copilot-discovery/
  Invoke-PurviewDiscovery.ps1
  VERSION
  collectors/   Licensing.ps1  Purview.ps1  SharePoint.ps1  ContentExplorer.ps1  ActivityExplorer.ps1
  lib/          Common.psm1  Findings.psm1  Checks.ps1  Preflight.ps1  Package.ps1
                Licensing.psm1  Purview.psm1  SharePoint.psm1  Explorer.psm1
                Join.psm1  Imports.psm1  Workbook.psm1  OutputColumns.json
  rules/        findings.json  license-map.json  system-sites.json  imports-map.json
  templates/    ManualSteps.md  Findings.md.template  Summary.md.template
  tests/        ReadOnly.Tests.ps1  NoEmDash.Tests.ps1  Findings.Tests.ps1  Common.Tests.ps1
                Columns.Tests.ps1  Join.Tests.ps1  Imports.Tests.ps1  Workbook.Tests.ps1  (and one per collector)
  tests/fixtures/contoso/   (fictional sample raw files for findings tests)
  docs/         Roles.md  Troubleshooting.md  Output.md  AddingRules.md
  .gitignore    README.md  LICENSE  CHANGELOG.md  CLAUDE.md
```

`.gitignore` must include `Output/`, `**/Imports/`, `*.transcript.txt`, `*.zip`, and `*.log`, with only `!tests/fixtures/**/Imports/` re-included.

## Testing

Pester 5, runnable with no tenant connection:
- **ReadOnly.Tests.ps1:** parse every `.ps1` and `.psm1` with the PowerShell AST. Fail if any command uses a verb outside the allowlist, unless it is a local-only cmdlet on an explicit allowlist (`New-Item`, `Out-File`, `Export-Csv`, `Add-Content`, `Set-Content` for files under the run folder, `Start-Process`, `Start-Transcript`, `Stop-Transcript`, `New-Object`, `Compress-Archive`, `Get-FileHash`, `Unblock-File`, `Install-Module`, `Import-Module`, `Set-ExecutionPolicy -Scope Process`, `Write-*`, `ConvertTo-*`, `ConvertFrom-*`, `Select-*`, `Sort-*`, `Group-*`, `Measure-*`, `Where-*`, `ForEach-*`). Also fail on any `Invoke-MgGraphRequest` without `-Method GET` and on any `Invoke-Expression`. Keep the allowlist in `tests\allowlist.json` with a comment for each entry.
- **NoEmDash.Tests.ps1:** fail if any tracked file contains U+2014.
- **Findings.Tests.ps1:** run every rule against `tests\fixtures\contoso\` and the `remediated`, `unconfigured`, and `variant` scenarios in `tests\fixtures\findings\`, and assert the exact set that fires. Every rule needs at least one fixture that triggers it and one that does not. Also enforces the plain-language limits.
- **Workbook.Tests.ps1:** sheets, columns, formatting, formula injection, and the client copy (no commands or rule IDs anywhere). The file tests are skipped when ImportExcel is not installed.
- **Imports.Tests.ps1:** the committed `raw\Imports\` fixtures must match what the parser builds from the report files in `tests\fixtures\imports\`, plus classification, header mapping, unreadable and foreign-tenant reports, and stale output.
- **Common.Tests.ps1:** unit tests for helpers, including `Get-LabelPathMap` with duplicate sub-label names under different parents.

Also run PSScriptAnalyzer with default rules, and fix every warning or justify the suppression inline.

## Docs

- `README.md`: what it does, what it never does (no changes, no data leaves the machine), requirements, quick start, parameters, output, how to rerun a section, roles, and a data handling note (the run folder contains client data, so store it per the engagement's retention rules and delete it at close-out).
- `docs\Troubleshooting.md`: the known issues with their fixes:
  - Pasting the script prompts for TenantName. Run it as a file.
  - A Connect-IPPSSession hang or sign-in loop. Close all windows and sign-in tabs, open a fresh window, rerun the section, add `-BrowserAuth` if needed.
  - `-Device` is not supported on Connect-IPPSSession.
  - The SPO module under PowerShell 7.
  - The Graph consent prompt.
  - Execution policy and `Unblock-File`.
- `docs\Roles.md`: what each section needs. GA covers everything. Least-privilege equivalents: Global Reader, Compliance Administrator or a Purview reader role, SharePoint Administrator, and Content Explorer List Viewer for the optional collector.
- `docs\AddingRules.md`: rule schema and how to add a fixture and test.

## Working style for Claude Code

- Build in the phases in BUILD-PROMPT.md. Stop at the end of each phase, summarize what was built, and run the tests before moving on.
- Do not invent cmdlet parameters. If unsure a parameter exists, check the module's documentation or use `Get-Command -Syntax` reasoning, and mark it `# VERIFY:` if it is still uncertain.
- Comment-based help on every script and exported function.
- Keep output wording plain and neutral, with no em dashes.
