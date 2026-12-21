# Output

Every run writes one folder on the machine that runs it: `<OutputRoot>\<TenantName>_<yyyyMMdd-HHmm>\`, by default under `Output\` in the repo. Nothing is uploaded or sent anywhere.

> The run folder contains client tenant data: user names, group names, site URLs, label names, and policy settings. Store it according to the engagement's retention rules and delete it at close-out. `Output/`, `Imports/`, transcripts, and zips are gitignored, so they are never committed to this repo.

## Layout

```
contoso_20260101-0900\
  Summary.md  Summary.csv  Findings.xlsx  Findings-Client.xlsx  Findings.md  Findings.csv  ManualSteps.md
  RunManifest.json  Hashes.csv
  findings\<RuleId>.csv
  raw\Licensing\  raw\Purview\  raw\SharePoint\  raw\Joined\  raw\Imports\  raw\ContentExplorer\  raw\ActivityExplorer\
  status\  logs\  Imports\
```

Read in this order: `Summary.md`, then `Findings.xlsx` (or `Findings.md` for a short read), then `ManualSteps.md`. The `raw\` files are the evidence behind all of them.

To rebuild the join, the imported reports, the findings, the workbooks, and packaging with no sign-in (after a rules change, after saving a report in `Imports\`, or to add the workbooks once ImportExcel is installed):

```powershell
.\Invoke-PurviewDiscovery.ps1 -ReportOnly -ResumeFolder .\Output\contoso_20260101-0900
```

## Conventions in every file

- **Label references** are always `Path (guid)`, for example `Confidential/All Employees (7e57c0de-1abe-4000-8000-000000000004)`, because sub-label names repeat under different parents. A reference that cannot be resolved is written as `Unresolved label (guid)`, `Ambiguous label name (name)`, or `Unknown label (name)`. Nothing is guessed.
- **Raw JSON next to each CSV.** Every CSV built from a cmdlet has a `<Name>_Full.json` with the full objects the cmdlet returned. If a column is empty that should not be, the value is in the JSON. That usually means a property name marked `# VERIFY:` in the code is different on the module version in use.
- **CSV files** are UTF-8 with a header row, even when empty, so a file with no rows still means "collected, nothing found". The columns of every file are defined once, in `lib\OutputColumns.json`. A data point that failed or was not licensed writes no file at all, and its status entry says why, so a missing file never reads as "nothing found".
- **Times** are UTC, ISO 8601 (`2026-12-01T09:00:00Z`).
- **Booleans** are `True` or `False`. An empty cell means the value was not available, not `False`.

## Top-level files

