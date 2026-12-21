# Discovery summary: contoso

Generated 2026-12-02 14:21:05 UTC from the files in this run folder. The discovery was read-only: nothing was changed in the tenant, and nothing left this machine.

This folder contains client data. Store it per the engagement retention rules and delete it at close-out.

## Run

| Item | Value |
|---|---|
| Tenant | contoso |
| Run ID | 11111111-2222-4333-8444-555555555555 |
| Run folder | contoso\_20261201-0900 |
| First started (UTC) | 2026-12-01 09:00:00 |
| Last finished (UTC) | 2026-12-02 14:21:00 |
| Invocations | 2 |
| Operator | admin@contoso.com |
| Machine | WS-CONTOSO-01 |
| PowerShell | 5.1.26100.2161 (Desktop) |
| Tool version | 0.1.0 |
| Summary generated (UTC) | 2026-12-02 14:21:05 |

## Sections

| Section | Result | Finished (UTC) | Data points | Failed | Note |
|---|---|---|---|---|---|
| Licensing | Success | 2026-12-01 09:01:40 | 8 | 0 |  |
| Purview | Success | 2026-12-01 09:08:20 | 14 | 0 |  |
| SharePoint | Success | 2026-12-01 09:12:05 | 3 | 0 |  |
| ContentExplorer | Success | 2026-12-02 14:20:40 | 1 | 0 |  |
| ActivityExplorer | Not run |  |  |  | Optional. Not requested. |

Every section that was run succeeded.

## Key counts

| Item | Count | Source | Note |
|---|---|---|---|
| Labels | 12 | raw\\Purview\\Labels.csv |  |
| Label policies | 2 | raw\\Purview\\LabelPolicies.csv |  |
| DLP policies | 3 | raw\\Purview\\DlpPolicies.csv |  |
| DLP rules | 5 | raw\\Purview\\DlpRules.csv |  |
| Sites | 10 | raw\\SharePoint\\SPOSites.csv |  |
| Copilot users | 4 | raw\\Licensing\\CopilotUsers.csv |  |
| Purview Suite users | 3 | raw\\Licensing\\PurviewSuiteUsers.csv |  |

## Findings

| Status | Count |
|---|---|
| High | 13 |
| Medium | 13 |
| Low | 5 |
| Info | 6 |
| Not licensed | 0 |
| Not checked | 0 |
| Passed | 13 |

Findings.xlsx is the remediation tracker: issues with the fix, effort, owner, and status, plus the full evidence, the checks that passed, and the checks that did not run. Findings.md is a short read of the same results. Findings.csv and the findings folder hold every field as CSV.

## Files in this folder

- `Findings.md`, `Findings.csv`: findings from `rules\findings.json`.
- `ManualSteps.md`: portal-only exports to collect by hand, and where to save each one in `Imports\`.
- `RunManifest.json`: tool version, run ID, operator, machine, PowerShell and module versions, parameters, and section results for every invocation.
- `Hashes.csv`: SHA-256 of every file in this folder, taken at the end of the newest invocation. Rerunning a section rebuilds it.
- `raw\<Section>\`: the collected data, as CSV and full JSON.
- `status\`: one status file per section, plus `Run.json`.
- `logs\`: transcripts.

