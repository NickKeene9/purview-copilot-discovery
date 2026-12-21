# purview-copilot-discovery

Read-only PowerShell discovery for Microsoft Purview, SharePoint Online, Exchange Online, and Entra ID.

One command collects what is needed to plan a Purview sensitivity label simplification, a DLP rollout, a SharePoint oversharing cleanup, and a Microsoft 365 Copilot readiness engagement. It then evaluates 31 findings rules against the data and packages everything into one timestamped folder.

```powershell
.\Invoke-PurviewDiscovery.ps1 -TenantName contoso -AdminUpn admin@contoso.com
```

> Status: v0.1.0, not yet run against a live tenant. Every cmdlet parameter and property path that has not been confirmed against a real tenant is marked `# VERIFY:` in the code. Check them on the first run with [docs/FirstRun.md](docs/FirstRun.md).

## What it does

| Section | Signs in to | Collects |
|---|---|---|
| Licensing | Microsoft Graph (read scopes only) | SKUs and service plans, Copilot and Purview Suite users with how each license is assigned (direct or by group), Entra ID P1 and P2, a ready-to-paste dynamic group rule, tenant ID and domains |
| Purview | Exchange Online, then Security & Compliance | Labels (with paths, encryption, and markings), label policies and their settings, DLP policies and rules (and which rules reference labels), auto-labeling policies and rules, custom sensitive information types, retention policies and rules, audit and IRM configuration, mail-enabled security groups |
| SharePoint | SharePoint Online admin | Tenant sharing and label settings, every site with owner, sharing, label, storage, and last change, and a summary |
| ContentExplorer (optional, experimental) | Security & Compliance | Labelled item counts by label and workload |
| ActivityExplorer (optional, experimental) | Security & Compliance | Label applied, changed, and removed events over the last 30 days |

After the collectors it writes:

