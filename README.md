# purview-copilot-discovery

Read-only PowerShell discovery for Microsoft Purview, SharePoint Online, Exchange Online, and Entra ID.

> Status: under construction (v0.1.0). Phases 1 to 8 are built: guardrail tests, the shared library and orchestrator, the Licensing (Graph), Purview (Exchange Online and IPPS), and SharePoint Online collectors, the findings engine (`Findings.md`, `Findings.csv`), packaging (`Summary.md`, `Summary.csv`, `ManualSteps.md`, `RunManifest.json`, `Hashes.csv`, and `-Zip`), and the optional, experimental ContentExplorer and ActivityExplorer collectors (`-IncludeContentExplorer`, `-IncludeActivityExplorer`). Documentation is not finished yet.

## What it will do

One command collects what is needed to plan a Purview sensitivity label simplification, a DLP rollout, a SharePoint oversharing cleanup, and a Microsoft 365 Copilot readiness engagement:

```powershell
.\Invoke-PurviewDiscovery.ps1 -TenantName contoso -AdminUpn admin@contoso.com
```

## What it never does

- It never changes tenant state. Tenant cmdlets are limited to the verbs `Get`, `Export`, `Connect`, `Disconnect`, and `Test`, and Graph requests are limited to `GET`. `tests/ReadOnly.Tests.ps1` enforces this on every script in the repo.
- It never sends data anywhere. Output is written to a timestamped folder on the machine that runs it. `Output/` and `Imports/` are gitignored.

## Requirements

- Windows PowerShell 5.1 (not PowerShell 7). The SharePoint Online module is most reliable there.
- Modules (checked during preflight): `ExchangeOnlineManagement` 3.x, `Microsoft.Online.SharePoint.PowerShell`, and the Graph sub-modules `Microsoft.Graph.Authentication`, `Microsoft.Graph.Identity.DirectoryManagement`, `Microsoft.Graph.Users`, `Microsoft.Graph.Groups`.

## Running the tests

The tests need no tenant connection. They require Pester 5 and PSScriptAnalyzer.

```powershell
.\tests\Invoke-Tests.ps1
```

## Data handling

The run folder contains client tenant data. Store it according to the engagement's retention rules and delete it at close-out.

## License

MIT. See `LICENSE`.
