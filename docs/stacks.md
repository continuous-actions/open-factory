# Stack-aware gate

`scripts/factory-check.sh` always runs the Rust checks (panic scan, fmt, clippy). For every other stack it calls `scripts/factory-stack.sh`, which detects stacks from manifests in the project root and up to two directories below it, and runs their checks.

```
scripts/factory-stack.sh --list [--no-rust] [--quick]   # stack<TAB>name<TAB>command
scripts/factory-stack.sh --run  [--no-rust] [--quick]   # run them; exit 1 if any fails
#   add --require-complete to exit 3 when detection was incomplete (factory-check.sh --require-checks does this)
scripts/factory-stack.sh --init                         # write a commented .factory/stack.conf if none exists
```

A missing tool or a failing command is a FAIL (a missing tool exits 127 and is reported as such). Nothing is skipped silently. `--quick` drops the slow checks (tests, `mvn verify`, `gradle check`), matching `factory-check.sh --quick`, so the pre-commit hook stays fast.

## Detection

Manifests are looked for in the root and at depth 1 and 2 (`web/package.json`, `services/api/pyproject.toml`). These directories are skipped: `node_modules`, `.git`, `target`, `vendor`, `dist`, `build`, `.venv`, `.factory`. A sub-project's checks are named `<check>:<dir>` (for example `node-lint:web`), listed as `cd <dir> && <command>` and run inside that directory. At most 12 sub-projects that produce at least one check are checked, in sorted order; directories with no check do not count toward the cap. If more exist a warning names how many were left out (add them to `stack.conf`). Directory names with characters outside `A-Za-z0-9_./@+-` (spaces, newlines) are skipped with a warning, a directory that cannot be entered is a FAIL, and a manifest under `.venv` or `.factory` is reported as skipped (`node_modules`, `target`, `vendor`, `dist`, `build` are skipped silently). Manifests that are symlinks are never read and are reported. Every one of these warnings (cap, skipped directory, unsupported name, symlinked manifest) makes `factory-check.sh --require-checks` exit 1 (`stack detection incomplete`); without it they stay warnings. `Cargo.toml` is root-only: the Rust gate never changes, but `factory-check.sh` prints `factory-check: WARNING found Cargo.toml in <dir>, not checked by the Rust gate` for a nested one.

For root Python checks only the three files the installer copies (`scripts/factory-memory.py`, `scripts/factory-insights.py`, `scripts/factory-skills.py`) are excluded from ruff (`--extend-exclude`) and mypy (anchored `--exclude`); pytest ignores nothing. Your own code in `scripts/`, `evals/` or anywhere else is checked. Your config files are not touched.

| Manifest | Checks (name: command) |
| --- | --- |
| `Cargo.toml` | handled by `factory-check.sh` itself (`--no-rust` hides it from the stack script) |
| `package.json` | for each script it defines among `lint`, `typecheck`, `test`, `format:check`: `node-<script>: <pm> run <script>`. `<pm>` is pnpm (`pnpm-lock.yaml`), yarn (`yarn.lock`), bun (`bun.lockb`/`bun.lock`), else npm. npm's placeholder "no test specified" script is ignored. Needs `jq`. |
| `pyproject.toml`, `requirements*.txt`, `setup.cfg`, `setup.py` | `python-ruff: ruff check .` if ruff is configured (`[tool.ruff]`, `ruff.toml`) or in a requirements file; `python-mypy: mypy .` likewise; `python-pytest: pytest` if configured, in requirements, or a `tests/` dir (not when `Cargo.toml` exists) or `conftest.py` exists |
| `go.mod` | `go-fmt` (fails if `gofmt -l .` lists files), `go-vet: go vet ./...`, `go-test: go test ./...` |
| `pom.xml` | `java-maven: mvn -q verify` |
| `build.gradle(.kts)` | `java-gradle: ./gradlew check` if `gradlew` is executable, else `gradle check` |

A `package.json` that is not valid JSON, or whose `scripts` is not an object, produces a visible `node-package-json` FAIL, never silence.

A stack with no checks to run (for example a Python repo with no configured tool) counts as not detected.

## End-of-turn feedback (hooks)

`.claude/hooks/stack-check.sh` runs these checks when an agent tries to finish a turn, so TypeScript, Python, Go and Java edits get lint and typecheck feedback before the agent stops, not only in CI. When files changed since `HEAD` (tracked diff plus untracked files) include source or manifests for a stack that `--list` detects (or `stack.conf` adds a custom check), it runs `bash scripts/factory-stack.sh --run --quick --no-rust` and, if a check fails, blocks the stop and sends the last 40 lines to the agent. Only `--quick` checks run (no tests, `mvn verify` or `gradle check`); the script never installs anything. Claude Code runs it as a Stop hook; Codex (Stop), Gemini CLI (AfterAgent) and Cursor (stop) run it through `.agents/hooks/factory-guard.sh <tool> stack`. Copilot has no end-of-turn hook.

