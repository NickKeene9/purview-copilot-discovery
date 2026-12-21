# Adding rules

Findings are data. `lib\Findings.psm1` reads `rules\findings.json` and evaluates each rule against the CSV files under the run folder's `raw\` folder. A new rule needs no change to any collector, and no text in a rule is ever run.

## Rule schema

```json
{
  "id": "SPO-002",
  "title": "Tenant sharing allows Anyone links",
  "severity": "High",
  "source": "SharePoint/SPOTenant.csv",
  "check": "SharingCapability -eq 'ExternalUserAndGuestSharing'",
  "evidence": [ "SharingCapability", "OneDriveSharingCapability" ],
  "impact": "Files and folders can be shared with links that need no sign-in...",
  "recommendation": "Lower tenant sharing to New and existing guests...: Set-SPOTenant -SharingCapability ExternalUserSharingOnly",
  "phase": "SharePoint oversharing cleanup: tenant sharing settings"
}
```

| Field | Required | Meaning |
|---|---|---|
| `id` | Yes | Unique, `<AREA>-<NNN>`: `LIC`, `AUD`, `LBL`, `DLP`, `SPO`, or a new area. Never reuse a retired ID. |
| `title` | Yes | One line that states the problem, as it reads when the finding fires. |
| `severity` | Yes | `High`, `Medium`, `Low`, or `Info`. |
| `source` | Yes | `<Section>/<File>.csv`, relative to `raw\`. A `function` rule may list several. Paths outside `raw\`, or that are not `.csv`, are refused. |
| `check` | One of `check` or `function` | A simple expression (grammar below). |
| `function` | One of `check` or `function` | The name of a named check in `lib\Checks.ps1`, for logic an expression cannot express. |
| `match` | No | `any` (default): fires when at least one row matches. `none`: fires when no row matches. With `none` and no `check`, the rule fires when the file has no rows. |
| `evidence` | No | Columns to show for each matching row. Default: the columns the check reads. |
| `optionalColumns` | No | Columns that may be missing from the file, for example a location column that only appears when some policy uses it. Any other column a check reads must exist, or the rule reports `Error` instead of silently not firing. |
| `parameters` | No | An object passed to a `function` rule, for example `{ "maxPublishedLabels": 4 }`. |
| `impact` | Yes | What goes wrong for the client if this is left as is. |
| `recommendation` | Yes | What to do. It may name a change cmdlet as advice for the operator. The engine never runs it. |
| `phase` | Yes | Where it fits in the engagement plan, for example `Taxonomy step 7`. |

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

Use a named check when a rule needs several files, a computed value, or a pattern list. Existing ones: `Test-PurviewSuiteSeatMismatch`, `Test-PublishedLabelCount`, `Test-DefaultSubLabel`, `Test-HighlyConfidentialIndividualAccess`, `Test-DlpIncidentReportContent`, `Test-SensitiveSiteExternalSharing`.

To add one, in `lib\Checks.ps1`:

1. Write a `Test-<Name>` function with comment-based help. It takes `-Sources` (a hashtable from each source name to an object with `Rows` and `Columns`) and `-Parameters` (the rule's `parameters`, or null). Read rows with `Get-CheckSourceRow`, which throws if a required column is missing. Return `Get-CheckOutcome -Fired <bool> -Evidence <lines> -Detail <one line>`.
2. Add the name to `Get-CheckFunctionName`.
3. Add a literal case to the switch in `Get-NamedCheckOutcome`. The engine calls checks only through that switch, so a rule cannot name any other command, and the read-only scan sees every call.

A named check reads the CSV rows it is given and nothing else. It must not call a tenant cmdlet, read files itself, or build a script block from rule text. `tests\ReadOnly.Tests.ps1` scans `lib\Checks.ps1` like every other script.

## Fixtures and tests

Every rule must fire in at least one scenario and stay quiet in at least one. `tests\Findings.Tests.ps1` runs every rule against three fictional run folders:

| Scenario | Folder | Purpose |
|---|---|---|
| `contoso` | `tests\fixtures\contoso\raw\` | The collector fixtures, with many findings |
| `remediated` | `tests\fixtures\findings\remediated\raw\` | A cleaned-up tenant: almost nothing fires |
| `unconfigured` | `tests\fixtures\findings\unconfigured\raw\` | A tenant with no Purview configuration |

Fixture data uses the fictional tenant `contoso` and fictional names only. Never copy rows from a real run folder, even with names changed: GUIDs, counts, and site URLs from a real tenant are client data.

Steps for a new rule:

1. Add the rule to `rules\findings.json`.
2. Make it fire in one scenario and stay quiet in another. Edit the fixture CSVs, or add rows. Keep the column set of each file as the collector writes it.
   - If you change a file under `tests\fixtures\contoso\raw\`, the collector golden tests compare against it too. Change the collector fake data (`tests\fixtures\graph`, `exchange`, or `sharepoint`) so the collector still produces the same file, or put the change in `remediated` or `unconfigured` instead.
3. Add the rule ID to the scenario lists in `$script:ExpectedFired` in `tests\Findings.Tests.ps1`.
4. For a named check, add unit tests next to the existing ones in the same file: a case that fires, one that does not, and one with a missing column (which must report `Error`).
5. Regenerate the expected contoso reports, then read the diff line by line before you commit:

   ```powershell
   Import-Module .\lib\Common.psm1 -Force
   Import-Module .\lib\Findings.psm1 -Force
   $run = Join-Path -Path $env:TEMP -ChildPath 'contoso-findings'
   Remove-Item -LiteralPath $run -Recurse -Force -ErrorAction SilentlyContinue
   New-Item -ItemType Directory -Path $run | Out-Null
   Copy-Item -LiteralPath .\tests\fixtures\contoso\raw -Destination $run -Recurse
   $results = Export-FindingReport -RunFolder $run -TenantName contoso
   $markdown = ConvertTo-FindingMarkdown -Results $results -TenantName contoso -TemplatePath .\templates\Findings.md.template -GeneratedUtc '2026-12-01T00:00:00Z'
   $expected = (Resolve-Path -LiteralPath .\tests\fixtures\findings\expected\contoso).Path
   [System.IO.File]::WriteAllText((Join-Path -Path $expected -ChildPath 'Findings.md'), $markdown.TrimEnd() + "`n")
   Copy-Item -LiteralPath (Join-Path -Path $run -ChildPath 'Findings.csv') -Destination $expected -Force
   ```

6. If the rule fires for contoso, the packaging golden files change too, because `Summary.md` counts findings by severity. Regenerate them, and update the total in the `Get-FindingSeverityCount` test in `tests\Package.Tests.ps1`:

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
