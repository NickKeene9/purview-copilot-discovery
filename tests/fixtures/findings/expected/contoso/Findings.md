# Findings: contoso

Generated 2026-12-01T00:00:00Z from the files in this run folder. The discovery was read-only: nothing was changed in the tenant. Each recommendation names the change for the operator to review and make; the tool never runs it.

Evidence values come from the tenant data in `raw\`. This report contains client data: store it per the engagement retention rules and delete it at close-out.

## Summary

| Result | Count |
|---|---|
| High | 7 |
| Medium | 9 |
| Low | 3 |
| Info | 4 |
| Not evaluated | 0 |
| Rule errors | 0 |
| Did not fire | 8 |

## High (7)

### DLP-004: DLP incident reports include the matched content

- **Severity:** High
- **Source:** raw/Purview/DlpRules.csv
- **Phase:** Policies (blocking rule settings)

**Evidence**

- U.S. Financial Data / Credit card numbers shared outside: reports to SiteAdmin, content All

**Impact:** Each incident report emails a copy of the sensitive data it detected to the report recipients, which creates a new copy of the data in their mailboxes.

**Recommendation:** Set incident reports to exclude the matched content and the item (keep title, severity, service, and rules matched).

### LIC-003: Copilot users without Purview Suite are outside Copilot DLP and auto-labeling scope

- **Severity:** High
- **Source:** raw/Licensing/CopilotUsers.csv
- **Phase:** Policies steps 3 and 4

**Evidence**

- UserPrincipalName: adele.vance\_fabrikam.com#EXT#@contoso.onmicrosoft.com, AccountEnabled: True, UserType: Guest, AssignmentSource: Direct
- UserPrincipalName: alex.wilber@contoso.com, AccountEnabled: True, UserType: Member, AssignmentSource: Group: Licensing - Copilot

**Impact:** Copilot DLP, Teams DLP, and auto-labeling apply only to users licensed for them. These users can use Copilot over content that those policies do not protect for them.

**Recommendation:** License Purview Suite (MIP_S_CLP2) for every Copilot user before relying on Copilot DLP, or remove Copilot from users who cannot be licensed. Review guest accounts holding Copilot.

### SPO-001: Sensitivity labels are not integrated with SharePoint

- **Severity:** High
- **Source:** raw/SharePoint/SPOTenant.csv
- **Phase:** Taxonomy step 7

**Evidence**

- EnableAIPIntegration: False

**Impact:** Labels do not appear in Office on the web, and SharePoint, search, DLP, eDiscovery and Copilot cannot read inside encrypted files.

**Recommendation:** Enable after the label menu is clean: Set-SPOTenant -EnableAIPIntegration $true

### SPO-002: Tenant sharing allows Anyone links

- **Severity:** High
- **Source:** raw/SharePoint/SPOTenant.csv
- **Phase:** SharePoint oversharing cleanup: tenant sharing settings

**Evidence**

- SharingCapability: ExternalUserAndGuestSharing, OneDriveSharingCapability: ExternalUserAndGuestSharing

**Impact:** Files and folders can be shared with links that need no sign-in, so anyone who gets the link can open the content and there is no record of who did.

**Recommendation:** Lower tenant sharing to New and existing guests, or keep Anyone links only for named sites with short expiry: Set-SPOTenant -SharingCapability ExternalUserSharingOnly

### SPO-003: Default sharing link is Anyone or organization-wide, or defaults to Edit

- **Severity:** High
- **Source:** raw/SharePoint/SPOTenant.csv
- **Phase:** SharePoint oversharing cleanup: tenant sharing settings

**Evidence**

- DefaultSharingLinkType: AnonymousAccess, DefaultLinkPermission: Edit

**Impact:** The default link shares more widely than the user intends, and organization-wide links make content discoverable by Copilot for everyone who opens them.

**Recommendation:** Set the default link to Specific people with View permission: Set-SPOTenant -DefaultSharingLinkType Direct -DefaultLinkPermission View

### SPO-007: 'Everyone except external users' is shown in the people picker

- **Severity:** High
- **Source:** raw/SharePoint/SPOTenant.csv
- **Phase:** SharePoint oversharing cleanup: tenant sharing settings

**Evidence**

- ShowEveryoneExceptExternalUsersClaim: True, ShowEveryoneClaim: False, ShowAllUsersClaim: False

**Impact:** Users can grant every employee access with one click. This is the most common cause of oversharing, and Copilot surfaces anything shared this way to every user.

**Recommendation:** Hide the claim from the people picker: Set-SPOTenant -ShowEveryoneExceptExternalUsersClaim $false. Existing grants remain and need the oversharing review.

### SPO-010: Sites with sensitive names allow external sharing

- **Severity:** High
- **Source:** raw/SharePoint/SPOSites.csv
- **Phase:** SharePoint oversharing cleanup: site review

**Evidence**

- https://contoso.sharepoint.com/sites/Finance-Budget (Finance Budget; sharing ExistingExternalUserSharingOnly; keyword Finance, Budget)
- https://contoso.sharepoint.com/sites/HR (Human Resources; sharing ExternalUserAndGuestSharing; keyword HR)
- https://contoso.sharepoint.com/sites/HR-Contracts (Human Resources - Contracts; sharing ExternalUserAndGuestSharing; keyword Contract, HR)

**Impact:** Sites that by name likely hold HR, financial, legal, or executive content can be shared outside the organization.

**Recommendation:** Confirm each site's content and owner, then turn off external sharing on the site or apply a Highly Confidential site label: Set-SPOSite -Identity (site URL) -SharingCapability Disabled

## Medium (9)

### DLP-002: DLP policies are in test mode

- **Severity:** Medium
- **Source:** raw/Purview/DlpPolicies.csv
- **Phase:** Validation and enforcement

**Evidence**

- Name: Contoso Confidential label protection, Mode: TestWithNotifications, LastModifiedBy: Lee Gu
- Name: Copilot: Highly Confidential, Mode: TestWithoutNotifications, LastModifiedBy: Lee Gu

**Impact:** A policy in test mode reports matches but blocks nothing. Unless someone reviews the matches and enforces it, the protection never starts. Whether each policy has a review owner is a manual check.

**Recommendation:** Name a review owner and a date for each policy, review the simulation results, tune, turn on policy tips, then enforce.

### LBL-002: Encrypted labels use user-defined permissions

- **Severity:** Medium
- **Source:** raw/Purview/Labels.csv
- **Phase:** Taxonomy step 4

**Evidence**

- Reference: Confidential/Trusted People (7e57c0de-1abe-4000-8000-000000000008), EncryptionType: UserDefined

**Impact:** Auto-labeling and DLP cannot apply a label with user-defined permissions, and the protection depends on each user choosing the right recipients.

**Recommendation:** Change the label to assign permissions now (to a mail-enabled security group), or retire it once it holds no items.

### LBL-007: Highly Confidential tier is encrypted to individuals instead of a mail-enabled security group

- **Severity:** Medium
- **Source:** raw/Purview/Labels.csv; raw/Purview/MailEnabledSecurityGroups.csv
- **Phase:** Taxonomy steps 1 and 4

**Evidence**

- Highly Confidential/All Employees (7e57c0de-1abe-4000-8000-000000000010): megan.bowen@contoso.com, alex.wilber@contoso.com (not mail-enabled security groups)

**Impact:** Access depends on a list of named people in the label, which goes out of date as people join and leave, and admin accounts added for recovery keep standing access to the most sensitive content.

**Recommendation:** Assign permissions to a mail-enabled security group (closed membership, hidden from the address list, client owner) as Co-Author or Editor, remove individual entries, and use the Rights Management super user feature for recovery.

### LIC-002: Copilot is assigned directly to users instead of by group

- **Severity:** Medium
- **Source:** raw/Licensing/CopilotUsers.csv
- **Phase:** Policies step 3

**Evidence**

- UserPrincipalName: adele.vance\_fabrikam.com#EXT#@contoso.onmicrosoft.com, AssignmentSource: Direct
- UserPrincipalName: lee.gu@contoso.com, AssignmentSource: Direct; Group: Licensing - Copilot
- UserPrincipalName: megan.bowen@contoso.com, AssignmentSource: Direct

**Impact:** Direct assignments are not visible in group membership, so policy scopes built from the licensing group miss these users, and removing a user from the group does not remove the license.

**Recommendation:** Add these users to the Copilot licensing group, confirm the group assignment shows as Active, then remove the direct assignment.

### SPO-004: Anyone links never expire or expire after more than 30 days

- **Severity:** Medium
- **Source:** raw/SharePoint/SPOTenant.csv
- **Phase:** SharePoint oversharing cleanup: tenant sharing settings

**Evidence**

- SharingCapability: ExternalUserAndGuestSharing, RequireAnonymousLinksExpireInDays: 60

**Impact:** Anonymous links keep working long after the need has passed, including links forwarded to people they were never meant for.

**Recommendation:** Require Anyone links to expire in 30 days or fewer: Set-SPOTenant -RequireAnonymousLinksExpireInDays 30

### SPO-005: Guest access never expires

- **Severity:** Medium
- **Source:** raw/SharePoint/SPOTenant.csv
- **Phase:** SharePoint oversharing cleanup: tenant sharing settings

**Evidence**

- SharingCapability: ExternalUserAndGuestSharing, ExternalUserExpirationRequired: False, ExternalUserExpireInDays: 60

**Impact:** Guests keep access to shared sites and files indefinitely, including former partners and accounts that may be compromised.

**Recommendation:** Require guest access to expire: Set-SPOTenant -ExternalUserExpirationRequired $true -ExternalUserExpireInDays 60

### SPO-006: Guests can reshare content they do not own

- **Severity:** Medium
- **Source:** raw/SharePoint/SPOTenant.csv
- **Phase:** SharePoint oversharing cleanup: tenant sharing settings

**Evidence**

- SharingCapability: ExternalUserAndGuestSharing, PreventExternalUsersFromResharing: False

**Impact:** A guest can share content on to other outside people, so access spreads beyond the people the owner chose.

**Recommendation:** Prevent guests from resharing: Set-SPOTenant -PreventExternalUsersFromResharing $true

### SPO-008: Unmanaged devices have full access to SharePoint and OneDrive

- **Severity:** Medium
- **Source:** raw/SharePoint/SPOTenant.csv
- **Phase:** SharePoint oversharing cleanup: tenant sharing settings

**Evidence**

- ConditionalAccessPolicy: AllowFullAccess

**Impact:** Files can be downloaded and synced to personal or unmanaged devices, outside the organization's control.

**Recommendation:** Limit unmanaged devices to web-only access, enforced with a Conditional Access policy: Set-SPOTenant -ConditionalAccessPolicy AllowLimitedAccess

### SPO-011: Sites have no owner

- **Severity:** Medium
- **Source:** raw/SharePoint/SPOSites.csv
- **Phase:** SharePoint oversharing cleanup: site review

**Evidence**

- Url: https://contoso.sharepoint.com/sites/Archive2019, Template: STS#3, SharingCapability: ExternalUserSharingOnly

**Impact:** Nobody reviews access or sharing on these sites, and nobody is asked when an access review or a label decision is needed.

**Recommendation:** Assign an owner to each site (check the group's owners in Entra for group-connected sites), or archive the site.

## Low (3)

### LBL-003: Label encryption has a legacy IPC_USER_ID_OWNER entry

- **Severity:** Low
- **Source:** raw/Purview/Labels.csv
- **Phase:** Taxonomy step 4

**Evidence**

- Reference: Highly Confidential/All Employees (7e57c0de-1abe-4000-8000-000000000010), RightsIdentities: megan.bowen@contoso.com; alex.wilber@contoso.com; IPC\_USER\_ID\_OWNER

**Impact:** The legacy owner entry greys out the add users or groups options in the portal, so the label's permissions cannot be corrected there.

**Recommendation:** If the label holds 0 items, recreate it with permissions assigned to a mail-enabled security group, publish it, and set its priority above Confidential. Otherwise plan a migration.

### LBL-005: Label downgrade justification is not required

- **Severity:** Low
- **Source:** raw/Purview/LabelPolicySettings.csv
- **Phase:** Taxonomy step 2

**Evidence**

- Policy: Global sensitivity label policy, Value: false, Present: True

**Impact:** Users can lower or remove a label without a reason, and there is no justification text in the audit log to review.

**Recommendation:** Turn on 'Users must provide a justification to remove a label or lower its classification' in each label policy.

### SPO-012: Sites have had no content change in 180 or more days

- **Severity:** Low
- **Source:** raw/SharePoint/SPOSites.csv
- **Phase:** SharePoint oversharing cleanup: site review

**Evidence**

- Url: https://contoso-my.sharepoint.com/personal/alex\_wilber\_contoso\_com, LastContentModifiedDate: 2025-08-01T10:00:00Z, DaysSinceContentModified: 486
- Url: https://contoso.sharepoint.com/sites/Archive2019, LastContentModifiedDate: 2019-12-20T10:00:00Z, DaysSinceContentModified: 2537

**Impact:** Inactive sites keep their sharing and permissions, and Copilot can still surface their content.

**Recommendation:** Confirm with the owner, then archive, lock, or delete the site, or apply Restricted Content Discovery to keep it out of Copilot.

## Info (4)

### DLP-007: DLP rules reference sensitivity labels

- **Severity:** Info
- **Source:** raw/Purview/DlpRules\_LabelCheck.csv
- **Phase:** Taxonomy steps 3 to 5

**Evidence**

- ParentPolicyName: Contoso Confidential label protection, Rule: Confidential label in Teams, ReferencedLabels: Confidential/All Employees (7e57c0de-1abe-4000-8000-000000000007)
- ParentPolicyName: Copilot: Highly Confidential, Rule: Block Copilot processing of Highly Confidential, ReferencedLabels: Highly Confidential/All Employees (7e57c0de-1abe-4000-8000-000000000010)

**Impact:** Deleting or replacing these labels during simplification breaks or weakens these rules unless they are edited at the same time.

**Recommendation:** Before deleting or unpublishing a label, update every rule listed here to use the label that replaces it.

### LBL-001: More than 4 labels are published, or sub-labels are published

- **Severity:** Info
- **Source:** raw/Purview/LabelPolicies.csv; raw/Purview/Labels.csv
- **Phase:** Taxonomy steps 2 and 3

**Evidence**

- 11 label(s) published in 2 enabled label policy(ies) (more than 4 fires this finding).
- Published sub-label: General/Anyone (unrestricted) (7e57c0de-1abe-4000-8000-000000000003)
- Published sub-label: General/All Employees (7e57c0de-1abe-4000-8000-000000000004)
- Published sub-label: Confidential/Anyone (unrestricted) (7e57c0de-1abe-4000-8000-000000000006)
- Published sub-label: Confidential/All Employees (7e57c0de-1abe-4000-8000-000000000007)
- Published sub-label: Confidential/Trusted People (7e57c0de-1abe-4000-8000-000000000008)
- Published sub-label: Highly Confidential/All Employees (7e57c0de-1abe-4000-8000-000000000010)
- Published sub-label: Highly Confidential/Project Falcon (7e57c0de-1abe-4000-8000-000000000011)

**Impact:** A long or nested label menu leads to wrong or skipped labeling, and every DLP and auto-labeling rule has more labels to account for.

**Recommendation:** Simplify to Public, General, Confidential, and Highly Confidential. Unpublish unused sub-labels first, then delete empty ones so the parents become standalone.

### LBL-004: A default label is a sub-label

- **Severity:** Info
- **Source:** raw/Purview/LabelPolicySettings.csv; raw/Purview/Labels.csv
- **Phase:** Taxonomy step 5

**Evidence**

- Global sensitivity label policy: defaultlabelid = General/All Employees (7e57c0de-1abe-4000-8000-000000000004)
- Global sensitivity label policy: teamworkdefaultlabelid = General/All Employees (7e57c0de-1abe-4000-8000-000000000004)
- Global sensitivity label policy: siteandgroupdefaultlabelid = General/All Employees (7e57c0de-1abe-4000-8000-000000000004)
- Executives label policy: defaultlabelid = Highly Confidential/Project Falcon (7e57c0de-1abe-4000-8000-000000000011)

**Impact:** Sub-labels cannot be moved out of a parent, so the default needs care during simplification. Renaming a label keeps its ID, so items and policy defaults follow a rename.

**Recommendation:** Rename the default label (display name only) to General instead of creating a new one, so existing items and defaults keep working.

### LIC-004: Purview Suite seats purchased and assigned do not match

- **Severity:** Info
- **Source:** raw/Licensing/Licenses.csv
- **Phase:** Discovery step 5

**Evidence**

- INFORMATION\_PROTECTION\_COMPLIANCE: 10 purchased (enabled), 3 assigned, 7 unassigned

**Impact:** Unassigned seats are paid for and unused. More assigned than purchased means a license is in a grace or warning state.

**Recommendation:** Assign the remaining seats to Copilot users first (see LIC-003), or reduce the subscription at renewal.

## Not evaluated

Rules that could not run, usually because their section failed or was not run. Rerun the section with `-Section <Name> -ResumeFolder <this folder>` and the findings are rebuilt.

Every rule was evaluated.

## Checks that did not fire

- AUD-001 (High): Unified audit log ingestion is disabled. No row matches (1 row(s) checked).
- DLP-001 (High): No enabled DLP policies. 3 of 3 row(s) match: Enabled -eq $true
- DLP-003 (High): No DLP rule blocks anything. 2 of 5 row(s) match: Disabled -eq $false -and BlockAccess -eq $true -or Disabled -eq $false -and RestrictAccess -ne ''
- DLP-005 (Medium): Teams is not covered by any enabled DLP policy. 1 of 3 row(s) match: Enabled -eq $true -and TeamsLocation -ne ''
- DLP-006 (Medium): No DLP policy covers the Copilot location. 1 of 3 row(s) match: Enabled -eq $true -and AppliesToCopilot -eq $true
- LIC-001 (Medium): No Entra ID P1 or P2: a dynamic group of Purview licensed users is not possible. 1 of 2 row(s) match: Present -eq $true
- LBL-006 (Info): No auto-labeling policies. Purview/AutoLabelPolicies.csv has 1 row(s).
- SPO-009 (Info): No sites have a sensitivity label. 4 of 10 row(s) match: HasSensitivityLabel -eq $true
