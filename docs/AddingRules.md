# Adding rules

Findings are data. `lib\Findings.psm1` reads `rules\findings.json` and evaluates each rule against the CSV files under the run folder's `raw\` folder. A new rule needs no change to any collector, and no text in a rule is ever run.

## Rule schema

```json
{
  "id": "SPO-002",
  "title": "Tenant sharing allows Anyone links",
  "severity": "High",
  "area": "SharePoint",
  "effort": "Quick",
  "source": "SharePoint/SPOTenant.csv",
  "check": "SharingCapability -eq 'ExternalUserAndGuestSharing'",
  "evidence": [ "SharingCapability", "OneDriveSharingCapability" ],
  "found": "Tenant sharing is set to Anyone.",
  "pass": "Tenant sharing does not allow Anyone links.",
  "impact": "Anyone with the link can open the content without signing in, and there is no record of who did.",
  "fix": "Lower tenant sharing to new and existing guests, or allow Anyone links only on named sites with short expiry.",
  "command": "Set-SPOTenant -SharingCapability ExternalUserSharingOnly",
  "phase": "SharePoint oversharing cleanup: tenant sharing settings"
}
```

Rules are written for the client's IT lead, not for a Purview specialist: plain words, one idea per sentence. `tests\Findings.Tests.ps1` enforces the limits below.

