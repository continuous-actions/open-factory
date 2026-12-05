# Quickstart

## Prerequisites
- [Claude Code](https://code.claude.com/docs) installed and signed in.
- `jq` (the hooks and installer use it; the installer stops if it is missing).
- A Rust project. `cargo` is needed for the verification commands, plus the `wasm32-unknown-unknown` target if you build for WASM (`rustup target add wasm32-unknown-unknown`).

## Install
```bash
git clone https://github.com/continuous-actions/open-factory
./open-factory/install.sh /path/to/your/rust-project
```
**Windows (PowerShell):** `git clone https://github.com/continuous-actions/open-factory`, then `powershell -ExecutionPolicy Bypass -File .\open-factory\install.ps1 C:\path\to\your\rust-project [-Tool claude,codex,cursor,gemini,copilot|all|auto]`. It behaves like `install.sh`. For the Claude tool you need `jq` (`winget install jqlang.jq`) and Git for Windows, because the hooks run through Git Bash.

The installer copies `CLAUDE.md`, `.claude/settings.json` and the agents, skills, hooks and rules into your project, and adds `.claude/settings.local.json` to `.gitignore`. It never overwrites: if a file already exists and differs, the kit's version is written beside it as `<name>.factory-new` and you merge by hand. Re-running is safe.

## First run
```bash
cd /path/to/your/rust-project
claude
```
Describe an outcome, not steps: *"Add retry with backoff to the HTTP client in crates/platform. It must not affect crates/core."* The factory will inspect the repo, plan, implement, run the checks, have independent reviewers look at the change and report what it ran and what it could not verify.

## What you should see
- Claude reads `CLAUDE.md`, then typically works through the three skills in order: `understand-plan`, `implement-verify`, `audit-deliver`.
- Read-only subagents (researcher, reviewers) are spawned for exploration and review.
- If it writes `unwrap()` in production code, the panic hook flags it right after the edit and it fixes the code.
- On finishing a turn with changed Rust files, `cargo fmt --check` is checked, and a failure is sent back to Claude to fix.
- The final report lists checks as passed with evidence, or marked UNVERIFIED.

## Check it is installed
- Run `/hooks` and `/agents` inside Claude Code; you should see the three hooks and the eight agents.
- Ask Claude to create `.env` with a dummy value. It must be refused.

## Uninstall
Delete the files the installer created under `.claude/`, `CLAUDE.md` and any `*.factory-new` files, and remove the `.claude/settings.local.json` line it added to `.gitignore`.

Next: [How it works](how-it-works.md), then [Running unattended](unattended.md) before leaving it alone.