- `Findings.xlsx`: the remediation tracker. 50 rules (licensing, audit, labels, DLP, SharePoint, retention, identity) in plain language: what we found, why it matters, the fix, effort, and columns for owner, status, and notes, plus every evidence item, the checks that passed, and the checks that did not run. Needs the optional ImportExcel module (no Excel, no COM).
- `Findings-Client.xlsx`: the same workbook for the client's IT contact, with a short cover sheet and no fix commands or rule IDs.
- SharePoint Advanced Management reports you download into `Imports\SharePointAdvancedManagement\` (see `ManualSteps.md`) are read on the next run or `-ReportOnly`, and add checks for sites shared with Everyone, Anyone links, and organization-wide links. A report from another tenant is refused.
- `Findings.md`: a short read of the same results. `Findings.csv` and `findings\<RuleId>.csv`: every field and every evidence item as CSV.
- Checks for a feature the tenant is not licensed for report **Not licensed**, with the license that would unlock it, never a failure.
- `Summary.md` and `Summary.csv`: section results, key counts, finding counts, and the rerun command for anything that did not succeed.
- `ManualSteps.md`: the portal-only items, and where to save each export.
- `RunManifest.json` and `Hashes.csv`: tool and module versions, parameters, and the SHA-256 of every file, so the folder can serve as timestamped evidence.

## What it never does

- **It never changes tenant state.** Tenant cmdlets are limited to the verbs `Get`, `Export`, `Connect`, `Disconnect`, and `Test`, and every Graph request is a `GET`. The operator usually signs in as a Global Administrator, so the code enforces this itself: `tests\ReadOnly.Tests.ps1` parses every script in the repo and fails on any other tenant verb, any non-GET Graph request, `Invoke-Expression`, or `-Device` on `Connect-IPPSSession`. The findings may show a change cmdlet as advice (the Command column). The tool never runs one.
- **It never sends data anywhere.** Output is written only to a folder on the machine that runs it. There is no telemetry and no upload.
- **It never leaves a tenant-wide consent grant**, as long as you leave "Consent on behalf of your organization" unchecked in the Graph prompt (see [Roles](docs/Roles.md)). The Graph token stays in the collector process and is not cached.

## Requirements

- **Windows PowerShell 5.1** (`powershell.exe`), not PowerShell 7. The SharePoint Online module is most reliable there, and preflight stops on any other version.
- Modules, checked by preflight (install them with `-InstallMissing`, for the current user only):
  - `ExchangeOnlineManagement` 3.x (3.7 or later for `-BrowserAuth`)
  - `Microsoft.Online.SharePoint.PowerShell`
  - `Microsoft.Graph.Authentication`, `Microsoft.Graph.Identity.DirectoryManagement`, `Microsoft.Graph.Users`, `Microsoft.Graph.Groups`, 2.x, all at the same version. Only these sub-modules, never the full `Microsoft.Graph` bundle.
- Optional: `ImportExcel`, for `Findings.xlsx`. Without it the run still writes every CSV and `Findings.md`, and warns once with the install command. `-InstallMissing` installs it too.
- An admin account. Global Administrator covers every core section. See [docs/Roles.md](docs/Roles.md) for least-privilege roles and for the extra role the ContentExplorer collector needs.

## Quick start

1. Download or clone the repo to a folder, for example `C:\Tools\purview-copilot-discovery`.
2. Open **Windows PowerShell** (not PowerShell 7) and run:

   ```powershell
   Set-Location C:\Tools\purview-copilot-discovery
   Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass
   .\Invoke-PurviewDiscovery.ps1 -TenantName contoso -AdminUpn admin@contoso.com -InstallMissing
   ```

   `-Scope Process` applies to this window only. Run the script as a file: pasting it into the console does not work.
3. Preflight checks the runtime and modules, unblocks the repo's scripts, and prints the roles and sign-in prompts to expect. Nothing is signed in to until it passes.
4. Sign in when prompted, with the same admin account each time: Graph, Exchange Online, Security & Compliance, then SharePoint. Each section runs in its own PowerShell process, so each signs in on its own.
5. Open the run folder printed at the end. Read `Summary.md` first, then `Findings.xlsx` (or `Findings.md`), then work through `ManualSteps.md`.

Add the optional collectors with `-IncludeContentExplorer` and `-IncludeActivityExplorer`.

## Parameters

| Parameter | Purpose |
|---|---|
| `-TenantName` (mandatory) | Tenant prefix before `.onmicrosoft.com`, for example `contoso`. Builds the SharePoint admin URL `https://<TenantName>-admin.sharepoint.com`. Optional with `-ReportOnly`. |
| `-AdminUpn` (mandatory) | UPN of the signing-in admin. Passed to the Exchange and IPPS sign-ins to skip the account picker. Not used with `-ReportOnly`. |
| `-OutputRoot` | Parent folder for run folders. Default `<repo>\Output`. The run folder is `<OutputRoot>\<TenantName>_<yyyyMMdd-HHmm>`. |
| `-Section` | Run only these collectors: `Licensing`, `Purview`, `SharePoint`, `ContentExplorer`, `ActivityExplorer`. Used to rerun a failed section. |
| `-ResumeFolder` | Write into an existing run folder instead of creating a new one. Use with `-Section`. The folder must belong to the same tenant. |
| `-IncludeOneDrive` | Include OneDrive personal sites in the SharePoint collector. |
| `-IncludeContentExplorer` | Run the optional, experimental label item count collector. |
| `-IncludeActivityExplorer` | Run the optional, experimental label activity collector (last 30 days). |
| `-BrowserAuth` | Fallback sign-in: adds `-DisableWAM` to the Exchange and IPPS sign-ins and `-UseSystemBrowser $true` to SharePoint. The default is WAM. |
| `-ReportOnly` | With `-ResumeFolder`: sign in to nothing and run no collector. Rebuilds the join, the imported reports, the findings, both workbooks, and packaging from the data already in the folder. The tenant name is read from the folder. |
| `-InstallMissing` | Install missing modules (and the optional ImportExcel) for the current user during preflight. |
| `-Zip` | Zip the run folder after packaging, to `<run folder>.zip` next to it. |
| `-CollectorTimeoutMinutes` | Minutes each collector may run before it is stopped and marked `TimedOut`. Default 30. |

`-CollectorRoot` and `-SkipPreflight` exist for the test suite only. Never use them against a tenant.

Exit codes: `0` every section, the findings, and packaging succeeded; `1` something did not (see `Summary.md`); `2` preflight or input failed before anything ran.

## Output

