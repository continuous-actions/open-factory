# Quickstart

## Prerequisites
- An AI coding tool: Claude Code, Codex, Cursor, Gemini CLI or Copilot.
- `jq` if you install the Claude Code adapter (its hooks use it; the installer stops if it is missing).
- A Rust project. `cargo` is needed for the verification commands, plus the `wasm32-unknown-unknown` target if you build for WASM (`rustup target add wasm32-unknown-unknown`).

## Install
```bash
git clone https://github.com/continuous-actions/open-factory
./open-factory/install.sh --tool auto /path/to/your/rust-project
```
`--tool` takes a comma list of `claude,codex,cursor,gemini,copilot`, or `all`, or `auto` (detects tools on your PATH or existing tool folders, falls back to `claude`).

Always installed: `AGENTS.md`, `.agents/skills/` and `rules-src/`. Per tool:

| Tool | Extra files |
|---|---|
| Claude Code | `CLAUDE.md` (imports `AGENTS.md`), `.claude/` (settings, hooks, agents, skills, rules); adds `.claude/settings.local.json` to `.gitignore` |
| Codex | `.codex/` (agents, hooks config) |
| Cursor | `.cursor/rules/` |
| Gemini CLI | `GEMINI.md`, `.gemini/` |
| Copilot | `.github/agents/`, `.github/instructions/` |

Hook guards are enforced on Claude Code only; for the other tools they are advisory (see [How it works](how-it-works.md#tool-support)). It never overwrites: if a file already exists and differs, the kit's version is written beside it as `<name>.factory-new` and you merge by hand. Re-running is safe.

## First run
```bash
cd /path/to/your/rust-project
claude   # or codex, cursor, gemini, or Copilot in your editor
```
Describe an outcome, not steps: *"Add retry with backoff to the HTTP client in crates/platform. It must not affect crates/core."* The factory will inspect the repo, plan, implement, run the checks, have independent reviewers look at the change and report what it ran and what it could not verify.

## What you should see
- Your tool reads `AGENTS.md` (Claude Code via `CLAUDE.md`, Gemini CLI via `GEMINI.md`), then typically works through the three skills in order: `understand-plan`, `implement-verify`, `audit-deliver`.
- Read-only subagents (researcher, reviewers) are spawned for exploration and review.
- If it writes `unwrap()` in production code, the panic hook flags it right after the edit and it fixes the code.
- On finishing a turn with changed Rust files, `cargo fmt --check` is checked, and a failure is sent back to Claude to fix.
- The final report lists checks as passed with evidence, or marked UNVERIFIED.

## Check it is installed
- Claude Code: run `/hooks` and `/agents`; you should see the three hooks and the eight agents. Ask it to create `.env` with a dummy value; it must be refused.
- Other tools: check that the tool lists the skills from `.agents/skills/` and the agents for its folder. Guards are advisory there.

## Uninstall
Delete what the installer created: `AGENTS.md`, `.agents/`, `rules-src/`, and for the tools you chose `CLAUDE.md` and `.claude/`, `.codex/`, `.cursor/`, `GEMINI.md` and `.gemini/`, and the factory files in `.github/agents/` and `.github/instructions/`. Also delete any `*.factory-new` files and the `.claude/settings.local.json` line added to `.gitignore`.

Next: [How it works](how-it-works.md), then [Running unattended](unattended.md) before leaving it alone.
