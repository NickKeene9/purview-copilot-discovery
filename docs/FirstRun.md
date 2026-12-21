# First-run checklist

Use this on the first live tenant. The tool has been tested only against fake modules and the fictional `contoso` fixtures, and never on Windows PowerShell 5.1 itself. Every cmdlet parameter and property path that could not be confirmed without a live tenant is marked `# VERIFY:` in the code. This checklist walks through each one, and says what to compare in the output.

How to read the results:

- **An empty column that should have a value** usually means a property name is different on the module version in use. The real value is in the matching `_Full.json` file next to the CSV. Note the property path there.
- **A `Partial` section** names its failed data points, with the cmdlet and the error, in `status\<Section>.json`.
- **Nothing is guessed.** A label that cannot be resolved shows as `Unresolved label (guid)` or `Unknown label (name)`, never as a wrong label.

When a VERIFY item is wrong, fix it in the repo with **contoso data only**: copy the shape of the real object into the fake module data under `tests\fixtures\`, with fictional names, GUIDs, and values. Never commit anything from the client run folder, not even one property value.

## Before the run

- [ ] On the operator machine, in Windows PowerShell 5.1, run the test suite once: `.\tests\Invoke-Tests.ps1` (needs Pester 5 and PSScriptAnalyzer, for example `Install-Module -Name Pester, PSScriptAnalyzer -Scope CurrentUser -Force -SkipPublisherCheck`; the Pester 3.4 that ships with Windows is too old). This is the first time the code runs on real 5.1. It must end with 0 failed tests.
- [ ] Note the installed versions of `ExchangeOnlineManagement`, `Microsoft.Online.SharePoint.PowerShell`, and the four Graph sub-modules. Preflight records them, but you want them in your notes if something differs from these docs.
- [ ] If you will run the ContentExplorer collector, add the admin account to the Content Explorer List Viewer role group at least an hour beforehand ([Roles.md](Roles.md)).
- [ ] Run the three core sections first, without the optional collectors. Add the optional ones afterward with `-Section ContentExplorer -ResumeFolder <run folder>`, so a problem in an experimental collector cannot cost you the core data.

## During the run

- [ ] Preflight passes and prints the roles and the sign-in prompts. VERIFY (`lib\Preflight.ps1`): the minimum module versions it enforces are right for the modules you have.
- [ ] **Graph prompt:** pick the admin account (Graph has no way to preselect it). If a consent prompt appears, leave "Consent on behalf of your organization" **unchecked**. Note whether a consent prompt appeared at all.
- [ ] **Exchange, then IPPS:** the account picker is skipped (`-AdminUpn`). If either hangs, follow [Troubleshooting.md](Troubleshooting.md). Note whether `-BrowserAuth` was needed.
- [ ] **SharePoint:** one sign-in. Note how long the SharePoint section takes. `-Detailed` can be slow on a large tenant.
- [ ] The run ends with a summary table. Note any section that is not `Success`.

## After the run: read-only confirmation

- [ ] In the Microsoft Purview portal, Audit, search the operator account for the run window. Confirm there is no admin activity that changes configuration (no `Set-`, `New-`, `Remove-`, `Enable-` operations, and no consent grant to Microsoft Graph Command Line Tools). The read-only scan should make this impossible; this confirms it on the live tenant.
- [ ] In Entra, Enterprise applications, Microsoft Graph Command Line Tools, Permissions: confirm there is no **admin consent** grant from this run.
- [ ] In a new Windows PowerShell window, run `Get-MgContext`. It should return nothing: the Graph token stayed in the collector process. VERIFY (`collectors\Licensing.ps1`): `-ContextScope Process` works with WAM sign-in.

## Licensing (raw\Licensing\)

- [ ] **Copilot match list** (`lib\Licensing.psm1`): open `Licenses.csv` and `ServicePlans.csv`. Every row with `IsCopilotSku`, `HasCopilotPlan`, or `IsCopilotPlan` set to `True` must be a real Copilot SKU or plan. A non-Copilot SKU that carries a plan with COPILOT in its name would wrongly count all of its users as Copilot users. Compare the number of rows in `CopilotUsers.csv` with the assigned count for Microsoft 365 Copilot in the Microsoft 365 admin center, Billing, Licenses.
- [ ] **User filter** (`lib\Licensing.psm1`): the `License holders (raw)` data point is `Success` in `status\Licensing.json`. If it failed with a query error, the `assignedLicenses/any()` filter needs advanced query headers.
- [ ] **Assignment source** (`lib\Licensing.psm1`): `AssignmentSource` in `CopilotUsers.csv` is never `Unknown`. Pick one user it shows as `Group: <name>` and confirm in Entra that the license comes from that group.
- [ ] **Purview Suite plan ID** (`lib\Licensing.psm1`): `ServicePlans.csv` lists `MIP_S_CLP2` with one plan ID. If there are several, `DynamicGroupRule.txt` has one clause each; confirm the rule validates in Entra (Groups, New group, Dynamic membership, Validate rules). Do not save the group.
- [ ] Compare `PurviewSuiteUsers.csv` row count with the assigned count of the SKU that carries MIP_S_CLP2 in the admin center.
- [ ] `TenantInfo.csv` has the tenant ID. The optional collectors and the findings depend on it.
- [ ] **License map** (`rules\license-map.json`, every entry `verified: false`): for each row of `Capabilities.csv`, check `Available` against what the tenant really holds (admin center, Billing, Licenses, and the service plans of each SKU). Correct the plan list of any wrong entry, then set `verified` to `true` and fill `source` with the Microsoft page you checked. CopilotDlp drives LIC-003, DLP-006, and DLP-008, so check it first.
- [ ] **Group owners** (`lib\Licensing.psm1`, `Get-UnifiedGroupQueryUri` and `Get-GroupRelationQueryUri`): the `Group owners` data point is `Success`. If it failed with a query error, the `groupTypes/any()` filter needs advanced query headers. For one group, `OwnerCount`, `MemberCount`, and `GuestMemberCount` in `GroupOwners.csv` match Entra. If `GuestMemberCount` is 0 on a group you know has guests, `userType` is not returned through `$select` on members.
- [ ] **Guests** (`lib\Licensing.psm1`): the `Guests` data point is `Success` and the row count matches Entra, Users, filtered to Guest. `Guests.csv` has no last sign-in on purpose: `signInActivity` needs `AuditLog.Read.All`, which is not requested.

## Purview (raw\Purview\)

- [ ] **Label properties** (`lib\Common.psm1`, `Get-LabelPathMap`): every sub-label in `Labels.csv` has `Parent/Child` in `Path` and a filled `ParentPath`. Compare the label list, order, and nesting with the portal (Information Protection, Sensitivity labels). If sub-labels show as top-level, `ParentId` holds something other than the parent's Guid or ImmutableId: check `Labels_Full.json`.
- [ ] **Encryption** (`lib\Purview.psm1`, LabelActions and encrypt keys): for one label with admin-defined permissions and one with user-defined permissions, compare `HasEncryption`, `EncryptionType`, `RightsDefinitions`, `RightsIdentities`, `OfflineAccessDays`, and `ContentExpiration` with the label's encryption page in the portal (open it, read it, then Cancel).
- [ ] **Legacy owner entry:** if any label shows `HasLegacyOwnerEntry` `True`, confirm in the portal that its "Assign permissions" options are greyed out.
- [ ] **Markings** (`lib\Purview.psm1`): `HeaderText`, `FooterText`, and `WatermarkText` match the portal for one label that has content marking.
- [ ] **Label policy labels** (`lib\Purview.psm1`): `Labels` in `LabelPolicies.csv` contains no `Unknown label` or `Unresolved label` entries.
- [ ] **Policy settings** (`lib\Purview.psm1`, Settings form and AdvancedSettings): `LabelPolicySettings.csv` for the global policy matches your screenshot of its details page: mandatory labeling, default label (with `ResolvedLabel` filled), downgrade justification, and the Outlook, Teams, and site defaults.
- [ ] **Location properties** (`lib\Purview.psm1`): for each DLP, auto-labeling, and retention policy, the location columns are filled where the portal shows a location. An empty column with a location in the portal means the location object property names differ.
- [ ] **DLP conditions** (`lib\Purview.psm1`): for two or three DLP rules, `SensitiveInformationTypes` lists the same types and counts as the portal. `UsesAdvancedRule` is `True` only for rules built in the advanced editor.
- [ ] **Copilot location** (`lib\Purview.psm1`): any DLP policy scoped to Microsoft 365 Copilot shows `AppliesToCopilot` `True`. If the tenant has one and it shows `False`, DLP-006 is a false positive: check how `DlpPolicies_Full.json` represents the location.
- [ ] **DLP actions** (`lib\Purview.psm1`): `BlockAccess`, `BlockAccessScope`, `NotifyUser`, `NotifyAllowOverride`, `GenerateIncidentReport`, `IncidentReportContent`, and `RestrictAccess` match each rule's actions in the portal.
- [ ] **Auto-labeling conditions** (`lib\Purview.psm1`): `OtherConditions` in `AutoLabelRules.csv` is sensible, and `SensitiveInformationTypes` matches the portal.
- [ ] **Retention rule parent** (`lib\Purview.psm1`): `Policy` is filled for every row in `RetentionRules.csv`.
- [ ] **Audit** (`collectors\Purview.ps1`): `UnifiedAuditLogIngestionEnabled` in `AuditConfig.csv` matches the Audit page in the Purview portal (a banner says when auditing is off). If it says `False` and the portal shows auditing on, the value was read from the wrong session and AUD-001 is a false positive.
- [ ] **Label policy type** (`lib\Purview.psm1`, `Test-LabelPolicyObject`): `LabelPolicies.csv` lists every label policy in the portal and nothing else. If it is empty while the portal has policies, the `Type` value on `Get-LabelPolicy` output is not `PublishedSensitivityLabel`: check `LabelPolicies_Full.json`. The status detail lists any non-label policies that were left out.
- [ ] **Policy config** (`lib\Purview.psm1`): `PolicyConfig.csv` has `EnableLabelCoauth` filled and `MissingProperties` empty. Compare with Information Protection, the co-authoring setting for encrypted files. LBL-011 reads it.
- [ ] **Not licensed patterns** (`lib\Common.psm1`, `Test-NotLicensedError`): any data point recorded `NotLicensed` really is a license gap, and its raw error is in `status\Purview.json`. Any `Failed` data point whose error is a license message means a pattern is missing: add it with a contoso test.
- [ ] **MemberCount** in `MailEnabledSecurityGroups.csv` matches the group in Exchange admin center for one group, and `MemberCountError` is empty.
- [ ] **`-DisableWAM`** (`collectors\Purview.ps1`): only if you used `-BrowserAuth`. The console warns if the installed module does not have it.

## SharePoint (raw\SharePoint\)

- [ ] **Tenant properties** (`lib\SharePoint.psm1`): `MissingProperties` in `SPOTenant.csv` is empty. Each name listed there does not exist on the installed module version: find its current name in `SPOTenant_Full.json`.
- [ ] Compare `SharingCapability`, `DefaultSharingLinkType`, `DefaultLinkPermission`, `RequireAnonymousLinksExpireInDays`, and `EnableAIPIntegration` with SharePoint admin center, Policies, Sharing.
- [ ] **Site list** (`collectors\SharePoint.ps1`, `-Detailed`): the Total Sites count in `SPOSites_Summary.csv` matches Active sites in the SharePoint admin center (personal sites only with `-IncludeOneDrive`). `LastContentModifiedDate`, `StorageUsageCurrent`, and `SensitivityLabel` are filled.
- [ ] **Ownerless sites** (`lib\Join.psm1`, `raw\Joined\Sites.csv`): for one group-connected site with `NoEffectiveOwner` `True`, check the group's owners in Entra. If the group has owners, the join did not match the site to its group: check `GroupId` in both files, and the `Owner` value `Get-SPOSite` returns for group sites.
- [ ] **System sites** (`rules\system-sites.json`): sites with `IsSystemSite` `True` in `raw\Joined\Sites.csv` are all tenant plumbing (search center, app catalog, and similar). Add any other template that SPO-011, SPO-012, or SPO-013 reports and that nobody uses as a site.
- [ ] **Restricted Content Discovery and Restricted Access Control** (`lib\SharePoint.psm1`): if the tenant uses either, the sites that have it show `RestrictContentOrgWideSearch` or `RestrictedAccessControl` `True`. If both columns are empty on every site, the property names differ: check `SPOSites_Full.json` for a site you know has it set.
- [ ] **Site labels** resolve to `SensitivityLabelPath`. Empty paths with a filled `SensitivityLabel` mean Purview did not run first into this folder.
- [ ] **`-UseSystemBrowser`** (`collectors\SharePoint.ps1`): only if you used `-BrowserAuth`.

## Findings

- [ ] Read every fired finding in `Findings.md` against the evidence it quotes. A finding that should not fire usually traces back to one of the items above.
- [ ] **LBL-007 tier names** (`lib\Checks.ps1`): the tenant's top tier is matched by the `tierPatterns` of LBL-007 in `rules\findings.json`. If the tenant calls it something else (for example "Restricted" or "Strictly Confidential"), LBL-007 cannot fire: add the pattern.
- [ ] **DLP-004 report content** (`lib\Checks.ps1`): check which `IncidentReportContent` values appear in `DlpRules.csv`. If a rule uses `Default`, confirm in the portal whether the report includes matched content, and add `Default` to the rule's `contentValues` if it does.
- [ ] **SharePoint Advanced Management imports** (`lib\Imports.psm1`, `rules\imports-map.json`): after saving the reports and running `-ReportOnly`, open `raw\Imports\ReportFiles.csv`. Every file should have a Report other than `Unrecognized`, and MatchedColumns should include SiteUrl and the count columns (LinkCount, or the Everyone counts). Columns that matter but sit in UnmatchedColumns mean the header names differ: add them to `rules\imports-map.json` with a contoso test. Note the real file names too. Compare the number of sites in `AnyoneLinks.csv` with the portal report.
- [ ] **DLP-008 modes and default policy** (`lib\Checks.ps1`): the `Mode` value of each Copilot DLP policy in `DlpPolicies.csv` matches the portal (on, test with notifications, test without). If Microsoft created a default Copilot policy, check its `CreatedBy` and name against `defaultCreators` and `defaultNamePatterns` for DLP-008 in `rules\findings.json`.
- [ ] **DLP-010 to DLP-012 type names** (`lib\Checks.ps1`): the names in `SensitiveInformationTypes` in `DlpRules.csv` match the `patterns` of these rules. A rule that covers SSN, credentials, or financial data under a different name makes the finding a false positive: add the name.
- [ ] **LBL-008 organization-wide entry** (`lib\Checks.ps1`): for a label encrypted to "all users and groups in your organization", check how `RightsIdentities` shows it in `Labels.csv` and add that value to `orgWideEntries` if it is not `AuthenticatedUsers`.
- [ ] **RET-002 location** (`lib\Checks.ps1`): the retention policy that covers Copilot interactions in the portal has a value in the location column RET-002 reads. If not, find the property in `RetentionPolicies_Full.json`.
- [ ] Any rule shown as Not checked (status `Error` or `NotEvaluated`) in `Findings.csv` has a cause in its Detail column. Not checked must never be read as "no issue". Not licensed rules name the capability.
- [ ] Open `Findings.xlsx` in Excel: five sheets, the Status dropdown works, and severity colors show.

## ContentExplorer (raw\ContentExplorer\, optional)

- [ ] **Role** (`collectors\ContentExplorer.ps1`): every query `Success`, or every query failed with an access error. Note whether Global Administrator alone was refused.
- [ ] **Workload values** (`lib\Explorer.psm1`): no query failed with an invalid `-Workload` error. If they did, the cmdlet wants other values (for example `EXO`, `SPO`, `ODB`).
- [ ] **TagName** (`lib\Explorer.psm1`): the cmdlet accepts the label display name. If every query returns 0 or errors, it may want the Name or GUID: check `LabelItemCounts_Full.json`.
- [ ] **Count behavior** (`collectors\ContentExplorer.ps1`, `-PageSize 1`): pick three labels with items. Their `Count` in `LabelItemCounts.csv` must match the counts in the Content explorer portal for the same workload. If every count is 1 or 0, `TotalCount` reports the page, not the total.
- [ ] **Summary record** (`lib\Explorer.psm1`): no row has `Result` `Unparsed`. If some do, `LabelItemCounts_Full.json` shows what the first object of the response looks like.
- [ ] **Direct encryption** (`lib\Explorer.psm1`): rows with `IsDirectEncryption` `True` are the tenant ID. Compare with how the portal lists items encrypted without a label.
- [ ] External labels (shown in the portal as GUIDs) are not in the file. Record them by hand as `ManualSteps.md` says.

## ActivityExplorer (raw\ActivityExplorer\, optional)

- [ ] **Filter** (`lib\Explorer.psm1`): the export returned only label applied, changed, and removed events. If it returned other activities, or nothing, the `-Filter1` form or the activity names are wrong.
- [ ] **Time window** (`collectors\ActivityExplorer.ps1`): the console prints the window in UTC. The earliest and latest `Timestamp` in `LabelActivity.csv` fall inside it. Compare the total with the Activity explorer portal for the same 30 days and the same three activities.
- [ ] **Page size** (`collectors\ActivityExplorer.ps1`): no error about `-PageSize 5000`. If refused, lower it.
- [ ] **Page fields** (`lib\Explorer.psm1`): the `Label activity paging` data point is `Success`, and the number of pages in the console matches the number of records divided by the page size.
- [ ] **Record properties** (`lib\Explorer.psm1`): `Timestamp`, `User`, `Workload`, and `Label` are filled on every row, and `OldLabel` on `LabelChanged` and `LabelRemoved` rows. Any empty column: find the property name in `LabelActivity_Full.json`.
- [ ] Spot-check two events in the portal: same user, label, old label, and time.

## Packaging

- [ ] Open `Summary.md`, `Findings.xlsx`, `Findings.md`, and `ManualSteps.md` and check they read correctly with this tenant's names.
- [ ] **Zip** (`lib\Package.ps1`), if you used `-Zip`: open the zip on the receiving machine. Windows PowerShell 5.1 writes backslash paths and cannot add files over 2 GB.
- [ ] `Hashes.csv` has no rows with an `Error`.
- [ ] **ManualSteps paths** (`templates\ManualSteps.md`): as you collect each manual item, check the portal path and role named in `ManualSteps.md`. Note any that moved.

## Afterward

- [ ] List every VERIFY item that was confirmed, and every one that was wrong with the correct property name or value. Fix the wrong ones in the repo with contoso fixtures only, and remove the `# VERIFY:` comments that are confirmed.
- [ ] Store the run folder per the engagement's retention rules, and delete it at close-out.
