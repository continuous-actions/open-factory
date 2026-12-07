# Stack-aware gate

`scripts/factory-check.sh` always runs the Rust checks (panic scan, fmt, clippy). For every other stack it calls `scripts/factory-stack.sh`, which detects stacks from manifests in the project root and up to two directories below it, and runs their checks.

```
scripts/factory-stack.sh --list [--no-rust] [--quick]   # stack<TAB>name<TAB>command
scripts/factory-stack.sh --run  [--no-rust] [--quick]   # run them; exit 1 if any fails
#   add --require-complete to exit 3 when detection was incomplete (factory-check.sh --require-checks does this)
#   add --config PATH to read overrides from PATH instead of .factory/stack.conf (the working copy is then ignored)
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

`.claude/hooks/stack-check.sh` runs these checks when an agent tries to finish a turn, so TypeScript, Python, Go and Java edits get lint and typecheck feedback before the agent stops, not only in CI. When files changed on the branch (the working tree against the merge-base with the default branch, so work already committed with `git commit -am` still counts; plus untracked files, and tracked files hidden with `git update-index --skip-worktree` or `--assume-unchanged` whose bytes differ from the base; against `HEAD` when there is no default branch) include source or manifests for a stack that `--list` detects (or `stack.conf` adds a custom check), it runs `factory-stack.sh --run --quick --no-rust --config <base stack.conf>`. `CLAUDE_PROJECT_DIR` may be a sub-directory of the repository: the project's `scripts/factory-stack.sh` and `.factory/stack.conf` are then looked up under that directory. Only `--quick` checks run (no tests, `mvn verify` or `gradle check`); the script never installs anything. Claude Code runs it as a Stop hook (`"timeout": 330` in `.claude/settings.json` and the plugin's `hooks/hooks.json`); Codex (Stop), Gemini CLI (AfterAgent) and Cursor (stop) run it through `.agents/hooks/factory-guard.sh <tool> stack`. Copilot has no end-of-turn hook.

- **Diff-scoped blocking.** A failure blocks the stop (exit 2, the `FAIL:` lines then the last 40 lines of output sent to the agent) only when the output names a file you changed, as a whole path relative to the repo root, the project directory or a sub-project directory (`src/new.ts` matches `./src/new.ts:3:1` or an absolute path, not `src/new.tsx`). When a `/` comes right before the match, the text before it must be exactly that directory (the repo root, project or sub-project path) or `./`, so a changed root `package.json` or `go.mod` is not matched by `web/package.json` or `/elsewhere/go.mod`. A failure that names none of your files, such as an old lint error in an untouched file or a missing tool, never blocks: it is reported to the user. Linters that report without a file path (a summary line only) therefore never block.
- **Reviewed copy only.** The hook runs `scripts/factory-stack.sh` as it is at the merge-base of `HEAD` with the default branch (`origin/HEAD`, else `origin/main`, else `origin/master`), extracted with `git show` into a private temp directory. The base copy of `.factory/stack.conf` is extracted the same way (an empty file when the base has none) and passed with `--config`, so the working-tree `stack.conf` is never read: adding, editing (even a comment), deleting or hiding it on the branch changes nothing until it is merged. Editing, committing, deleting or hiding (`skip-worktree`, `assume-unchanged`) the working copy of the script changes nothing either; a deleted working copy is noted in the message. A default-branch `factory-stack.sh` older than `--config` makes `--list` fail, which is reported and does not block. With no default branch ref (no `origin` remote, or never fetched) or no `factory-stack.sh` on the default branch yet, the hook does not run and says why. Git runs from the repository top with `core.fsmonitor=false`, `GIT_NO_REPLACE_OBJECTS=1` (so `git replace` cannot swap the reviewed blobs) and NUL-separated path lists; hidden files are compared byte for byte with `cmp`. It does not protect `package.json` scripts or linter configs (see Trust limits below).
- **Reports.** Non-blocking outcomes (refusal, timeout, failures that name none of your files) go to stderr and, for Claude Code, as `{"systemMessage": "..."}` on stdout, which Claude Code shows to the user (stderr of an exit-0 hook is not shown). The other tools get the stderr text only; `factory-guard.sh` treats only exit 2 as a block, any other non-zero exit is reported and does not block.
- `OPEN_FACTORY_STOP_TIMEOUT` (seconds, default 300, capped at 320 so the run ends inside the 330 s hook timeout) caps the run with a plain-bash watchdog (no GNU `timeout` needed, so it works on stock macOS): the check runs in its own process group, which gets `TERM` and 5 s later `KILL` (the hook waits for the `KILL`, so a process that ignores `TERM` does not outlive it). A timeout is reported and never blocks.
- After 3 blocks in a row the agent is let stop (same bound as `fmt-check.sh`). Each hook keeps its own counter, so failures that alternate between `stack-check.sh` and `fmt-check.sh` are bounded per hook (at most 3 blocks each), not jointly. If the counter cannot be written, a retry (`stop_hook_active`) is reported and let through rather than blocked.
- `OPEN_FACTORY_STOP_CHECKS` (shared with `fmt-check.sh`) defaults to `test stack`; a list without `stack`, `none` or an empty value turns it off.
- **Auto-fix risk.** The hook runs the detected commands as they are. `ruff check .` rewrites files when your ruff config sets `fix = true`, and an npm `lint` script may run `eslint --fix` or `prettier --write`; then the Stop hook edits files the agent did not review. Keep fixing out of the check commands (or set `fix = false` / override the check in `.factory/stack.conf`, for example `python-ruff=ruff check --no-fix .`).
- Tests: `bash tests/hooks/run.sh` (stack-check section, stub `npm`).

## Override file

`.factory/stack.conf` holds one `name=command` per line (`#` comments). A name from the table (including a sub-project name such as `node-lint:apps/web`) replaces that check in both `--list` and `--run`; a new name adds a `custom` check. Names may use `A-Za-z0-9_.:/@+-` and cannot start with `-`. Commands run through `bash -c` in the project root. An empty command is rejected: a check cannot be disabled silently (delete the line you do not want only by replacing it with a real command, for example `go-vet=go vet -tags ci ./...`).

