# Quickstart

## Prerequisites
- An AI coding tool: Claude Code, Codex, Cursor, Gemini CLI or Copilot.
- `jq`: the hook guards on every tool and `scripts/factory-check.sh` need it. The installer stops without it for Claude Code (with install hints) and warns for the others (on Copilot, without `jq` every tool call is blocked). Install: `brew install jq`, `sudo apt install jq`, `winget install jqlang.jq` or `choco install jq`.
- A git repository with a project in it. Any stack works; the toolchain for your stack must be on your PATH because the gate runs your own checks:
  - Rust: `cargo` (plus the `wasm32-unknown-unknown` target if you build for WASM: `rustup target add wasm32-unknown-unknown`).
  - Node / TypeScript: `node` and your package manager (npm, pnpm, yarn or bun); the gate runs the `lint`, `typecheck`, `test` and `format:check` scripts your `package.json` defines.
  - Python: `python3`, plus whichever of `ruff`, `mypy` and `pytest` your project configures.
  - Java: a JDK (not just a JRE) and `mvn` or Gradle. The `java` on your PATH may be older than the one your build needs: set `JAVA_HOME` to the right JDK first (`export JAVA_HOME=/path/to/jdk-21`; check with `mvn -v`).
  - Go (`go`) is detected too; see [stacks](stacks.md).
- `bash` for the scripts (Git Bash on Windows; see the Windows notes below). `gh` for the pull-request steps.

## Install
```bash
git clone https://github.com/continuous-actions/open-factory
./open-factory/install.sh --tool auto /path/to/your/project
```

The installer detects your stack and prints a short summary, with a boxed "NEXT STEP" last. Pass `--verbose` to list every file and to read the notes it otherwise hides (`.gitignore` lines it added, linter and test-runner excludes, guard details).

- **Rust-only files.** With no `Cargo.toml` (searched three folders deep) and another stack detected, the Rust-only agents and rules are skipped and the summary names the manifest it found; `--with-rust` installs them anyway.
- **`.factory/stack.conf`** is scaffolded for you to set your checks. It is a guard path: see [first run](first-run.md).
- **`.gitignore`** gets `.env`, `.env.*`, `.factory/lanes/`, `.factory/runs/`, `.open-factory/audit/` and the build folders of your stack. If it already ignores the kit (a `.*` rule), the NEXT STEP uses `git add -f` for the exact kit files that rule hides (never whole folders) and says why. Both installers print this; the PowerShell one is untested here.
- **Linters** that walk every tracked file are handled where a safe ignore file exists (`.eslintignore`, `.prettierignore`: recorded in the manifest and removed by `--uninstall`). For the rest it prints the exact exclude: Apache RAT in `pom.xml` (an `<excludes>` block; your `pom.xml` is never edited), eclint and editorconfig-checker, flake8, ruff, lint-staged, pre-commit.
- **Lane folders:** add `exclude: ['.factory/**']` to vitest/jest and `"exclude": [".factory"]` to tsconfig while lanes exist (printed for Node projects).
- `scripts/safe-merge.sh`, a guarded PR merge used by `land-pr`, is installed too.

Warnings and any kept, updated or skipped files are always shown. Commit the kit on your **default branch** and push, because lanes, the headless runner and CI read `scripts/factory-allowlist.sh` from there. The plain printed `git add` names folders (`.claude .agents scripts ...`) with `.env`, `settings.local.json`, audit and trust excluded, so check `git status` first: `scripts` also covers any scripts of your own, and `.gitignore` is edited. Agent tool calls are secret-guarded (Claude Code natively; other tools via `.agents/hooks`, runtime unverified, see `adapters/README.md`); nothing blocks a human `git add -f .env && git commit`.

### Example: Java (Maven)
```bash
export JAVA_HOME=/path/to/jdk-21                         # a JDK, not a JRE; check: mvn -v
./open-factory/install.sh --tool claude ~/code/my-lib    # has pom.xml
cd ~/code/my-lib && bash scripts/factory-stack.sh --list # shows: java  java-maven  mvn -q verify ...
claude   # "Add a null check to Parser.parse and a unit test for it"
```
If your build runs Apache RAT or another license-header check, add the `<excludes>` block the installer prints (see `--verbose`) before the first gate run.

### Example: Node
```bash
./open-factory/install.sh --tool claude ~/code/my-api   # has package.json with "lint" and "test" scripts
cd ~/code/my-api && bash scripts/factory-stack.sh --list  # shows: node  node-lint  npm run lint ...
claude   # "Add rate limiting to POST /login; keep the existing tests green"
```

