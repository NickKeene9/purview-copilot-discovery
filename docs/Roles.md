# Roles

What each section needs to sign in and read. Every section only reads. No role listed here is used to change anything, and the code itself enforces that (see `tests/ReadOnly.Tests.ps1`).

## Short version

Global Administrator covers every core section. The one known gap is the optional ContentExplorer collector, which needs Content Explorer List Viewer as well.

Preflight prints this list for the sections you selected before any sign-in.

> VERIFY: the least-privilege roles below against current Microsoft documentation on the first engagement. Role names and scopes in Purview change often. If a least-privilege account is refused, the section ends `Failed` or `Partial` and the error is in `status\<Section>.json`. Rerun that section with an account that has the role.

## By section

| Section | Sign-ins | Global Administrator | Least-privilege equivalent |
|---|---|---|---|
| Licensing | Microsoft Graph | Yes | Global Reader |
| Purview | Exchange Online, then Security & Compliance (IPPS) | Yes | Global Reader, plus Compliance Administrator or a Purview reader role |
| SharePoint | SharePoint Online admin center | Yes | SharePoint Administrator |
| ContentExplorer (optional) | Security & Compliance (IPPS) | Not enough on its own (see below) | Content Explorer List Viewer, plus the Purview roles |
| ActivityExplorer (optional) | Security & Compliance (IPPS) | Yes | A role with Activity explorer access, for example Compliance Administrator |

### Licensing (Microsoft Graph)

- Delegated, read-only scopes: `Organization.Read.All`, `User.Read.All`, `Group.Read.All`, `Directory.Read.All`. Nothing else is requested, and every Graph request uses `GET`.
- The token stays in the collector process (`-ContextScope Process`), so nothing is cached on the machine after the run.
- Consent: if a consent prompt appears, do **not** check "Consent on behalf of your organization". Accept for yourself only. Checking the box leaves a tenant-wide grant to Microsoft Graph Command Line Tools in a client tenant.
- A Global Reader may not be able to consent to these scopes on their own. If the prompt says admin approval is needed, either sign in as a Global Administrator for this section or have an administrator approve the request for that one account.
- `Connect-MgGraph` has no parameter that preselects the account. Pick the admin account in the prompt. The collector warns if the signed-in account is not `-AdminUpn`.

### Purview (Exchange Online and IPPS)

- Exchange Online: `Get-AdminAuditLogConfig`, `Get-IRMConfiguration`, `Get-DistributionGroup`, `Get-DistributionGroupMember`. Global Reader is enough (View-Only Organization Management).
- Security & Compliance (IPPS): `Get-Label`, `Get-LabelPolicy`, `Get-DlpCompliancePolicy`, `Get-DlpComplianceRule`, `Get-AutoSensitivityLabelPolicy`, `Get-AutoSensitivityLabelRule`, `Get-DlpSensitiveInformationType`, `Get-RetentionCompliancePolicy`, `Get-RetentionComplianceRule`.
- If one of the two sign-ins fails, the other still runs. The section ends `Partial`.

### SharePoint (SPO)

- `Connect-SPOService` needs SharePoint Administrator or Global Administrator. Global Reader is not enough for the SharePoint Online module.
- Reads: `Get-SPOTenant` and `Get-SPOSite -Limit All -Detailed` (plus personal sites with `-IncludeOneDrive`).

### ContentExplorer (optional, experimental)

- `Export-ContentExplorerData` needs the **Content Explorer List Viewer** role group (or a custom role group with that role). Global Administrator does not include it by default.
- To add it: Microsoft Purview portal, Settings, Roles and scopes, Role groups, Content Explorer List Viewer, add the admin account. Role changes can take an hour or more to apply.
- The collector asks only for counts. It never needs Content Explorer Content Viewer, which would allow reading file content.

> VERIFY: the role needed to run `Export-ContentExplorerData`, and whether Global Administrator alone is refused.

### ActivityExplorer (optional, experimental)

- `Export-ActivityExplorerData` needs a role with Activity explorer access, such as Compliance Administrator, Compliance Data Administrator, Security Administrator, or Global Administrator.
- It also needs unified audit log ingestion to be on (see finding AUD-001). With audit off, the export is empty.

## Manual steps

The items in `ManualSteps.md` are collected in the portals, not by the tool:

| Item | Role |
|---|---|
| Content explorer (if the collector did not run) | Content Explorer List Viewer |
| Activity explorer (if the collector did not run) | As for the ActivityExplorer collector |
| SharePoint Advanced Management data access governance reports | SharePoint Administrator, and a SharePoint Advanced Management license (included with Microsoft 365 Copilot) |
| DSPM for AI oversharing assessment | A Purview role with DSPM for AI access, for example Compliance Administrator |
| Label policy and DLP policy screenshots | Compliance Administrator or a Purview reader role |
| Rights Management super user feature | Global Administrator (AIPService module, out of scope for v1) |
