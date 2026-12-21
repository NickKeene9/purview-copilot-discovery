# Findings: contoso

Generated 2026-12-01T00:00:00Z by purview-copilot-discovery 0.0.0-test. Read-only: nothing was changed in the tenant. This report contains client data.

**37 issues:** 13 high, 13 medium, 5 low, 6 info. 13 passed, 0 not licensed, 0 not checked.

## Top issues

**DLP incident reports include matched content** (DLP-004)  
What we found: 1 DLP rule with matched content in incident reports.  
Fix: Set incident reports to exclude matched content and the item, keeping title, severity, service, and rules matched.

**No DLP rule covers U.S. SSN** (DLP-010)  
What we found: No enabled DLP rule covers U.S. Social Security numbers.  
Fix: Add the U.S. Social Security Number type to an enabled DLP rule, in simulation first, then enforce.

**No DLP rule covers credentials** (DLP-011)  
What we found: No enabled DLP rule covers a credential type.  
Fix: Add All Credential Types to an enabled DLP rule with a block action, in simulation first, then enforce.

**A guest holds a Copilot license** (ID-001)  
What we found: 1 guest account with a Copilot license.  
Fix: Remove Copilot from guest accounts, and from any group that licenses guests.

**Copilot users lack the Purview license** (LIC-003)  
What we found: 2 Copilot users without the plan for Copilot DLP and auto-labeling.  
Fix: License the CopilotDlp plan (see rules\\license-map.json) for every Copilot user, or remove Copilot from users who cannot be licensed.

**Sites shared with Everyone** (SAM-001)  
What we found: 3 sites with content shared with Everyone or Everyone except external users.  
Fix: Remove the Everyone grants, starting with the most sensitive sites, and give access to the groups that need it.

**Sites hold Anyone links** (SAM-002)  
What we found: 2 sites with Anyone links.  
Fix: Review the Anyone links on each site, remove those not needed, and set an expiry on the rest.

**Labels not integrated with SharePoint** (SPO-001)  
What we found: EnableAIPIntegration is false.  
Fix: Turn on label integration once the label menu is clean.

**Tenant sharing allows Anyone links** (SPO-002)  
What we found: Tenant sharing is set to Anyone.  
Fix: Lower tenant sharing to new and existing guests, or allow Anyone links only on named sites with short expiry.

**Default sharing link is too broad** (SPO-003)  
What we found: Default link: AnonymousAccess, permission Edit.  
Fix: Set the default link to Specific people with View permission.

**Everyone except external users is offered** (SPO-007)  
What we found: Everyone except external users is shown in the people picker.  
Fix: Hide the claim from the people picker, then review existing grants in the oversharing cleanup.

**Sensitive-named sites allow external sharing** (SPO-010)  
What we found: 2 sites with a sensitive name and external sharing.  
Fix: Confirm each site's content and owner, then turn off external sharing or apply a Highly Confidential site label.

**Sites allow Anyone sharing** (SPO-013)  
What we found: 2 sites with Anyone sharing.  
Fix: Lower sharing on each site to guests or organization only, keeping Anyone links only where approved.

## Other issues

| Severity | Finding | Fix |
|---|---|---|
| Medium | DLP policies are in test mode (DLP-002) | Give each policy a review owner and date, review the simulation results, tune, then enforce. |
| Medium | Copilot DLP is not enforced (DLP-008) | Create or tune an organization-owned Copilot DLP policy, review the simulation results, then turn it on. |
| Medium | Disabled rules in enabled DLP policies (DLP-009) | Turn each rule back on after review, or delete it if it is no longer needed. |
| Medium | Encrypted labels use user-defined permissions (LBL-002) | Change each label to assign permissions to a mail-enabled security group, or retire it once it holds no items. |
| Medium | Highly Confidential encrypted to named individuals (LBL-007) | Grant rights to a closed mail-enabled security group, remove individual entries, and use the super user feature for recovery. |
| Medium | Copilot assigned directly instead of by group (LIC-002) | Add these users to the Copilot licensing group, confirm the group assignment is active, then remove the direct assignment. |
| Medium | Sites hold organization-wide links (SAM-003) | Replace organization-wide links on sensitive sites with links for specific people, and make specific people the default. |
| Medium | Anyone links last more than 30 days (SPO-004) | Require Anyone links to expire in 30 days or fewer. |
| Medium | Guest access never expires (SPO-005) | Require guest access to expire after 60 days or fewer. |
| Medium | Guests can reshare content (SPO-006) | Prevent guests from resharing content they do not own. |
| Medium | Unmanaged devices have full access (SPO-008) | Limit unmanaged devices to web-only access and enforce it with a Conditional Access policy. |
| Medium | Sites have no owner (SPO-011) | Assign an owner to each site, or to its Microsoft 365 group, or archive the site. |
| Medium | Group sites are Public (SPO-014) | Make each group Private unless its content is meant for everyone, and confirm with the group owner. |
| Low | Label has a legacy owner-only entry (LBL-003) | If the label holds no items, recreate it with permissions for a mail-enabled security group; otherwise plan a migration. |
| Low | Downgrade justification is not required (LBL-005) | Turn on required justification for removing or lowering a label in each label policy. |
| Low | Labels use owner-only encryption or watermarks (LBL-009) | Replace owner-only encryption with group permissions, and keep watermarks only where the business requires them. |
| Low | Co-authoring for encrypted files is off (LBL-011) | Turn on co-authoring for files with sensitivity labels in the Purview portal, after confirming every Office client supports it. |
| Low | Sites unchanged for 180 days or more (SPO-012) | Confirm with the owner, then archive or lock the site, or apply Restricted Content Discovery. |
| Info | DLP rules reference sensitivity labels (DLP-007) | Before deleting or unpublishing a label, update every rule listed here to use its replacement label. |
| Info | Too many labels or sub-labels published (LBL-001) | Simplify to Public, General, Confidential, and Highly Confidential, unpublishing unused sub-labels first. |
| Info | A default label is a sub-label (LBL-004) | Rename the default label to General (display name only), so existing items and defaults keep the same label ID. |
| Info | No mandatory labeling or default label (LBL-010) | Set General as the default label for documents and email in each label policy, or make labeling mandatory. |
| Info | Purview seats purchased and assigned differ (LIC-004) | Assign the remaining seats to Copilot users who lack the Purview license first, or reduce the subscription at renewal. |
| Info | Group sites have guest members (SPO-015) | Review guest members with each group owner and remove guests who no longer need access. |

## Not checked

Every check ran.

Evidence, fix commands, owners, and status tracking are in Findings.xlsx; Findings.csv and the findings folder hold the same data as CSV.
