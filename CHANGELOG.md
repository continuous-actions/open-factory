# Changelog

All notable changes to Open Factory are recorded here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses
[Semantic Versioning](https://semver.org/).

## [Unreleased]

### Added
- Hook guards for Codex, Cursor, Gemini CLI and Copilot via `.agents/hooks/factory-guard.sh` (#51).
- `scripts/factory-check.sh`: tool-neutral gate with `--all` (full scan), `--staged`, `--changed [BASE]` for repos with old panics, `--install-hook`; `OPEN_FACTORY_DIFF_BASE` for the panic hook (#58, #65).

### Changed
- A `// factory:allow-panic` marker now needs a reason (#58).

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

- Windows installer (`install.ps1`) and CI job (#8).
- README rewrite with a software-factory explainer, diagrams, colour banner and agent avatars (#10, #14, #15, #41, #42, #44).
- Universal design: `AGENTS.md` canonical, with thin adapters for Claude Code, Codex, Cursor, Gemini CLI and Copilot (#12). Tool limits are emitted for Gemini and Copilot agents (#39, #43).

### Security
- Deny rules cover nested `.env`, `.env.*` and `.envrc`; the secret guard also checks Grep paths and protects its own files (#38). (Superseded in the next release: the deny rules now name the real secret files so `.env.example` stays readable.)

### Fixed
- Hooks are diff-aware: `rust-panic-check` and `fmt-check` only flag lines changed since HEAD (`OPEN_FACTORY_FULL_SCAN=1` restores whole-file checks) (#24).
- `secret-guard` also checks Bash command words, blocks private keys and credential files, resolves symlinks, and `.env.example` is no longer denied by `permissions.deny`.
- Hook bugs in `secret-guard`, `rust-panic-check` and `fmt-check` (#6).
- Remaining secret-guard and rust-panic-check gaps (#9).

[0.1.0]: https://github.com/continuous-actions/open-factory/releases/tag/v0.1.0