| File | Contents |
|---|---|
| `Summary.md`, `Summary.csv` | Tenant, run times, operator, machine, the result of every section (merged across reruns, with the names of failed data points), key counts (labels, label policies, DLP policies, DLP rules, sites, Copilot users, Purview Suite users), finding counts by severity, and the exact rerun command for any section that did not succeed. `Summary.csv` has the same content as rows of Category, Name, Value, Detail. |
| `Findings.xlsx` | The remediation tracker, written when the ImportExcel module is installed (no Excel, no COM). Sheets: **Summary** (tenant, date, version, issues by severity and by area, status legend), **Findings** (issues only, sorted by severity, then area, then rule ID: #, Severity, Area, Finding, What we found, Why it matters, Fix, Effort, Owner, Status, Notes, Command, Rule ID; Status is a dropdown of Open, In progress, Done, Accepted risk), **Evidence** (Rule ID, Finding, Item, Detail: every item, with no cap), **Passed** (Rule ID, Area, Check, Result), and **Not checked** (Rule ID, Area, Check, Status, Reason). Header rows are frozen and filtered, severity cells are colored, and every sheet prints landscape, one page wide. Every cell is plain text: tenant text that starts with `=` never becomes a formula. Without ImportExcel the run warns once, with the install command, and writes everything else. |
| `Findings-Client.xlsx` | The copy to hand to the client's IT contact, written with Findings.xlsx. A short **Cover** sheet in place of Summary (tenant, date, a read-only note, a confidentiality note, what each sheet is for, issue counts, status legend), then **Findings**, **Evidence**, **Passed**, and **Not checked** with no Command or Rule ID columns. Evidence rows carry the issue number (#) from the Findings sheet, and Not checked reasons are plain words with no file paths or rerun commands. Same formatting and Status dropdown as Findings.xlsx. |
| `Findings.md` | A short read: one count line, the High issues with what we found and the fix, a table of the other issues, and the checks that did not run. No commands and no evidence lists: those are in Findings.xlsx and Findings.csv. |
| `Findings.csv` | Every field of every rule, one row per rule: Id, Severity, Area, Status, DisplayStatus, Title, Found, Effort, Source, EvidenceCount, Evidence (the first 10 items, then `plus N more (see Evidence sheet)`), Detail, Impact, Fix, Command, Capability, Phase. |
| `findings\<RuleId>.csv` | The full evidence of each issue: RuleId, Finding, Item, Detail. Only issues get a file; a file for a rule that no longer fires is removed when the findings are rebuilt. |
| `ManualSteps.md` | The portal-only items, with the tenant name filled in and the `Imports\` subfolder to save each one in. See [Manual steps](#manual-steps-and-imports). |
| `RunManifest.json` | Tool version (from `VERSION`), run ID, UTC start and end, operator UPN, machine name, PowerShell edition and version, module versions, the parameters of every invocation, section results, and findings counts. |
| `Hashes.csv` | Path, Bytes, LastWriteTimeUtc, SHA256, and Error for every file in the folder except `Hashes.csv` itself, in ordinal path order. Written after the transcript stops, so it covers every file in its final form. The SHA-256 of `Hashes.csv` is printed to the console. |
| `<run folder>.zip` | With `-Zip` only: the whole folder, written next to it (never inside it). Its SHA-256 is printed. |

### Finding status

| Status | Shown as | Meaning |
|---|---|---|
| `Fired` | Issue | The condition is true in the data. The finding applies. |
| `NotFired` | Pass | The data was there and the condition is false. |
| `NotLicensed` | Not licensed | The tenant has no plan for the feature the rule checks (from `raw\Licensing\Capabilities.csv`), or the cmdlet that reads its data said the feature is not licensed. The detail says which license would unlock it. This is not a failure and needs no rerun. |
| `NotEvaluated` | Not checked | A source file is missing, because its section did not run or its data point failed. The detail names the step and the rerun. This never means "no issue". |
| `Error` | Not checked | The rule is invalid, or reads a column the file does not have. Fix the rule or the collector. |

## raw\Licensing\ (Microsoft Graph)

| File | Contents |
|---|---|
| `Licenses.csv` | One row per subscribed SKU: SkuPartNumber, SkuId, CapabilityStatus, ConsumedUnits, PrepaidEnabled, PrepaidSuspended, PrepaidWarning, PrepaidLockedOut, AppliesTo, ServicePlanCount, IsCopilotSku, HasCopilotPlan, HasPurviewSuitePlan, HasEntraP1Plan, HasEntraP2Plan |
| `ServicePlans.csv` | One row per service plan in every SKU: SkuPartNumber, SkuId, ServicePlanName, ServicePlanId, ProvisioningStatus, AppliesTo, IsCopilotPlan, IsPurviewSuitePlan |
| `CopilotUsers.csv` | Users with a Copilot SKU or an enabled Copilot service plan: UserPrincipalName, DisplayName, UserId, AccountEnabled, UserType, MatchedSkus, MatchedPlans, AssignmentSource (`Direct`, `Group: <name>`, or both), AssignedDirect, AssignedByGroups, AssignmentStates, HasPurviewSuite |
| `PurviewSuiteUsers.csv` | Users with the MIP_S_CLP2 service plan enabled, same columns without HasPurviewSuite. The plan ID is read from the tenant's SKUs, never hardcoded. |
| `EntraP1.csv` | Plan, Present, Skus, EnabledSeats, ConsumedSeats, for Entra ID P1 and P2 |
| `DynamicGroupRule.txt` | A ready-to-paste dynamic membership rule for users with MIP_S_CLP2 enabled, using the tenant's plan ID, with a note that every member needs Entra ID P1. If the tenant has no P1, it says so and suggests a static group. |
| `TenantInfo.csv` | TenantId, DisplayName, DefaultDomain, InitialDomain, VerifiedDomains. The tenant ID is used to tell direct encryption apart from labels. |
| `LicenseGroups.csv` | Groups that assign Copilot or Purview Suite licenses: GroupId, DisplayName, Mail, SecurityEnabled, GroupTypes, MembershipRule, Error |
| `Capabilities.csv` | One row per capability in `rules\license-map.json`: Capability, Available, UnlockingPlansFound, Skus, LicensedUserCount, PlansInMap, Verified, Description. A capability is available when a SKU with enabled or warning seats includes one of its service plans. Data points and rules that need a capability the tenant lacks report Not licensed without calling the cmdlet. |
| `GroupOwners.csv` | One row per Microsoft 365 (Unified) group: GroupId, DisplayName, Visibility, OwnerCount, OwnerUPNs, MemberCount, GuestMemberCount, CreatedDateTime, Error. Feeds the join step, so a group-connected site whose owners are in Entra is not reported as ownerless. |
| `Guests.csv` | Guest accounts: UserPrincipalName, DisplayName, Mail, AccountEnabled, CreatedDateTime, HasLicense, AssignedSkus. Last sign-in is not collected, because it needs the AuditLog.Read.All scope. |
| `Organization_Full.json`, `SubscribedSkus_Full.json`, `LicenseHolders_Full.json` | Raw Graph responses |

## raw\Purview\ (Exchange Online and IPPS)

Every CSV below has a matching `_Full.json`, except `LabelPolicySettings.csv` and `DlpRules_LabelCheck.csv`, which are built from other files.

| File | Contents |
|---|---|
| `Labels.csv` | One row per label: Path, DisplayName, Name, Guid, ImmutableId, ParentId, ParentPath, Priority, ContentType, Disabled, IsParent, IsSubLabel, HasEncryption, EncryptionType (`Template`, `UserDefined`, `None`), RemovesProtection, RightsDefinitions, RightsIdentities, OfflineAccessDays, ContentExpiration, TemplateId, HeaderText, FooterText, WatermarkText, HasLegacyOwnerEntry, LabelActionTypes, Reference |
| `LabelPolicies.csv` | Name, Guid, Mode, Enabled, Priority, LabelCount, Labels (as references), ExchangeLocation, ExchangeLocationException, ModernGroupLocation, ModernGroupLocationException |
| `LabelPolicySettings.csv` | One row per policy setting: Policy, Key, Value, ResolvedLabel (for label ID settings), Present, IsHighlighted. Highlighted keys are always listed, with Present `False` when the policy does not set them: `mandatory`, `defaultlabelid`, `requiredowngradejustification`, `outlookdefaultlabel`, `teamworkdefaultlabelid`, `siteandgroupdefaultlabelid`, `disablemandatoryinoutlook`. |
| `DlpPolicies.csv` | Name, Guid, Mode, Enabled, Workload, Priority, AppliesToCopilot, CreatedBy, WhenCreated, LastModifiedBy, Locations, and one column per location property |
| `DlpRules.csv` | ParentPolicyName, Name, Guid, Disabled, Priority, SensitiveInformationTypes (names with min and max counts), SensitiveTypeCount, UsesAdvancedRule, AccessScope, BlockAccess, BlockAccessScope, RestrictAccess, NotifyUser, NotifyPolicyTipCustomText, GenerateIncidentReport, IncidentReportContent, ReportSeverityLevel, GenerateAlert, NotifyAllowOverride, OverridesAllowed |
| `DlpRules_LabelCheck.csv` | ParentPolicyName, Rule, ReferencesLabels, ReferencedLabelCount, ReferencedLabels. Found by searching each serialized rule for every label Guid and ImmutableId, so a rule that names a label anywhere is caught. |
| `AutoLabelPolicies.csv` | Name, Guid, Mode, Enabled, Workload, Priority, LabelApplied, and the location columns |
| `AutoLabelRules.csv` | ParentPolicyName, Name, Guid, Disabled, Priority, Workload, SensitiveInformationTypes, SensitiveTypeCount, UsesAdvancedRule, OtherConditions |
| `CustomSITs.csv` | Sensitive information types not published by Microsoft Corporation: Name, Id, Publisher, Type, RecommendedConfidence, RulePackId, Description |
| `RetentionPolicies.csv` | Name, Guid, Enabled, Mode, Workload, DistributionStatus, and the location columns |
| `RetentionRules.csv` | Policy, Name, Guid, Mode, Disabled, Workload, RetentionDuration, RetentionDurationDisplayHint, RetentionComplianceAction, ExpirationDateOption, ApplyComplianceTag, PublishComplianceTag |
| `AuditConfig.csv` | UnifiedAuditLogIngestionEnabled, AdminAuditLogEnabled, Source. Read from the Exchange Online session, before the IPPS sign-in, because the IPPS copy of the cmdlet may not report ingestion correctly (marked `# VERIFY:`). |
| `IRMConfig.csv` | AzureRMSLicensingEnabled, SimplifiedClientAccessEnabled, DecryptAttachmentsForEncryptOnly, InternalLicensingEnabled |
| `MailEnabledSecurityGroups.csv` | Candidate encryption groups for the top tier: Name, DisplayName, PrimarySmtpAddress, ExternalDirectoryObjectId, HiddenFromAddressListsEnabled, MemberJoinRestriction, ManagedBy, MemberCount, MemberCountError |
| `PolicyConfig.csv` | From `Get-PolicyConfig`: EnableLabelCoauth, EnableSpoAipMigration, MissingProperties (marked `# VERIFY:`) |

`LabelPolicies.csv` keeps only label policies. If `Get-LabelPolicy` returns objects of another type, they are left out and named in a console warning.

`HasLegacyOwnerEntry` is `True` when a label's rights include an `IPC_USER_ID_OWNER` custom entry. That entry greys out the "add users or groups" options for the label in the portal.

## raw\SharePoint\ (SharePoint Online)

| File | Contents |
|---|---|
| `SPOTenant.csv` | One row of tenant sharing and label settings (SharingCapability, DefaultSharingLinkType, RequireAnonymousLinksExpireInDays, ShowEveryoneExceptExternalUsersClaim, EnableAIPIntegration, and the rest). A property the installed module does not return is named in `MissingProperties` instead of failing. |
| `SPOTenant_Full.json` | Raw `Get-SPOTenant` output |
| `SPOSites.csv` | One row per site: Url, Title, Template, IsPersonalSite, Owner, IsOwnerless, IsTeamsConnected, IsTeamsChannelConnected, GroupId, SharingCapability, AllowsExternalSharing, SensitivityLabel, SensitivityLabelPath, HasSensitivityLabel, StorageUsageCurrent, LastContentModifiedDate, DaysSinceContentModified, IsStale (180 or more days), LockState, ConditionalAccessPolicy, RestrictContentOrgWideSearch, RestrictedAccessControl, RestrictedAccessControlGroups |
| `SPOSites_Full.json` | Raw `Get-SPOSite -Limit All -Detailed` output |
| `SPOSites_Summary.csv` | Category, Name, Count: the reference date, totals (sites, personal sites, Teams-connected, external sharing allowed, no label, ownerless, stale, Restricted Content Discovery, Restricted Access Control), then counts by template and by sharing capability |

OneDrive personal sites are included only with `-IncludeOneDrive`.

`IsOwnerless` here means only that the site's Owner field is empty. Group-connected sites often have no site owner because their owners are the Microsoft 365 group's owners: use `raw\Joined\Sites.csv` for ownership. Site labels resolve to paths only when `raw\Purview\Labels_Full.json` exists in the same folder, so run Purview first (the default order does).

## raw\Joined\ (join step, no sign-in)

Built by the orchestrator after the collectors, from files already in the folder. `status\Joined.json` records the result.

| File | Contents |
|---|---|
| `Sites.csv` | Every column of `SPOSites.csv`, plus IsGroupSite, GroupFound, GroupVisibility, GroupOwnerCount, GroupOwnerUPNs, GroupMemberCount, GroupGuestCount (from `raw\Licensing\GroupOwners.csv`), IsSystemSite (the template is in `rules\system-sites.json`, such as the search center, app catalog, and Teams channel sites), EffectiveOwner (the site owner when it is a person, else the group owners), and NoEffectiveOwner. NoEffectiveOwner is `True` only for a non-system site with no effective owner, or a group site whose group has 0 owners. |

Without `GroupOwners.csv` the group columns are blank and the console says to rerun Licensing. Without `SPOSites.csv` the join fails and the SharePoint site rules report Not checked.

## raw\Imports\ (imported reports, no sign-in)

Read by the orchestrator on every invocation, including `-ReportOnly`, from the CSV reports saved in `Imports\SharePointAdvancedManagement\` (see ManualSteps.md). Each file is matched to a report by its file name, and its columns are mapped to the fixed names below through `rules\imports-map.json`. `status\Imports.json` records the result.

| File | Contents |
|---|---|
| `ReportFiles.csv` | Every file in the Imports folder: File, Report (the report it was read as, `Unrecognized` for a file name that names no report, `Unsupported` for a file that is not CSV), Rows, MatchedColumns (field = report column), UnmatchedColumns, Note. Always written. |
| `AnyoneLinks.csv`, `OrganizationLinks.csv`, `ExternalLinks.csv` | One row per site in the Anyone, People in your organization, and Specific people (shared externally) sharing link reports: SiteUrl, SiteName, SiteTemplate, PrimaryAdmin, SiteLabel, LinkCount, HasLinks, SourceFile. HasLinks is `True` unless the report gives a count of 0. |
| `SitePermissions.csv` | One row per site in the site permissions (oversharing baseline) report: the site columns, UserCount, GuestCount, EveryoneExceptExternalCount, EveryoneCount, UniquePermissionCount, HasEveryoneGrant, SourceFile. |
| `EveryoneGrants.csv` | One row per site from the Everyone except external users report and the Everyone columns of the site permissions report: the site columns, EveryoneExceptExternalCount, EveryoneCount, HasEveryoneGrant, Report (which report the row came from), SourceFile. |

A report file is written only when that report was imported, so its rule shows Not checked until then, and passes when the report is imported and lists nothing. Rows with no site URL (totals, notes) are skipped, and when a site is in two files of the same report the newest file wins. A report whose sites are all outside `<TenantName>.sharepoint.com` is refused, so another tenant's report is never mixed in. Earlier `raw\Imports\` files are removed first, so a report taken out of the Imports folder leaves the findings too.

## raw\ContentExplorer\ (optional, experimental)

| File | Contents |
|---|---|
| `LabelItemCounts.csv` | One row per label name and workload (Exchange, SharePoint, OneDrive, Teams): Label, LabelGuid, TagName, Workload, Count, IsAmbiguousName, IsExternalLabel, IsDirectEncryption, Result (`Success`, `Unparsed`, `Failed`), Error |
| `LabelItemCounts_Full.json` | The summary record of each query. Item records, which hold file names, are not saved. |
| `Labels_Full.json` | `Get-Label` output used to build the tag list |

- Content explorer is queried by label display name. Sub-labels that share a name (for example `All Employees` under two parents) are counted together: `IsAmbiguousName` is `True` and `Label` lists every matching label.
- The tenant ID is also queried. Its rows have `IsDirectEncryption` `True`: items encrypted without a label.
- Other organizations' labels cannot be listed in advance, so they are not in this file. `ManualSteps.md` asks for them from the portal.
- `Result` other than `Success` means that count is missing, not zero.

## raw\ActivityExplorer\ (optional, experimental)

| File | Contents |
|---|---|
| `LabelActivity.csv` | One row per label applied, changed, or removed event in the last 30 days, oldest first: Timestamp, Activity, User, Workload, Label, LabelGuid, OldLabel, OldLabelGuid, IsExternalLabel, IsDirectEncryption |
| `LabelActivity_Summary.csv` | Label, OldLabel, Activity, Workload, Count, Users (distinct), FirstUtc, LastUtc, most frequent first. A `LabelChanged` row whose OldLabel is a higher tier than Label is a downgrade. |
| `LabelActivity_Full.json` | Every record the export returned |
| `Labels_Full.json` | `Get-Label` output used to resolve label GUIDs |

`IsExternalLabel` is `True` when an event's label GUID is neither one of this tenant's labels nor the tenant ID. It is left empty when that cannot be known (no tenant ID, or `Get-Label` failed).

## status\

| File | Contents |
|---|---|
| `<Section>.json` | Section, Result (`Success`, `Partial`, `Failed`, `TimedOut`), StartTimeUtc, EndTimeUtc, Error, and one entry per data point: Name, Result (`Success`, `Failed`, `NotLicensed`), RowCount, OutputFile, RawOutputFile, Cmdlet, Error, DurationSeconds. Saved after every data point, so a crash or timeout still leaves a record. A `NotLicensed` entry keeps the cmdlet's own error text in Error. |
| `Joined.json` | The join step's result, in the same shape. |
| `Imports.json` | The import step's result, in the same shape: one data point for the file list and one for each imported report. A report that could not be read, or belongs to another tenant, is a failed data point with the file name in Error. |
| `Run.json` | Tenant name, run ID, creation time, and one record per invocation of the orchestrator (start, end, operator, machine, PowerShell version, parameters, modules, section results, findings and packaging results). Used to check that `-ResumeFolder` belongs to the same tenant. |

A section is `Success` when every data point succeeded or was not licensed, `Failed` when every data point failed (or none ran), and `Partial` otherwise. Open its status file to see which, and why.

## logs\

`Orchestrator.transcript.txt` and `<Section>.transcript.txt`: the full console output of each run, appended on every rerun. They hold the same client data as the rest of the folder.

## Manual steps and Imports\

`ManualSteps.md` lists what the tool cannot collect with read-only PowerShell. Save each export in its subfolder under `Imports\`, which packaging creates:

| Subfolder | Item |
|---|---|
| `Imports\ContentExplorer\` | Content explorer label counts (by hand if the collector did not succeed; external labels either way) |
| `Imports\ActivityExplorer\` | Activity explorer label activity (only if the collector did not succeed) |
| `Imports\SharePointAdvancedManagement\` | Data access governance reports: sharing links, Everyone except external users, site permissions, labels on files |
| `Imports\DSPMforAI\` | DSPM for AI oversharing assessment |
| `Imports\Screenshots\` | Global label policy settings and each DLP policy summary |
| `Imports\RightsManagement\` | Rights Management super user feature status (AIPService module, out of scope for v1) |

`Hashes.csv` is taken at the end of a run, before these files are added. Rebuild with `-ReportOnly -ResumeFolder <this folder>` afterward to read the SharePoint Advanced Management reports into `raw\Imports\` and to include every saved file in `Hashes.csv`.
