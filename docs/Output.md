# Output

Every run writes one folder on the machine that runs it: `<OutputRoot>\<TenantName>_<yyyyMMdd-HHmm>\`, by default under `Output\` in the repo. Nothing is uploaded or sent anywhere.

> The run folder contains client tenant data: user names, group names, site URLs, label names, and policy settings. Store it according to the engagement's retention rules and delete it at close-out. `Output/`, `Imports/`, transcripts, and zips are gitignored, so they are never committed to this repo.

## Layout

```
contoso_20260101-0900\
  Summary.md  Summary.csv  Findings.md  Findings.csv  ManualSteps.md
  RunManifest.json  Hashes.csv
  raw\Licensing\  raw\Purview\  raw\SharePoint\  raw\ContentExplorer\  raw\ActivityExplorer\
  status\  logs\  Imports\
```

Read in this order: `Summary.md`, then `Findings.md`, then `ManualSteps.md`. The `raw\` files are the evidence behind both.

## Conventions in every file

- **Label references** are always `Path (guid)`, for example `Confidential/All Employees (7e57c0de-1abe-4000-8000-000000000004)`, because sub-label names repeat under different parents. A reference that cannot be resolved is written as `Unresolved label (guid)`, `Ambiguous label name (name)`, or `Unknown label (name)`. Nothing is guessed.
- **Raw JSON next to each CSV.** Every CSV built from a cmdlet has a `<Name>_Full.json` with the full objects the cmdlet returned. If a column is empty that should not be, the value is in the JSON. That usually means a property name marked `# VERIFY:` in the code is different on the module version in use.
- **CSV files** are UTF-8 with a header row, even when empty, so a file with no rows still means "collected, nothing found".
- **Times** are UTC, ISO 8601 (`2026-12-01T09:00:00Z`).
- **Booleans** are `True` or `False`. An empty cell means the value was not available, not `False`.

## Top-level files

| File | Contents |
|---|---|
| `Summary.md`, `Summary.csv` | Tenant, run times, operator, machine, the result of every section (merged across reruns, with the names of failed data points), key counts (labels, label policies, DLP policies, DLP rules, sites, Copilot users, Purview Suite users), finding counts by severity, and the exact rerun command for any section that did not succeed. `Summary.csv` has the same content as rows of Category, Name, Value, Detail. |
| `Findings.md`, `Findings.csv` | One entry per rule in `rules\findings.json`. `Findings.md` groups fired findings by severity, each with its evidence from the data, impact, recommendation, and engagement phase. `Findings.csv` has one row per rule: Id, Severity, Status, Title, Source, EvidenceCount, Evidence, Detail, Impact, Recommendation, Phase. |
| `ManualSteps.md` | The portal-only items, with the tenant name filled in and the `Imports\` subfolder to save each one in. See [Manual steps](#manual-steps-and-imports). |
| `RunManifest.json` | Tool version (from `VERSION`), run ID, UTC start and end, operator UPN, machine name, PowerShell edition and version, module versions, the parameters of every invocation, section results, and findings counts. |
| `Hashes.csv` | Path, Bytes, LastWriteTimeUtc, SHA256, and Error for every file in the folder except `Hashes.csv` itself, in ordinal path order. Written after the transcript stops, so it covers every file in its final form. The SHA-256 of `Hashes.csv` is printed to the console. |
| `<run folder>.zip` | With `-Zip` only: the whole folder, written next to it (never inside it). Its SHA-256 is printed. |

### Finding status

| Status | Meaning |
|---|---|
| `Fired` | The condition is true in the data. The finding applies. |
| `NotFired` | The data was there and the condition is false. |
| `NotEvaluated` | A source file is missing, because its section did not run or failed. The detail names the section and its result. This never means "no issue". |
| `Error` | The rule is invalid, or reads a column the file does not have. Fix the rule or the collector. |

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

`HasLegacyOwnerEntry` is `True` when a label's rights include an `IPC_USER_ID_OWNER` custom entry. That entry greys out the "add users or groups" options for the label in the portal.

## raw\SharePoint\ (SharePoint Online)

| File | Contents |
|---|---|
| `SPOTenant.csv` | One row of tenant sharing and label settings (SharingCapability, DefaultSharingLinkType, RequireAnonymousLinksExpireInDays, ShowEveryoneExceptExternalUsersClaim, EnableAIPIntegration, and the rest). A property the installed module does not return is named in `MissingProperties` instead of failing. |
| `SPOTenant_Full.json` | Raw `Get-SPOTenant` output |
| `SPOSites.csv` | One row per site: Url, Title, Template, IsPersonalSite, Owner, IsOwnerless, IsTeamsConnected, IsTeamsChannelConnected, GroupId, SharingCapability, AllowsExternalSharing, SensitivityLabel, SensitivityLabelPath, HasSensitivityLabel, StorageUsageCurrent, LastContentModifiedDate, DaysSinceContentModified, IsStale (180 or more days), LockState, ConditionalAccessPolicy, RestrictContentOrgWideSearch, RestrictedAccessControl, RestrictedAccessControlGroups |
| `SPOSites_Full.json` | Raw `Get-SPOSite -Limit All -Detailed` output |
| `SPOSites_Summary.csv` | Category, Name, Count: the reference date, totals (sites, personal sites, Teams-connected, external sharing allowed, no label, ownerless, stale, Restricted Content Discovery, Restricted Access Control), then counts by template and by sharing capability |

OneDrive personal sites are included only with `-IncludeOneDrive`. Site labels resolve to paths only when `raw\Purview\Labels_Full.json` exists in the same folder, so run Purview first (the default order does).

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
| `<Section>.json` | Section, Result (`Success`, `Partial`, `Failed`, `TimedOut`), StartTimeUtc, EndTimeUtc, Error, and one entry per data point: Name, Result, RowCount, OutputFile, RawOutputFile, Cmdlet, Error, DurationSeconds. Saved after every data point, so a crash or timeout still leaves a record. |
| `Run.json` | Tenant name, run ID, creation time, and one record per invocation of the orchestrator (start, end, operator, machine, PowerShell version, parameters, modules, section results, findings and packaging results). Used to check that `-ResumeFolder` belongs to the same tenant. |

A section is `Success` when no data point failed, `Failed` when every data point failed (or none ran), and `Partial` otherwise. Open its status file to see which, and why.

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

`Hashes.csv` is taken at the end of a run, before these files are added. Rerun any one section into the folder afterward to include them.
