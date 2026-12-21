# Build prompt for Claude Code

Paste the section below into Claude Code from an empty folder that contains CLAUDE.md. Answer its questions, then let it work one phase at a time.

---

Build the `purview-copilot-discovery` repository described in CLAUDE.md. Read CLAUDE.md in full first and follow every rule in it, especially: read-only only, no client data, no em dashes, Windows PowerShell 5.1, and one child process per module family.

Work in the phases below. At the end of each phase, run the Pester tests and PSScriptAnalyzer, show me a short summary of what was built and any `# VERIFY:` items, then stop and wait for me before starting the next phase. I do not have a tenant connected in this environment, so test with mocks and the contoso fixtures only.

**Phase 1: Scaffold and guardrails**
- Create the repo layout, `.gitignore`, `VERSION` (0.1.0), `LICENSE` (MIT), `CHANGELOG.md`, and a README stub.
- Write `tests\ReadOnly.Tests.ps1`, `tests\allowlist.json`, and `tests\NoEmDash.Tests.ps1` first, so every later phase is checked against them.
- Initialize git and make the first commit.

**Phase 2: Common library, preflight, orchestrator**
- `lib\Common.psm1` with the helpers in CLAUDE.md, including `Invoke-DataPoint` and `Get-LabelPathMap`, plus `tests\Common.Tests.ps1`.
- `lib\Preflight.ps1`: PS 5.1 check, pasted-script detection, module checks with `-InstallMissing`, `Unblock-File`, role and sign-in notice.
- `Invoke-PurviewDiscovery.ps1`: parameters, run folder creation, child process launch with timeout, status collection, `-Section` and `-ResumeFolder`. Use a stub collector that writes a fake status file to prove the orchestration works.

**Phase 3: Licensing collector (Graph)**
- All files listed under Licensing in CLAUDE.md, including direct vs group assignment and the generated dynamic group rule.
- Contoso fixtures for every output file.

**Phase 4: Purview collector (Exchange + IPPS)**
- All files listed under Purview, with defensive parsing of LabelActions, Settings, and DLP rule conditions, and full raw JSON exports.
- The DLP-to-label reference check and the legacy owner entry flag.
- Fixtures, including duplicate sub-label names under different parents.

**Phase 5: SharePoint collector (SPO)**
- All files listed under SharePoint, including `-IncludeOneDrive` and the summary file.
- Fixtures.

**Phase 6: Findings engine**
- `rules\findings.json` with every initial rule from CLAUDE.md, `lib\Checks.ps1`, and `lib\Findings.psm1` (safe evaluation, no Invoke-Expression).
- `Findings.md` and `Findings.csv` output.
- `tests\Findings.Tests.ps1`: each rule gets one fixture that fires it and one that does not.

**Phase 7: Packaging**
- `Summary.md`, `Summary.csv`, `ManualSteps.md` from the template, `RunManifest.json`, `Hashes.csv`, and `-Zip`.
- Make sure findings and packaging rebuild correctly after a `-Section -ResumeFolder` rerun.

**Phase 8: Optional collectors**
- ContentExplorer and ActivityExplorer behind their switches, marked experimental, with every uncertain parameter or property marked `# VERIFY:`.

**Phase 9: Docs and release prep**
- Finish the README, `docs\Troubleshooting.md`, `docs\Roles.md`, `docs\Output.md`, and `docs\AddingRules.md`.
- Final pass: all tests green, PSScriptAnalyzer clean, a repo-wide search for U+2014 returns nothing, and no real tenant data anywhere in the repo.
- Give me a first-run checklist for my first live tenant: which `# VERIFY:` items to check, and what to compare in the output.

Before you push to GitHub, ask me for the remote and confirm. Do not push without my go-ahead.
