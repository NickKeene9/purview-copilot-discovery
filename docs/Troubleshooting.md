# Troubleshooting

Known problems and their fixes. In every case the run folder keeps what was already collected. Rerun only the section that failed, into the same folder:

```powershell
.\Invoke-PurviewDiscovery.ps1 -TenantName contoso -AdminUpn admin@contoso.com -Section Purview -ResumeFolder .\Output\contoso_20260101-0900
```

Findings, `Summary.md`, `ManualSteps.md`, `RunManifest.json`, and `Hashes.csv` are rebuilt from the whole folder after every rerun.

## Pasting the script prompts for TenantName

**Symptom:** you pasted the contents of `Invoke-PurviewDiscovery.ps1` into a console window, and PowerShell asks for `TenantName` or fails to find `lib\`.

**Cause:** a pasted script has no file path, so it cannot find its own `lib\` and `collectors\` folders.

**Fix:** run it as a file. The script detects a paste and prints these steps:

```powershell
Set-Location C:\Tools\purview-copilot-discovery
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass
.\Invoke-PurviewDiscovery.ps1 -TenantName contoso -AdminUpn admin@contoso.com
```

## Connect-IPPSSession hangs or loops on sign-in

**Symptom:** the Security & Compliance sign-in window never appears, appears again after you sign in, or the console stops at "Signing in to Security and Compliance". The Purview, ContentExplorer, or ActivityExplorer section times out or fails.

**Cause:** a stuck WAM or browser sign-in, usually left over from an earlier session in the same window, or another module's authentication library loaded in the same process. The tool already runs each collector in its own process to avoid the second cause.

**Fix:**

1. Close every PowerShell window and every browser tab that shows a Microsoft sign-in page.
2. Open a new Windows PowerShell 5.1 window and change to the repo folder.
3. Rerun only that section with `-Section <Name> -ResumeFolder <run folder>`. The console prints this exact command when a sign-in fails or a collector times out.
4. If it fails again, add `-BrowserAuth`. That adds `-DisableWAM` to the Exchange and IPPS sign-ins (ExchangeOnlineManagement 3.7 or later), so the sign-in opens in the browser instead.

The default timeout is 30 minutes per collector. A hung sign-in is stopped then, and the section is marked `TimedOut`. To give up sooner, use `-CollectorTimeoutMinutes 10`.

## -Device is not supported on Connect-IPPSSession

**Symptom:** guidance online suggests device code sign-in (`-Device`) for a stuck IPPS sign-in, and it fails with "A parameter cannot be found that matches parameter name 'Device'".

**Cause:** `Connect-IPPSSession` has no `-Device` parameter. Only `Connect-ExchangeOnline` has it.

**Fix:** use `-BrowserAuth` instead, as above. The tool never passes `-Device`, and a test fails if any script does.

## The SharePoint Online module under PowerShell 7

**Symptom:** preflight stops with "This is PowerShell 7.x (Core). Run the discovery from Windows PowerShell 5.1", or, if you run a collector by hand in PowerShell 7, `Connect-SPOService` fails, hangs, or prints assembly load errors.

**Cause:** `Microsoft.Online.SharePoint.PowerShell` is built for Windows PowerShell 5.1. Under PowerShell 7 it needs Windows PowerShell compatibility mode, which is unreliable for sign-in. The tool targets 5.1 for every section so all collectors behave the same way.

**Fix:** open **Windows PowerShell** (`powershell.exe`), not **PowerShell 7** (`pwsh.exe`). Check with:

```powershell
$PSVersionTable.PSVersion
$PSVersionTable.PSEdition
```

The version must be 5.1 and the edition `Desktop`.

## The Graph consent prompt

**Symptom:** the Microsoft Graph sign-in shows "Permissions requested" for Microsoft Graph Command Line Tools, with a checkbox "Consent on behalf of your organization".

**Fix:** do **not** check the box. Accept for your own account only. The scopes are read-only (`Organization.Read.All`, `User.Read.All`, `Group.Read.All`, `Directory.Read.All`), but checking the box leaves a tenant-wide grant in the client tenant, which you would then need to remove at close-out.

If the prompt says an administrator must approve, sign in as a Global Administrator for the Licensing section, or have an administrator approve the request for your account. See [Roles.md](Roles.md).

## Execution policy and Unblock-File

**Symptom:** "running scripts is disabled on this system", or "The file ... is not digitally signed. You cannot run this script on the current system".

**Cause:** the machine's execution policy, or files downloaded from the internet carry a Mark of the Web, which blocks them under `RemoteSigned`.

**Fix:** set the policy for this window only, then run the script:

```powershell
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass
.\Invoke-PurviewDiscovery.ps1 -TenantName contoso -AdminUpn admin@contoso.com
```

`-Scope Process` changes nothing outside this window. Preflight then runs `Unblock-File` on every `.ps1` and `.psm1` in the repo, and the orchestrator starts each collector with `-ExecutionPolicy Bypass`. If your organization enforces execution policy through Group Policy, `-Scope Process` cannot override it: run from a machine where it can, or ask for an exception.

## Findings.xlsx is missing

`Findings.xlsx` needs the ImportExcel module. It is optional: without it the run still writes `Findings.md`, `Findings.csv`, and `findings\<RuleId>.csv`, and warns once with the install command. ImportExcel writes the file itself, so Excel does not need to be installed and no COM is used.

```powershell
Install-Module ImportExcel -Scope CurrentUser
.\Invoke-PurviewDiscovery.ps1 -ReportOnly -ResumeFolder .\Output\contoso_20260101-0900
```

`-ReportOnly` signs in to nothing. It rebuilds the joined site data, the findings, `Findings.xlsx`, the summary, the manifest, and `Hashes.csv` from the raw data already in the folder. If the workbook fails to save, close `Findings.xlsx` in Excel first: Excel locks an open file.

## A check says Not licensed

The tenant does not hold a license for that feature (for example Copilot DLP, auto-labeling, or Teams DLP), so the check did not run. It is not a failure, and the section can still be `Success`. `raw\Licensing\Capabilities.csv` lists each capability, whether the tenant has it, and the service plans that would unlock it, from `rules\license-map.json`. When the Licensing section did not run, the cmdlet is tried anyway, and a "not licensed" style error is recorded as `NotLicensed` with the raw error kept in the status file.

## Rebuild the report after fixing a rule or installing a module

Run `-ReportOnly -ResumeFolder <path>`. The tenant name is taken from the folder; if you also pass `-TenantName` and it does not match, nothing runs (exit code 2).

## An imported report is Unrecognized, or its check stays Not checked

The SharePoint Advanced Management reports are read from `Imports\SharePointAdvancedManagement\` by file name. Open `raw\Imports\ReportFiles.csv`:

- `Unrecognized`: the file name does not say which report it is. Rename it to start with `AnyoneLinks`, `OrganizationLinks`, `ExternalLinks`, `EveryoneGrants`, or `SitePermissions`, then rebuild with `-ReportOnly`.
- `Unsupported`: the file is not CSV. Download it again as CSV.
- A Note that says no site URL column was found: the report's column names differ from `rules\imports-map.json`. Add the URL column's header to `SiteUrl` there.
- `Every site in this report is outside <tenant>.sharepoint.com` in `status\Imports.json`: the file came from another tenant (an easy mistake with several admin sessions open). Delete it, download the report from this tenant, and rebuild.

A check whose report was never saved shows Not checked, not Passed. That is on purpose.

## Other messages

| Message or state | Meaning | Fix |
|---|---|---|
| Preflight failed, exit code 2 | A runtime or module check failed. Nothing was signed in to and no run folder was created. | Fix the items listed above the message. `-InstallMissing` installs missing modules for the current user. |
| `ExchangeOnlineManagement is unsupported ... major version 3` | The tool is tested against the 3.x cmdlet set. | `Install-Module -Name ExchangeOnlineManagement -RequiredVersion <latest 3.x> -Scope CurrentUser` |
| `The Microsoft.Graph sub-modules are installed at different versions` | Mixed Graph versions fail to load together. | Install the same version of all four sub-modules (the message shows the command). Never install the full `Microsoft.Graph` bundle for this tool. |
| `The resume folder belongs to tenant "x", not "y"` | `-ResumeFolder` points at another tenant's run. Nothing was run. | Point at the right folder. Data from two tenants is never mixed. |
| A section is `Partial` | Some data points failed. The rest were saved. Data points that are `NotLicensed` do not make a section `Partial`. | Open `status\<Section>.json` for the failed data points and their errors, fix the cause (often a role), then rerun the section. |
| A section is `TimedOut` | The collector ran past `-CollectorTimeoutMinutes` and was stopped. | Usually a stuck sign-in (see above). For a very large tenant, raise the timeout, for example `-CollectorTimeoutMinutes 90` for SharePoint with `-IncludeOneDrive`. |
| `Signed in to Graph as x, not y` | You picked another account in the Graph prompt. | The data is still read-only. Rerun Licensing and pick the right account if it matters for the record. |
| `Hashes.csv was not written` | Hashing failed after the run. The data is unaffected. | Rerun any one section into the folder to rebuild it. |
| Content explorer queries fail with an access error | The account lacks Content Explorer List Viewer. | Add the role (see [Roles.md](Roles.md)), wait for it to apply, then rerun `-Section ContentExplorer`. |
| `Stopped after N records (-MaxRecords)` | The activity export hit its limit. The CSV holds the first N events. | Export the rest from the Activity explorer portal, or run the collector by hand with a smaller `-Days` window. |
| `The service returned the same page watermark twice` | Activity explorer paging stopped to avoid an endless loop. The export may be incomplete. | Rerun `-Section ActivityExplorer`. If it repeats, export from the portal. |
| The zip does not open on another machine | Windows PowerShell 5.1's `Compress-Archive` writes backslash paths and cannot add files over 2 GB. | Zip the run folder with another tool. `Hashes.csv` still proves the files. |
