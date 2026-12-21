<!-- Template for ManualSteps.md, filled by Export-ManualStepFile in lib\Package.ps1. -->
<!-- Lines that are only an HTML comment are removed. A block between "if NAME" and "endif" comment lines is kept only when NAME is true. -->
<!-- Conditions: ContentExplorerCollected, ContentExplorerNotCollected, ActivityExplorerCollected, ActivityExplorerNotCollected. Placeholders: TenantName, RunFolderName. -->
<!-- VERIFY: portal navigation paths, report names, and required roles, on the first engagement run. -->
# Manual steps: {{TenantName}}

Some data has no read-only PowerShell cmdlet, or needs a license or role outside this tool. Collect each item below from the portal and save it in the folder named, under `{{RunFolderName}}\Imports\`. The folders already exist.

Rules for every step:

- Only view and export. Do not change a setting, select a recommendation, or save a policy while collecting. If you open an edit wizard to see a page, leave it with Cancel.
- Portal menus move. If a path below has changed, search the portal for the page name.
- These exports contain client data, like the rest of this folder. Store them per the engagement retention rules and delete them at close-out.

<!-- if ContentExplorerNotCollected -->
## Content explorer: label item counts

Save to `Imports\ContentExplorer\`.

The optional ContentExplorer collector did not run, or did not succeed. Collect the counts by hand:

1. Microsoft Purview portal (purview.microsoft.com): Information Protection, Explorers, Content explorer. Needs the Content Explorer List Viewer role.
2. Under Sensitivity labels, record the item count for each label in each location (Exchange, SharePoint, OneDrive, Teams).
3. Export the list for each label that holds items, and save each CSV.
4. A label GUID that does not resolve is another organization's label. A GUID equal to the tenant ID is direct encryption, not a label.

Why: shows which labels hold content before any label is merged or retired.

Alternative: run the experimental collector into this folder with `-Section ContentExplorer -ResumeFolder <this folder>`.

<!-- endif -->
<!-- if ContentExplorerCollected -->
## Content explorer: label item counts

Collected by the optional ContentExplorer collector in `raw\ContentExplorer\LabelItemCounts.csv`. Two checks remain, in the Microsoft Purview portal (Information Protection, Explorers, Content explorer):

1. The collector counts only this tenant's labels and direct encryption. A label shown in the portal as a GUID is another organization's label, and it is not in the file. Record its count by hand.
2. Sub-labels that share a display name (IsAmbiguousName is True) are counted together. Split them in the portal if the plan needs the count for each.

Save any notes or exports to `Imports\ContentExplorer\`.

<!-- endif -->
<!-- if ActivityExplorerNotCollected -->
## Activity explorer: label activity

Save to `Imports\ActivityExplorer\`.

The optional ActivityExplorer collector did not run, or did not succeed. Collect the activity by hand:

1. Microsoft Purview portal: Information Protection, Explorers, Activity explorer.
2. Set the date range to the last 30 days, and filter Activity to label applied, label changed, and label removed.
3. Export, and save the CSV.

Why: shows which labels people use and change by hand, and where downgrades happen.

Alternative: run the experimental collector into this folder with `-Section ActivityExplorer -ResumeFolder <this folder>`.

<!-- endif -->
<!-- if ActivityExplorerCollected -->
## Activity explorer: label activity

Collected by the optional ActivityExplorer collector in `raw\ActivityExplorer\`: every event in `LabelActivity.csv`, and counts by label, old label, activity, and workload in `LabelActivity_Summary.csv`. A row whose old label is higher than its new label is a downgrade. No manual step.

<!-- endif -->
## SharePoint Advanced Management: data access governance reports

Save to `Imports\SharePointAdvancedManagement\`.

Needs SharePoint Advanced Management (included for tenants with Microsoft 365 Copilot licenses, or licensed on its own) and the SharePoint Administrator role.

1. SharePoint admin center (`https://{{TenantName}}-admin.sharepoint.com`): Reports, Data access governance.
2. Sharing links: download the reports for Anyone links, People in your organization links, and Specific people links shared externally.
3. Content shared with Everyone except external users: download the report.
4. Site permissions (the oversharing baseline): download the report for all sites.
5. Sensitivity labels applied to files: download the report.

A report that has never run has to be started first and can take many hours to finish. Starting a report changes no setting. Note the date each report was generated.

Download each report as CSV. The tool reads them by file name, so keep a name that says which report it is, or rename it to start with `AnyoneLinks`, `OrganizationLinks`, `ExternalLinks`, `EveryoneGrants`, or `SitePermissions`. Then rebuild the report with no sign-in:

```powershell
.\Invoke-PurviewDiscovery.ps1 -ReportOnly -ResumeFolder "<this folder>"
```

The rebuild writes the reports to `raw\Imports\` and adds checks for sites shared with Everyone (SAM-001), sites with Anyone links (SAM-002), and sites with organization-wide links (SAM-003). Until a report is imported, its check shows as Not checked. `raw\Imports\ReportFiles.csv` lists every file, the report it was read as, and the columns used. A report whose sites are all on another tenant's SharePoint is refused.

Why: the per-site oversharing evidence that SPOSites.csv and SPOTenant.csv cannot show.

## DSPM for AI: oversharing assessment

Save to `Imports\DSPMforAI\`.

1. Microsoft Purview portal: Solutions, DSPM for AI, Data risk assessments.
2. Open the default assessment and any custom assessment. Export the results, or take screenshots where there is no export.
3. Do not create an assessment and do not select any recommendation or one-click policy on the overview page. Those create policies in the tenant.

Why: shows which sites and files Copilot could surface to people who should not see them.

## Screenshots: label policy and DLP policy settings

Save to `Imports\Screenshots\`.

1. Microsoft Purview portal: Information Protection, Policies, Label publishing policies. Select the policy that applies to all users (often named Global) and capture every section of its details pane: labels, users and groups, default labels, mandatory labeling, and justification settings.
2. Microsoft Purview portal: Data loss prevention, Policies. Select each policy and capture its details pane: status (on, off, or simulation), locations, and rules.
3. Name the files after the policy, for example `LabelPolicy_Global.png` and `DLP_Copilot.png`.

Why: confirms the exported settings the way the portal shows them, for the engagement record.

## Rights Management super user feature

Save to `Imports\RightsManagement\`.

Out of scope for this tool (v1): it needs the AIPService module, which runs only in Windows PowerShell 5.1. If the engagement needs it, these cmdlets only read:

```powershell
Install-Module -Name AIPService -Scope CurrentUser
Connect-AipService
Get-AipServiceSuperUserFeature
Get-AipServiceSuperUser
Disconnect-AipService
```

Copy the output into `Imports\RightsManagement\SuperUser.txt`.

Why: a super user can open every file and message protected by the tenant. Know whether the feature is on, and who holds it, before encrypted labels are changed or retired.

## When you are done

Hashes.csv was taken at the end of the run, before these files were added. To add them to Hashes.csv, rerun any one section into this folder, for example `-Section Licensing -ResumeFolder <this folder>`. Findings, the summary, the manifest, and Hashes.csv are rebuilt.
