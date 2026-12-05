# Changelog

All notable changes to Open Factory are recorded here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses
[Semantic Versioning](https://semver.org/).

## [Unreleased]

### Pending (move into the release when merged)
- Windows installer (`install.ps1`) and CI job (#8).
- README rewrite with a software-factory explainer and diagrams (#10).
- Universal design: `AGENTS.md` canonical, with thin adapters for Claude Code, Codex, Cursor, Gemini CLI and Copilot (#12).
- Security: deny rules cover nested `.env`, `.env.*`, `.envrc`; secret guard also checks Grep paths (#38). Note: `**/.env.*` also denies nested `.env.example`; edit those by hand.

## [0.1.0] - 2026-12-05

First release. Open Factory is a plug-and-play autonomous software factory kit for Rust/WASM projects.

### Added
- Core kit (#1): `CLAUDE.md` operating rules, specialist subagents, the `understand-plan`, `implement-verify`, `audit-deliver` and `land-pr` skills, path-scoped rules, guard hooks (`secret-guard`, `rust-panic-check`, `fmt-check`), and `install.sh`.
- Continuous integration (#2) that validates the kit and tests the installer in a temporary Rust workspace.
- `task-board` example Rust/WASM workspace (#3).
- User documentation: quickstart, how it works, customizing, unattended use and comparison (#4).
- Fixture-based tests for the hooks (#5).
- Claude Code plugin packaging with a plugin manifest and marketplace entry (#7).
- Read-only `pr-reviewer` and `dependency-scout` agents (#1).

### Fixed
- Hook bugs in `secret-guard`, `rust-panic-check` and `fmt-check` (#6).
- Remaining secret-guard and rust-panic-check gaps (#9).

[0.1.0]: https://github.com/continuous-actions/open-factory/releases/tag/v0.1.0