- The hook runs the working copy of `scripts/factory-stack.sh`, but refuses (exit 0, with the reason) when that script or `.factory/stack.conf` is new, changed, deleted or uncommitted, so an agent cannot weaken the check it is judged by in the same change. It does not protect `package.json` scripts or linter configs (see Trust limits below).
- `OPEN_FACTORY_STOP_TIMEOUT` (seconds, default 300) caps the run; a timeout is reported and never blocks.
- After 3 blocks in a row the agent is let stop (same bound as `fmt-check.sh`).
- `OPEN_FACTORY_STOP_CHECKS` (shared with `fmt-check.sh`) defaults to `test stack`; a list without `stack`, `none` or an empty value turns it off.
- Tests: `bash tests/hooks/run.sh` (stack-check section, stub `npm`).

## Override file

`.factory/stack.conf` holds one `name=command` per line (`#` comments). A name from the table (including a sub-project name such as `node-lint:apps/web`) replaces that check in both `--list` and `--run`; a new name adds a `custom` check. Names may use `A-Za-z0-9_.:/@+-` and cannot start with `-`. Commands run through `bash -c` in the project root. An empty command is rejected: a check cannot be disabled silently (delete the line you do not want only by replacing it with a real command, for example `go-vet=go vet -tags ci ./...`).

**Trust limits.** In CI take `.factory/stack.conf` from the default branch, not from the pull request under test, so a PR cannot swap every check for `true`. That is all it does. It does not stop a PR from editing `package.json` scripts, removing `[tool.ruff]` from `pyproject.toml`, deleting `tests/`, or swapping `./gradlew` for its own script: the gate runs whatever the PR's own files say. Running `factory-check.sh` on an untrusted PR executes PR code, exactly like any CI test run, so do it in a sandbox (no secrets, no write token). Also make `.factory/stack.conf` a protected path in `pr-guard-paths.sh`; that follow-up is owned by another thread and is not done here.

## Behaviour change for Rust repos

Rust-only repos behave as before, with two differences: a root `package.json` in a Rust repo now adds npm checks (previously ignored), and a bare `tests/` directory is not treated as a pytest signal when `Cargo.toml` exists. `factory-check.sh` also no longer prints `ok` when no check actually ran (see below).

## When nothing is checked

`factory-check.sh` prints `ok` only if at least one check actually ran (the panic scan over at least one Rust file, cargo fmt or clippy, or a stack check). A `Cargo.toml` alone does not count: with `--changed`/`--staged` and no `.rs` files in scope, fmt and clippy are skipped and the result is `factory-check: NOTHING CHECKED (...)`, exit 0. Pass `--require-checks` (recommended in CI) to exit 1 instead. The memory check does not count as a check.

If `scripts/factory-stack.sh` is not installed (the installer does not copy it yet), stack checks are skipped: the gate prints `factory-check: WARNING stack checks skipped (scripts/factory-stack.sh not installed)`, does not print `ok`, and with `--require-checks` fails.

`--quick` prints `factory-check: --quick skipped: <names>` listing every check it dropped (`rust-clippy` and the slow stack checks). If that leaves nothing to run, the message says `--quick skipped every detected check` rather than claiming no stack was detected.

## Limits

- Detection looks at the root and two levels down, 12 projects at most; deeper projects need `stack.conf` entries such as `web-test=cd web/app && npm test`.
- A repo with source files but no detected check prints a `HINT` pointing at `factory-stack.sh --init`; the exit stays 0 unless `--require-checks`.
- `--changed` and `--staged` scope only the Rust panic scan; stack checks always cover the whole project.
- Node script names are fixed (`lint`, `typecheck`, `test`, `format:check`); the manifest contents are never interpolated into a shell command. `stack.conf` commands are shell strings by design.
- There is no panic-scan equivalent for non-Rust code; the gate runs your linters and tests, nothing more.

## UNVERIFIED

Tested only with stub tools (`tests/stacks/run.sh`): real npm, pnpm, yarn, bun, ruff, mypy, pytest, go, mvn and gradle were not run. Windows (PowerShell) has no equivalent. Bash 3.2 compatibility was kept by construction but not run on macOS.

## Overrides and detection errors

- An override of a sub-project check (`node-test:web=cmd`) keeps running in that project directory (`web`); `--list` shows it as `cd web && cmd`. Overrides of root checks run at the root.
- If `find` cannot read part of the tree (an unreadable directory), the script prints a warning and treats detection as incomplete, so `--require-complete` exits 3. Errors are no longer discarded.
