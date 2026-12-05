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
`--tool` takes a comma list of `claude,codex,cursor,gemini,copilot`, or `all`, or `auto` (detects `claude`, `codex`, `cursor` and `gemini` on your PATH or as existing folders, and Copilot by an existing `.github/instructions/`; falls back to `claude`).

Always installed: `AGENTS.md`. Every other file has a single copy per tool: `.agents/skills/` for tools other than Claude Code, and `rules-src/` for Codex and Gemini. Per tool:

| Tool | Extra files |
|---|---|
| Claude Code | `CLAUDE.md` (imports `AGENTS.md`), `.claude/` (settings, hooks, agents, skills, rules); adds `.claude/settings.local.json` to `.gitignore` |
| Codex | `.codex/agents/` (agent TOML files) |
| Cursor | `.cursor/rules/`, `.cursor/agents/` |
| Gemini CLI | `GEMINI.md`, `.gemini/` |
| Copilot | `.github/agents/`, `.github/instructions/` |

Hook guards are enforced on Claude Code only; for the other tools they are advisory (see [How it works](how-it-works.md#tool-support)). It never overwrites: if a file already exists and differs, the kit's version is written beside it as `<name>.factory-new` and you merge by hand. Re-running is safe.

**Windows (PowerShell):** `git clone https://github.com/continuous-actions/open-factory`, then `powershell -ExecutionPolicy Bypass -File .\open-factory\install.ps1 C:\path\to\your\rust-project [-Tool claude,codex,cursor,gemini,copilot|all|auto]`. It behaves like `install.sh`. The hooks run through Git Bash and use `jq`, so install Git for Windows and `winget install jqlang.jq` (needed for the Claude tool and for the Codex, Cursor, Gemini and Copilot hook guards).

## First run
```bash
cd /path/to/your/rust-project
claude   # or codex, cursor, gemini, or Copilot in your editor
```
Describe an outcome, not steps: *"Add retry with backoff to the HTTP client in crates/platform. It must not affect crates/core."* The factory will inspect the repo, plan, implement, run the checks, have independent reviewers look at the change and report what it ran and what it could not verify.

## What you should see
- Your tool reads `AGENTS.md` (Claude Code via `CLAUDE.md`, Gemini CLI via `GEMINI.md`), then typically works through the three skills in order: `understand-plan`, `implement-verify`, `audit-deliver`.
- Read-only subagents (researcher, reviewers) are spawned for exploration and review.
- On Claude Code: if it writes `unwrap()` in production code, the panic hook flags it right after the edit and it fixes the code. On finishing a turn with changed Rust files, `cargo fmt --check` runs and a failure is sent back to fix. Other tools have these rules as written instructions only.
- The final report lists checks as passed with evidence, or marked UNVERIFIED.

## Check it is installed
- Claude Code: run `/hooks` and `/agents`; you should see the three hooks and the eight agents. Ask it to create `.env` with a dummy value; it must be refused.
- Other tools: check that the tool lists the skills from `.agents/skills/` (and agents in `.cursor/agents`, `.codex/agents`, `.gemini/agents` or `.github/agents`). Guards are advisory there.

## Uninstall
Delete only what the installer printed as `installed`, never what it printed as `kept existing`: your tool folders (`.codex/`, `.cursor/`, `.gemini/`, `.claude/`) and `AGENTS.md` may hold your own files. The factory files are:

- `AGENTS.md`, plus for non-Claude tools `rules-src/` (Codex, Gemini) and the six skills in `.agents/skills/` (`understand-plan`, `implement-verify`, `audit-deliver`, `debug-incident`, `address-review`, `land-pr`)
- Claude Code: `CLAUDE.md`, `.claude/settings.json`, `.claude/hooks/` (three scripts), the eight agents, six skills and two rules under `.claude/`, plus the `.claude/settings.local.json` line in `.gitignore`
- Codex: the eight files in `.codex/agents/`
- Cursor: the two files in `.cursor/rules/` and the eight files in `.cursor/agents/`
- Gemini CLI: `GEMINI.md` and the eight files in `.gemini/agents/`
- Copilot: the eight `*.agent.md` files in `.github/agents/` and two `*.instructions.md` files in `.github/instructions/`
- Any `*.factory-new` files

Next: [How it works](how-it-works.md), then [Running unattended](unattended.md) before leaving it alone.