### Example: Python
```bash
./open-factory/install.sh --tool claude ~/code/my-service   # has pyproject.toml with [tool.ruff] and pytest
cd ~/code/my-service && bash scripts/factory-stack.sh --list  # shows: python  python-ruff  ruff check . ...
claude   # "Add pagination to GET /items and a test for the last page"
```
`--tool` takes a comma list of `claude,codex,cursor,gemini,copilot`, or `all`, or `auto` (detects `claude`, `codex`, `cursor` and `gemini` on your PATH or as existing folders, and Copilot by an existing `.github/instructions/`; falls back to `claude`).

Always installed: `AGENTS.md` and `scripts/factory-check.sh` (a tool-neutral gate you can run in CI or as a pre-commit hook; see [How it works](how-it-works.md#tool-neutral-gate)). Every other file has a single copy per tool: `.agents/skills/` for tools other than Claude Code, and `rules-src/` for Codex and Gemini. Per tool:

| Tool | Extra files |
|---|---|
| Claude Code | `CLAUDE.md` (imports `AGENTS.md`), `.claude/` (settings, hooks, agents, skills, rules); adds `.claude/settings.local.json` to `.gitignore` (the other local-data lines are added for every tool) |
| Codex | `.codex/agents/` (agent TOML files), `.codex/hooks.json` |
| Cursor | `.cursor/rules/`, `.cursor/agents/`, `.cursor/hooks.json` |
| Gemini CLI | `GEMINI.md`, `.gemini/` (agents and `settings.json` with hooks) |
| Copilot | `.github/agents/`, `.github/instructions/`, `.github/hooks/open-factory.json` |

For every tool except Claude Code the guard scripts and a wrapper are also copied into `.agents/hooks/` (`factory-guard.sh`, `secret-guard.sh`, `rust-panic-check.sh`, `fmt-check.sh`).

**What the installer does with files you already have.** It never overwrites. If a file differs, the kit's version is written beside it as `<name>.factory-new` and you merge by hand. Exceptions: an existing `AGENTS.md`, `CLAUDE.md` or `GEMINI.md` is kept and gets a pointer to the kit's contract, which is written to `.agents/open-factory.md`; an existing `.claude/settings.json` is merged (the kit's deny rules and hooks are added, and the original is saved as `.claude/settings.json.factory-backup`). An existing `.claude/settings.json` is merged; any other tool's existing hook config is never merged: the kit's version is written as `.factory-new`, that tool's guards stay off, and the installer prints a WARNING. Re-running is safe. It finishes by printing the files to commit on their own. Commit the kit to your default branch before unattended runs: headless and lane agents read `scripts/factory-stack.sh` and `scripts/factory-allowlist.sh` from there.

Hook guards: enforced on Claude Code; hook configs for Codex, Cursor and Gemini CLI, and a secret guard for Copilot, are installed too but have not been seen firing in a live session (see [How it works](how-it-works.md#tool-support)). The hook guards need `jq`.

**CI for your pull requests:** `--workflow` installs only the issue-to-PR job. To gate every pull request (agent or human) with the same checks, copy [docs/templates/factory-gate.yml](templates/factory-gate.yml) to `.github/workflows/factory-gate.yml`, add your toolchain and install steps, and commit it. It runs `scripts/factory-check.sh --require-checks` and prints the risk tier.

**Windows (PowerShell):** `git clone https://github.com/continuous-actions/open-factory`, then `powershell -ExecutionPolicy Bypass -File .\open-factory\install.ps1 C:\path\to\your\project [-Tool claude,codex,cursor,gemini,copilot|all|auto]`. It does everything `install.sh` does (same files, contract linking, settings merge, per-tool hook guards, `scripts/factory-check.sh`, and the warning summary), and a parity test in CI diffs the two installers' results. The hooks run through Git Bash and use `jq`, so install Git for Windows and `winget install jqlang.jq` or `choco install jq` (needed for the Claude tool and for the Codex, Cursor, Gemini and Copilot hook guards). Git Bash notes: `LF will be replaced by CRLF` warnings from git are normal; silence them with `git config core.autocrlf false` (or `git -c core.safecrlf=false ...` for one command). File modes set with `mkdir -m` may be ignored on Windows file systems.

After installing, follow [first run](first-run.md).

## First run
```bash
cd /path/to/your/project
claude   # or codex, cursor, gemini, or Copilot in your editor
```
Describe an outcome, not steps: *"Add retry with backoff to the HTTP client in crates/platform. It must not affect crates/core."* The factory will inspect the repo, plan, implement, run the checks, have independent reviewers look at the change and report what it ran and what it could not verify.

**Already have a codebase with old `unwrap()` calls?** The hooks only flag lines the agent changes, so old code never blocks it. For the CI and pre-commit gate, use `bash scripts/factory-check.sh --changed` instead of the default `--all`: it scans only the lines you changed since `main`. Fmt and clippy still cover the whole project (add `--quick` to skip clippy until the old code is clean). In CI, check out with `fetch-depth: 0`.

## What you should see
- Your tool reads `AGENTS.md` (Claude Code via `CLAUDE.md`, Gemini CLI via `GEMINI.md`), then typically works through the three skills in order: `understand-plan`, `implement-verify`, `audit-deliver`. Large or risky work adds `write-plan` after the first and `attack-verify` after the second ([Verification](verification.md)).
- Read-only subagents (researcher, reviewers) are spawned for exploration and review.
- On Claude Code: if it writes `unwrap()` in production code, the panic hook flags it right after the edit and it fixes the code. On finishing a turn with changed Rust files, `cargo fmt --check` runs and a failure is sent back to fix. Codex, Cursor and Gemini CLI have similar hooks that are unverified in live sessions (on Cursor the panic check reports as extra context instead of blocking). The end-of-turn hook runs `cargo test` on the crates you changed, not just formatting.
- The final report lists checks as passed with evidence, or marked UNVERIFIED.

## Check it is installed
- Claude Code: run `/hooks` and `/agents`; you should see the three hooks and the eight agents. Ask it to create `.env` with a dummy value; it must be refused.
- Other tools: check that the tool lists the skills from `.agents/skills/` (and agents in `.cursor/agents`, `.codex/agents`, `.gemini/agents` or `.github/agents`). Their hook guards are unverified in live sessions; the installer warns if one could not be activated.

## Uninstall
Delete only what the installer printed as `installed`, never what it printed as `kept existing`: your tool folders (`.codex/`, `.cursor/`, `.gemini/`, `.claude/`) and `AGENTS.md` may hold your own files. The factory files are:

- `AGENTS.md`, `scripts/factory-check.sh`, and `.agents/open-factory.md` if the installer wrote it
- For non-Claude tools: `.agents/skills/` (the skills `understand-plan`, `write-plan`, `implement-verify`, `attack-verify`, `audit-deliver`, `debug-incident`, `fan-out`, `ui-review`, `learn`, `address-review`, `land-pr`), `.agents/hooks/`, and `rules-src/` (Codex, Gemini)
- Claude Code: `CLAUDE.md`, `.claude/settings.json` (if you had your own, remove only the kit's entries; restore from `.factory-backup`), `.claude/hooks/` (three scripts), the eight agents, seven skills and two rules under `.claude/`, plus the `.claude/settings.local.json` line in `.gitignore`
- Codex: the eight files in `.codex/agents/` and `.codex/hooks.json`
- Cursor: the two files in `.cursor/rules/`, the eight files in `.cursor/agents/` and `.cursor/hooks.json`
- Gemini CLI: `GEMINI.md`, the eight files in `.gemini/agents/` and `.gemini/settings.json`
- Copilot: the eight `*.agent.md` files in `.github/agents/`, two `*.instructions.md` files in `.github/instructions/`, and `.github/hooks/open-factory.json`
- The pointer the installer appended to an existing `AGENTS.md` (the `<!-- open-factory:start -->` block) or to `CLAUDE.md` / `GEMINI.md` (the `@.agents/open-factory.md` line)
- A pre-commit hook, if you ran `scripts/factory-check.sh --install-hook`
- Any `*.factory-new` and `*.factory-backup` files

Next: [How it works](how-it-works.md), then [Running unattended](unattended.md) before leaving it alone.

## Update and uninstall
The installer records what it wrote in `.open-factory/manifest.json` (kit version, tools, SHA-256 of each file). Commit it.
- **Update:** pull a newer kit and re-run the same command. Files you have not touched are updated; files you edited are kept and the kit's version is written beside them as `*.factory-new`.
- **Uninstall:** `install.sh --uninstall [dir]` (or `install.ps1 -Uninstall`). It removes only files that still match the manifest, restores your original `.claude/settings.json` from its backup, and removes the contract pointer and the `.gitignore` lines it added and the `.eslintignore` and `.prettierignore` lines it added (lines you already had stay, and `.open-factory/audit/`, `.factory/runs/`, `node_modules/`, `.venv/`, `build/` and `dist/` stay while those folders exist; a small stub manifest then records them, so a reinstall restores the state and a later uninstall removes them). The installer never rewrites or truncates a `.gitignore` you already have. Files you changed stay, and so do the hook guards a modified hook config still runs. If removing the `.gitignore` lines leaves an existing `.env` untracked and unignored, uninstall warns (also for `.env.*` other than `.env.example`/`.sample`/`.template`): add it to `.gitignore` before `git add -A`.
- **Issue-to-PR workflow:** `--workflow` / `-Workflow` installs it; see `docs/issue-to-pr.md`.
