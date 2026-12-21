# Changelog

All notable changes to this project are recorded here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project uses
[Semantic Versioning](https://semver.org/).

## [Unreleased]

### Added

- Repository scaffold: folder layout, `VERSION`, `LICENSE`, `.gitignore`, `.gitattributes`, README stub.
- Read-only guardrail test (`tests/ReadOnly.Tests.ps1`) with its allowlist (`tests/allowlist.json`) and AST scanner (`tests/helpers/Guardrails.psm1`).
- No em dash test (`tests/NoEmDash.Tests.ps1`).
- Windows PowerShell 5.1 compatibility test (`tests/Compatibility.Tests.ps1`).
- Test runner (`tests/Invoke-Tests.ps1`) for Pester and PSScriptAnalyzer.