**Trust limits.** In CI take `.factory/stack.conf` from the default branch, not from the pull request under test, so a PR cannot swap every check for `true`. That is all it does. It does not stop a PR from editing `package.json` scripts, removing `[tool.ruff]` from `pyproject.toml`, deleting `tests/`, or swapping `./gradlew` for its own script: the gate runs whatever the PR's own files say. Running `factory-check.sh` on an untrusted PR executes PR code, exactly like any CI test run, so do it in a sandbox (no secrets, no write token). Also make `.factory/stack.conf` a protected path in `pr-guard-paths.sh`; that follow-up is owned by another thread and is not done here.

## Behaviour change for Rust repos

Rust-only repos behave as before, with two differences: a root `package.json` in a Rust repo now adds npm checks (previously ignored), and a bare `tests/` directory is not treated as a pytest signal when `Cargo.toml` exists. `factory-check.sh` also no longer prints `ok` when no check actually ran (see below).

## When nothing is checked

`factory-check.sh` prints `ok` only if at least one check actually ran (the panic scan over at least one Rust file, cargo fmt or clippy, or a stack check). A `Cargo.toml` alone does not count: with `--changed`/`--staged` and no `.rs` files in scope, fmt and clippy are skipped and the result is `factory-check: NOTHING CHECKED (...)`, exit 0. Pass `--require-checks` (recommended in CI) to exit 1 instead. The memory check does not count as a check.

If `scripts/factory-stack.sh` is not installed (the installer copies it, but an older install or a hand-copied kit may lack it), stack checks are skipped: the gate prints `factory-check: WARNING stack checks skipped (scripts/factory-stack.sh not installed)`, does not print `ok`, and with `--require-checks` fails.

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