```
<TenantName>_<yyyyMMdd-HHmm>\
  Summary.md  Summary.csv  Findings.xlsx  Findings-Client.xlsx  Findings.md  Findings.csv  ManualSteps.md
  RunManifest.json  Hashes.csv
  findings\<RuleId>.csv
  raw\Licensing\  raw\Purview\  raw\SharePoint\  raw\Joined\  raw\Imports\  raw\ContentExplorer\  raw\ActivityExplorer\
  status\  logs\  Imports\
```

Every flattened CSV in `raw\` has the full raw cmdlet output as JSON next to it, so nothing is lost if a parser misses a property. Every label reference is written as `Path (guid)`, because sub-label names repeat under different parents. One failed data point never stops the run: it is recorded in `status\<Section>.json` and the section ends `Partial`.

[docs/Output.md](docs/Output.md) describes every file and column.

## Rerunning a section

If a section fails, times out, or ends `Partial`, the console prints the exact command to rerun it. Close every PowerShell window and sign-in tab, open a fresh Windows PowerShell window, and run only that section into the same folder:

```powershell
.\Invoke-PurviewDiscovery.ps1 -TenantName contoso -AdminUpn admin@contoso.com -Section Purview -ResumeFolder .\Output\contoso_20260101-0900
```

Add `-BrowserAuth` if the sign-in window keeps failing. The join, findings, workbook, summary, manual steps, manifest, and hashes are rebuilt from the whole folder after every rerun.

To rebuild only the reports, with no sign-in (for example after saving the SharePoint Advanced Management reports in `Imports\`, after installing ImportExcel, or after a rules change):

```powershell
.\Invoke-PurviewDiscovery.ps1 -ReportOnly -ResumeFolder .\Output\contoso_20260101-0900
``` [docs/Troubleshooting.md](docs/Troubleshooting.md) covers the known problems.

## Optional collectors (experimental)

The ContentExplorer and ActivityExplorer collectors are opt-in and experimental. Their cmdlets (`Export-ContentExplorerData`, `Export-ActivityExplorerData`) have parameters and output shapes that could not be confirmed without a live tenant, and they are marked `# VERIFY:` throughout. Check their output against the portal on the first run. If either does not succeed, `ManualSteps.md` includes the portal steps to collect the same data by hand.

- ContentExplorer needs the Content Explorer List Viewer role, which Global Administrator does not include by default. It asks for counts only and never saves file names.
- ActivityExplorer stops at 200,000 events by default and records that the export is incomplete if it does.

## Roles

Global Administrator covers the core sections. Least-privilege equivalents are Global Reader (Licensing), Global Reader plus Compliance Administrator or a Purview reader role (Purview), SharePoint Administrator (SharePoint), and Content Explorer List Viewer for the ContentExplorer collector. See [docs/Roles.md](docs/Roles.md).

## Data handling

The run folder contains client tenant data: user names, group names, site URLs, label names, and policy settings. The transcripts in `logs\`, the `Imports\` exports, and any zip contain the same.

- Store the run folder according to the engagement's retention rules, and delete it at close-out.
- Move it, or the zip, only to storage the engagement approves.
- `Output/`, `Imports/`, `*.transcript.txt`, `*.zip`, and `*.log` are gitignored. Never commit a run folder, or any part of one, to this or any other repo.

## Documentation

| Document | Contents |
|---|---|
| [docs/Roles.md](docs/Roles.md) | Roles and sign-ins for each section, and the Graph consent prompt |
| [docs/Output.md](docs/Output.md) | Every file and column in the run folder |
| [docs/Troubleshooting.md](docs/Troubleshooting.md) | Known problems and their fixes |
| [docs/AddingRules.md](docs/AddingRules.md) | The findings rule schema, and how to add a rule, fixture, and test |
| [docs/FirstRun.md](docs/FirstRun.md) | Checklist for the first live tenant: what to verify and what to compare |

## Running the tests

The tests need no tenant connection. They use the fictional tenant `contoso`, fake modules, and fixtures. They require Pester 5 and PSScriptAnalyzer.

```powershell
.\tests\Invoke-Tests.ps1
```

The suite runs Pester (read-only scan, em dash scan, Windows PowerShell 5.1 syntax compatibility, unit tests, collector runs against fake modules, findings, packaging, and end-to-end orchestrator runs) and then PSScriptAnalyzer. It exits 0 only when both are clean.

## License

MIT. See `LICENSE`.