| Field | Required | Meaning |
|---|---|---|
| `id` | Yes | Unique, `<AREA>-<NNN>`: `LIC`, `AUD`, `LBL`, `DLP`, `SPO`, `RET`, `IRM`, `ID`, `SAM` (imported SharePoint Advanced Management reports), or a new prefix. Never reuse a retired ID. |
| `title` | Yes | The problem, as it reads when the finding fires. 8 words or fewer. |
| `severity` | Yes | `High`, `Medium`, `Low`, or `Info`. |
| `area` | Yes | `Licensing`, `Audit`, `Labels`, `DLP`, `SharePoint`, `Retention`, or `Identity`. Groups the workbook and the summary counts. |
| `effort` | Yes | `Quick` (a setting, under an hour), `Moderate` (a change that needs review or testing), or `Project` (planning, owners, or a rollout). |
| `source` | Yes | `<Section>/<File>.csv`, relative to `raw\`. `Joined/Sites.csv` is the join step's output, and `Imports/<File>.csv` the imported reports (see below). A `function` rule may list several. Paths outside `raw\`, or that are not `.csv`, are refused. |
| `check` | One of `check` or `function` | A simple expression (grammar below). |
| `function` | One of `check` or `function` | The name of a named check in `lib\Checks.ps1`, for logic an expression cannot express. |
| `match` | No | `any` (default): fires when at least one row matches. `none`: fires when no row matches. With `none` and no `check`, the rule fires when the file has no rows. |
| `item` | No | The column that names each evidence item (a URL, a UPN, a policy name). Default: the first evidence column, shown as `Column: value`, which suits one-row settings files. |
| `evidence` | No | Columns to show for each matching row. Default: the columns the check reads. |
| `optionalColumns` | No | Columns that may be missing from the file, for example a location column that only appears when some policy uses it. Any other column a check reads must exist, or the rule reports Not checked instead of silently passing. |
| `parameters` | No | An object passed to a `function` rule, for example `{ "maxPublishedLabels": 4 }`. |
| `capability` | No | A capability in `rules\license-map.json`. When `raw\Licensing\Capabilities.csv` says the tenant has no plan for it, the rule reports Not licensed, with what the license would unlock, instead of running. |
| `found` | Yes in practice | What the report says when the rule fires. Placeholders: `{count}` (evidence items), `{s}` (`s` unless one), `{ies}` (`y` for one, else `ies`), `{rows}` (rows checked), `{item}` and `{detail}` (the first evidence item), `{summary}` (a named check's summary), and `{Column}` (a cell of the first matching row). Write it so it reads right for 1 and for many: `{count} site{s} with no owner.` |
| `pass` | Yes in practice | What the Passed sheet says when the rule ran and did not fire. |
| `impact` | Yes | Why it matters to the client. One sentence, 25 words or fewer. |
| `fix` | Yes | What to do, in words. One sentence, 25 words or fewer, with no cmdlet in it. |

No text field may name another rule ID ("see LIC-003"): the client workbook shows no rule IDs, so the reference would mean nothing there. A test enforces this.
| `command` | No | A change cmdlet, shown as advice in Findings.xlsx and Findings.csv only. The engine never runs it, and Findings.md never shows it. |
| `phase` | No | Where it fits in the engagement plan, for example `Taxonomy step 7`. Kept in Findings.csv. |

## Check grammar

```
<Column> <op> <value> [ -and | -or <Column> <op> <value> ] ...
```

- **Operators:** `-eq`, `-ne`, `-gt`, `-ge`, `-lt`, `-le`, `-like`, `-notlike`, `-contains`, `-notcontains`.
- **Values:** `$true`, `$false`, `$null`, a number, or a single- or double-quoted string. `$true`, `$false`, and `$null` work only with `-eq` and `-ne`. `-gt`, `-ge`, `-lt`, and `-le` need a number. `-like`, `-notlike`, `-contains`, and `-notcontains` need quoted text.
- `-and` binds tighter than `-or`. There are no parentheses: write two rules, or a named check, if you need them.
- Comparisons ignore case. `$true` and `$false` read the cell as a boolean, and a cell that is not a boolean matches neither. A number reads the cell as a number, and a cell that is not a number fails every comparison except `-ne`. `$null` matches an empty cell. `-contains` reads the cell as a `; `-joined list, as the collectors write lists.
- The parser rejects anything else: script blocks, variables other than the three constants, subexpressions, method calls, and unknown operators. A rejected rule reports `Error`.

Examples from `rules\findings.json`:

| Rule | Check |
|---|---|
| AUD-001 | `UnifiedAuditLogIngestionEnabled -eq $false` |
| LIC-001 | `Present -eq $true` with `"match": "none"` |
| LBL-006 | no check, `"match": "none"` (fires when `AutoLabelPolicies.csv` has no rows) |
| SPO-004 | `SharingCapability -eq 'ExternalUserAndGuestSharing' -and RequireAnonymousLinksExpireInDays -le 0 -or SharingCapability -eq 'ExternalUserAndGuestSharing' -and RequireAnonymousLinksExpireInDays -gt 30` (the sharing condition is repeated because there are no parentheses) |

## Named checks

Use a named check when a rule needs several files, a computed value, or a pattern list. Existing ones: `Test-PurviewSuiteSeatMismatch`, `Test-PublishedLabelCount`, `Test-DefaultSubLabel`, `Test-HighlyConfidentialIndividualAccess`, `Test-DlpIncidentReportContent`, `Test-SensitiveSiteExternalSharing`, `Test-CopilotDlpEnforcement`, `Test-DisabledRuleInEnabledPolicy`, `Test-DlpSitCoverage`, `Test-HighlyConfidentialOrgWideAccess`, `Test-LabelPolicyDefault`, `Test-RetentionLocationCoverage`.

To add one, in `lib\Checks.ps1`:

1. Write a `Test-<Name>` function with comment-based help. It takes `-Sources` (a hashtable from each source name to an object with `Rows` and `Columns`) and `-Parameters` (the rule's `parameters`, or null). Read rows with `Get-CheckSourceRow`, which throws if a required column is missing. Return `Get-CheckOutcome -Fired <bool> -Evidence <items> -Detail <one line>`, where each item is `Get-EvidenceItem -Item <what> -Detail <why>`. Add `-Summary` and `-Count` when the rule's `found` text needs them.
2. Add the name to `Get-CheckFunctionName`.
3. Add a literal case to the switch in `Get-NamedCheckOutcome`. The engine calls checks only through that switch, so a rule cannot name any other command, and the read-only scan sees every call.

A named check reads the CSV rows it is given and nothing else. It must not call a tenant cmdlet, read files itself, or build a script block from rule text. `tests\ReadOnly.Tests.ps1` scans `lib\Checks.ps1` like every other script.

## Fixtures and tests

Every rule must fire in at least one scenario and stay quiet in at least one. `tests\Findings.Tests.ps1` runs every rule against four fictional run folders:

| Scenario | Folder | Purpose |
|---|---|---|
| `contoso` | `tests\fixtures\contoso\raw\` | The collector fixtures, with many findings |
| `remediated` | `tests\fixtures\findings\remediated\raw\` | A cleaned-up tenant: almost nothing fires |
| `unconfigured` | `tests\fixtures\findings\unconfigured\raw\` | A tenant with no Purview configuration |
| `variant` | `tests\fixtures\findings\variant\raw\` | The remediated tenant with two regressions: a Highly Confidential label encrypted to the whole organization (LBL-008), and Copilot covered only by a Microsoft default policy (DLP-008) |

Fixture data uses the fictional tenant `contoso` and fictional names only. Never copy rows from a real run folder, even with names changed: GUIDs, counts, and site URLs from a real tenant are client data.

Rules that read `Imports/` files: the report files the parser reads are in `tests\fixtures\imports\contoso\` and `tests\fixtures\imports\remediated\`, and `tests\Imports.Tests.ps1` checks that the committed `raw\Imports\` files in the scenarios match what the parser builds from them. The `unconfigured` scenario has no imports, so these rules must show Not checked there, never passed. To support a report column the parser does not know yet, add its header (lowercased, letters and digits only) to the right field in `rules\imports-map.json`, add it to a contoso report file, and rebuild the expected files.

Steps for a new rule:

1. Add the rule to `rules\findings.json`.
2. Make it fire in one scenario and stay quiet in another. Edit the fixture CSVs, or add rows. Keep the column set of each file as the collector writes it.
   - If you change a file under `tests\fixtures\contoso\raw\`, the collector golden tests compare against it too. Change the collector fake data (`tests\fixtures\graph`, `exchange`, or `sharepoint`) so the collector still produces the same file, or put the change in `remediated` or `unconfigured` instead.
3. Add the rule ID to the scenario lists in `$script:ExpectedFired` in `tests\Findings.Tests.ps1`.
4. For a named check, add unit tests next to the existing ones in the same file: a case that fires, one that does not, and one with a missing column (which must report Not checked).
5. Regenerate the expected contoso reports, then read the diff line by line before you commit:

   ```powershell
   Import-Module .\lib\Common.psm1 -Force
   Import-Module .\lib\Findings.psm1 -Force
   $run = Join-Path -Path $env:TEMP -ChildPath 'contoso-findings'
   Remove-Item -LiteralPath $run -Recurse -Force -ErrorAction SilentlyContinue
   New-Item -ItemType Directory -Path $run | Out-Null
   Copy-Item -LiteralPath .\tests\fixtures\contoso\raw -Destination $run -Recurse
   $results = Export-FindingReport -RunFolder $run -TenantName contoso
   $markdown = ConvertTo-FindingMarkdown -Results $results -TenantName contoso -TemplatePath .\templates\Findings.md.template -GeneratedUtc '2026-12-01T00:00:00Z' -Version '0.0.0-test'
   $expected = (Resolve-Path -LiteralPath .\tests\fixtures\findings\expected\contoso).Path
   [System.IO.File]::WriteAllText((Join-Path -Path $expected -ChildPath 'Findings.md'), $markdown.TrimEnd() + "`n")
   Copy-Item -LiteralPath (Join-Path -Path $run -ChildPath 'Findings.csv') -Destination $expected -Force
   ```

6. If the rule fires for contoso, the packaging golden files change too, because `Summary.md` counts findings by severity. Regenerate them, and update the totals in the `Get-FindingSeverityCount` test in `tests\Package.Tests.ps1` and the fired count in the `-ReportOnly` test in `tests\Orchestrator.Tests.ps1`:

   ```powershell
   Import-Module .\lib\Common.psm1 -Force
   . .\lib\Package.ps1
   $run = Join-Path -Path $env:TEMP -ChildPath 'contoso-package\contoso_20261201-0900'
   Remove-Item -LiteralPath (Split-Path -Path $run) -Recurse -Force -ErrorAction SilentlyContinue
   New-Item -ItemType Directory -Path $run | Out-Null
   Copy-Item -LiteralPath .\tests\fixtures\contoso\raw -Destination $run -Recurse
   Copy-Item -LiteralPath .\tests\fixtures\package\contoso\status -Destination $run -Recurse
   Copy-Item -LiteralPath .\tests\fixtures\findings\expected\contoso\Findings.csv -Destination $run
   $package = Export-RunPackage -RunFolder $run -RunInfo (Get-RunInfo -RunFolder $run) -TenantName contoso -GeneratedUtc '2026-12-02T14:21:05Z'
   foreach ($name in 'Summary.md', 'Summary.csv', 'ManualSteps.md', 'RunManifest.json') {
       Copy-Item -LiteralPath (Join-Path -Path $run -ChildPath $name) -Destination .\tests\fixtures\package\expected -Force
   }
   ```

7. Run every test and PSScriptAnalyzer:

   ```powershell
   .\tests\Invoke-Tests.ps1
   ```

   It must end with 0 failed tests and 0 PSScriptAnalyzer findings. The suite also fails on any em dash (U+2014) in the repo, so write rule text with commas, colons, or separate sentences.

## Changing a rule's threshold

For a `function` rule, change its `parameters` value in `rules\findings.json`. For example, LBL-001 takes `maxPublishedLabels`, and SPO-010 takes `keywords`, its list of sensitive site name keywords. The scenario lists and golden files then need the same updates as a new rule.

## Retiring a rule

Remove it from `rules\findings.json`, remove its ID from `$script:ExpectedFired`, regenerate the golden files as above, and note it in `CHANGELOG.md`. Do not reuse its ID.

## Rebuilding a report after a rules change

A rules change does not need a new collection. Rebuild the join, the findings, Findings.xlsx, and packaging from the raw data already in a run folder, with no sign-in:

```powershell
.\Invoke-PurviewDiscovery.ps1 -ReportOnly -ResumeFolder .\Output\contoso_20261201-0900
```
