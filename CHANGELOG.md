# Changelog

All notable changes to Open Factory are recorded here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses
[Semantic Versioning](https://semver.org/).

## [Unreleased]

### Added
- Checked plans and evidence receipts, adapted from ideas in githubnext/pdd-kit (MIT) (`docs/verification.md`): `scripts/factory-verify.py plan-check` validates factory plans under `docs/plans/` (opt-in: a Scenarios heading; a `# Plan:` title alone is not enough, and other notes are listed as skipped) for exactly one `Status: <value>` line, a glossary with `_Avoid_` words, one evidence tag per scenario, no tagged heading elsewhere and tagged tests that exist. Plans must be plain Markdown read through an allowlist: raw HTML, mid-line comments, link reference definitions, setext headings, character references, `@` look-alikes, lone CR or line-separator characters, and zero-width or bidi characters outside code fail; fences and headings only at column 0, the Scenarios section holds only `###` headings and Given/When/Then prose lines, and `Status:` is its own paragraph, so a renderer cannot show what the checker did not read. `_Avoid_` lists match in any case, split on commas and semicolons and catch simple plurals. Each file reports pass, fail, unchecked or skip, and unchecked is never counted as a pass. `plan-check --receipts` also requires a built plan's receipts to pass and prints each one's command. `receipt record|check` ties a check run to a fingerprint of the working tree (tracked and non-ignored untracked files, submodules and nested repos included; gitignored files are not covered; very large trees are unchecked) so stale runs are not quoted (a staged copy that differs from the file on disk makes it unchecked), prints the recorded command, and `--expect-cmd` rejects a receipt for a stand-in command; `receipt check` exits 0 all pass, 1 any failed, stale or none, 2 unchecked with nothing failed. Commands, receipts and `@test` paths use the project root, so a kit installed in a sub-folder of a bigger repo works. Receipts are not tamper-proof (see Limits in the doc). `factory-check.sh` gains a `plans` step. New skills `write-plan` and `attack-verify` (two attackers, same-round pass rule, cheat catalogue in `attack-verify/cheats.md`); `audit-deliver` re-records every receipt a plan cites after marking it built. `factory-skills.py rules` fails when a key skill rule (`tests/skills/must-keep.json`) is deleted, moved to another file or left only in an HTML comment, a code fence or a link reference definition; each rule names its file and each pattern runs under a time limit. Upgrade: a note already in `docs/plans/` with a Scenarios heading is now checked as a plan and fails the gate until it follows the grammar; move notes that are not factory plans out of `docs/plans/` to skip them.
- Harness pruning (`docs/harness-pruning.md`): `factory-skills.py lint` warns on emphatic boosters and re-check rituals; `factory-run.sh` tells the agent its real limits and asks for a "Harness problems" section.
- Layered agent security (`docs/security.md`): risk tiers (`scripts/risk-tier.sh`, used by `audit-deliver` and `land-pr`), opt-in reviewer trust ledger with shadow mode, red-team suite and sampling (`scripts/reviewer-trust.sh`, `evals/redteam/`), and an opt-in tamper-evident JSONL audit log with an insider-risk report (`.claude/hooks/audit-log.sh`, `scripts/audit-report.sh`, `factory-guard.sh <tool> audit`). Sandbox fragment now denies writes to guard paths.
- Stack-aware gate: `scripts/factory-stack.sh` detects Node, Python, Go, Maven and Gradle projects, `factory-check.sh` runs them and says `NOTHING CHECKED` instead of a false `ok` (`--require-checks` fails on it). Language-neutral `AGENTS.md`.
- Parallel lanes (`scripts/factory-lanes.sh`, `fan-out` skill): one worktree per lane, machine-checked file ownership, ordered merge.
- Headless runner `scripts/factory-run.sh` for Claude Code, Codex and Gemini CLI: caps, timeout, optional plan approval, run record with usage, audit lines.
- Fixed: `scripts/audit-report.sh` blanked fields in `--json` output (jq regex); audit hook records `cwd`.

Everything merged so far ships in 0.1.0: the v0.1.0 tag has not been pushed, so these changes belong in 0.1.0, not a 0.2.0.

## [0.1.0] - 2026-12-05

First release. Open Factory is a plug-and-play autonomous software factory kit for Rust/WASM projects.

### Added
- Installer manifest (`.open-factory/manifest.json`), update that keeps your edits, `--uninstall`/`-Uninstall`, and opt-in `--workflow`/`-Workflow` for the issue-to-PR workflow, in both installers (#33).
- Hook guards for Codex, Cursor, Gemini CLI and Copilot via `.agents/hooks/factory-guard.sh` (#51); `scripts/factory-check.sh`, a tool-neutral gate with `--all`, `--staged`, `--changed [BASE]` and `--install-hook`, and `OPEN_FACTORY_DIFF_BASE` for the panic hook (#58, #65). A `// factory:allow-panic` marker now needs a reason.
- Fail-closed guards: `onFailure: block` on the secret guard (Claude Code 2.1.295+), `|| exit 2` for Codex and Gemini; `examples/` is exempt from the panic check only inside a crate (#37).
- `land-pr` and `address-review` no longer check a PR head out in place. `scripts/pr-guard-paths.sh` lists changed paths from git (both sides of renames) and stops self-merge of PRs touching hooks, guard scripts, CI, agent instructions, tool configs, symlinks or submodules; fork PRs are never pushed to (#79). On the plugin route the script is not installed: commit `scripts/pr-guard-paths.sh` to the default branch, or `land-pr` stops at the gate.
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

- An eval harness that measures kit uplift (#53).
- Run evidence: `audit-deliver` writes `.factory/runs/*.json` and a PR "Run evidence" section; review depth scales with diff size and reports usage (#31, #32).
- Runbooks (prompting, troubleshooting, reviewing a PR, overnight checklist) and a non-developer quickstart (#49, #55).
- Skills: orientation, test-first, `debug-incident` and `address-review` (#45); examples synced with the kit and a drift guard (#57, #60).
- The installer works in repos that already have `CLAUDE.md`, `AGENTS.md`, `GEMINI.md` or `.claude/settings.json`: it merges settings, links the kit contract, warns loudly when it cannot, and is idempotent (#47).
- Codex `xhigh` effort, manual-only `land-pr` for Codex, and a CI check that generated adapters parse (#48).
- The `fmt-check` Stop hook runs `cargo test` by default, scoped to the changed crates and the workspace crates that depend on them. It has a 300 s cap, blocks once with guidance on a timeout, stops blocking after 3 blocks, and can be turned off with `OPEN_FACTORY_STOP_CHECKS=none` (#59, #62).

- Unattended runs: an explicit headless contract in `AGENTS.md` and the skills (#72); a sandbox settings example with network allowlist and write limits (#74); `land-pr` CI approval guidance (separate approver identity, two-ruleset bypass, merge queue as a merge method only) and a `pr-reviewer` limited to `gh pr view|diff|checks` by a frontmatter hook on Claude Code (#78).
- Claude Code plugin: a model-invocable `open-factory:contract` skill carries the engineering contract, and plugin skills are namespaced with `open-factory:` (#75).
- Generator: a strict stdlib frontmatter parser with file:line errors, and per-tool "Tool limits." wording in generated prompts (#77). Run evidence and size-scaled review depth (#71); docs refresh and use-with notes (#70).

- `scripts/safe-merge.sh`: merges a PR only when its head contains current base, CI ran on that exact head and is green; the squash merge is pinned to the head SHA and carries no footer. Tested against a stub `gh`.

### Changed
- Dogfood fixes: the wasm check applies only to wasm-targeting repos, delivery without a GitHub remote is defined, there is a no-subagent fallback, pushing a feature branch and opening a draft PR are pre-authorized, and `install.sh` prints the next step (#56).
- One source per install: Claude-only installs get `.claude/skills` and `.claude/rules` only; other tools get `.agents/skills`, and Codex and Gemini also get `rules-src` (#59).
- A missing `jq` now blocks `rust-panic-check` (exit 2) and warns in `fmt-check` (#56).

### Security
- The `.env` rule and the secret-guard message no longer invite a bypass: the user handles `.env` themselves (#55).
- Deny rules cover nested `.env`, `.env.*` and `.envrc`; the secret guard also checks Grep paths and protects its own files (#38). (Superseded in the next release: the deny rules now name the real secret files so `.env.example` stays readable.)

- Security audit fixes (#66): the installer refuses to write through symlinks that leave the target, settings merges ignore decoy matchers and warn on `disableAllHooks`, the Stop-hook block counter lives in an owner-only directory, hook command quoting is hardened, and the Grep `glob` argument is checked for secret files. The multi-tool hook wrapper also guards shell commands and globs (#67), and hooks fail closed (#73).

### Fixed
- Hooks are diff-aware: `rust-panic-check` and `fmt-check` only flag lines changed since HEAD (`OPEN_FACTORY_FULL_SCAN=1` restores whole-file checks) (#24).
- `secret-guard` also checks Bash command words, blocks private keys and credential files, resolves symlinks, and `.env.example` is no longer denied by `permissions.deny`.
- Hook bugs in `secret-guard`, `rust-panic-check` and `fmt-check` (#6).
- Remaining secret-guard and rust-panic-check gaps (#9).

[0.1.0]: https://github.com/continuous-actions/open-factory/releases/tag/v0.1.0
