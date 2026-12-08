# Stack-aware gate

`scripts/factory-check.sh` always runs the Rust checks (panic scan, fmt, clippy). For every other stack it calls `scripts/factory-stack.sh`, which detects stacks from manifests in the project root and up to two directories below it, and runs their checks.

```
scripts/factory-stack.sh --list [--no-rust] [--quick]   # stack<TAB>name<TAB>command
scripts/factory-stack.sh --run  [--no-rust] [--quick]   # run them; exit 1 if any fails
#   add --require-complete to exit 3 when detection was incomplete (factory-check.sh --require-checks does this)
#   add --config PATH to read overrides from PATH instead of .factory/stack.conf (the working copy is then ignored)
scripts/factory-stack.sh --init                         # write a commented .factory/stack.conf if none exists
```

A missing tool or a failing command is a FAIL (a missing tool exits 127 and is reported as such). Nothing is skipped silently. `--quick` drops the slow checks (tests, `mvn verify`, `gradle check`), matching `factory-check.sh --quick`, so the pre-commit hook stays fast. For Java, `--quick` can run a compile-only check in their place (`mvn -q compile`, `./gradlew -q compileJava` or `gradle -q compileJava`), so the Stop hook and pre-commit give Java feedback. This is **off by default**: turn it on with the line `java-quick=1` in `.factory/stack.conf` (the hook reads the default branch's copy through `--config`) or `OPEN_FACTORY_JAVA_QUICK=1` in the environment (`java-quick=0` in the file turns it off again). The trade-off: a compile runs the project's build code (`build.gradle` scripts, Gradle plugins, Maven plugins), which the agent can edit, with your privileges and network (dependency downloads) at every Stop and pre-commit; the other quick checks (linters, type checkers) read code but do not run build logic. With it off, Java gets no feedback until the full check (`--run` without `--quick`, or CI). These compile checks are listed and counted only under `--quick` (the full list keeps `verify`/`check`, which compile anyway). `java-quick` is a reserved option, not a check name.

## Detection

Manifests are looked for in the root and at depth 1 and 2 (`web/package.json`, `services/api/pyproject.toml`). These directories are skipped: `node_modules`, `.git`, `target`, `vendor`, `dist`, `build`, `.venv`, `.factory`. A sub-project's checks are named `<check>:<dir>` (for example `node-lint:web`), listed as `cd <dir> && <command>` and run inside that directory. At most 12 sub-projects that produce at least one check are checked, in sorted order; directories with no check do not count toward the cap. If more exist a warning names how many were left out (add them to `stack.conf`). Directory names with characters outside `A-Za-z0-9_./@+-` (spaces, newlines) are skipped with a warning, a directory that cannot be entered is a FAIL, and a manifest under `.venv` or `.factory` is reported as skipped (`node_modules`, `target`, `vendor`, `dist`, `build` are skipped silently). Manifests that are symlinks are never read and are reported. Every one of these warnings (cap, skipped directory, unsupported name, symlinked manifest) makes `factory-check.sh --require-checks` exit 1 (`stack detection incomplete`); without it they stay warnings. `Cargo.toml` is root-only: the Rust gate never changes, but `factory-check.sh` prints `factory-check: WARNING found Cargo.toml in <dir>, not checked by the Rust gate` for a nested one.

For root Python checks only the three files the installer copies (`scripts/factory-memory.py`, `scripts/factory-insights.py`, `scripts/factory-skills.py`) are excluded from ruff (`--extend-exclude`) and mypy (anchored `--exclude`); pytest ignores nothing. Your own code in `scripts/`, `evals/` or anywhere else is checked. Your config files are not touched.

| Manifest | Checks (name: command) |
| --- | --- |
| `Cargo.toml` | handled by `factory-check.sh` itself (`--no-rust` hides it from the stack script) |
| `package.json` | for each script it defines among `lint`, `typecheck`, `test`, `format:check`: `node-<script>: <pm> run <script>`. `<pm>` comes from the nearest lockfile in the project directory or a parent up to the repo root (never above it): pnpm (`pnpm-lock.yaml`), yarn (`yarn.lock`), bun (`bun.lockb`/`bun.lock`), npm (`package-lock.json`/`npm-shrinkwrap.json`); with no lockfile, from the `packageManager` field (`pnpm@9`, `yarn@4`, `bun@1`, `npm@10`) of this `package.json`, then of the root one; else npm. So a pnpm, yarn or bun workspace member with no lockfile of its own uses the workspace's manager. Any other `packageManager` value is ignored. npm's placeholder "no test specified" script is ignored. Needs `jq`. |
| `pyproject.toml`, `requirements*.txt`, `setup.cfg`, `setup.py` | `python-ruff: ruff check .` if ruff is configured (`[tool.ruff]`, `ruff.toml`) or in a requirements file; `python-mypy: mypy .` likewise; `python-pytest: pytest` if configured, in requirements, or a `tests/` dir (not when `Cargo.toml` exists) or `conftest.py` exists In a uv project (`uv.lock` in the project directory or a parent up to the repo root, or `[tool.uv]` in `pyproject.toml`) each one runs through `uv run --frozen` (`uv run --frozen ruff check .`, `uv run --frozen mypy .`, `uv run --frozen pytest`). `--frozen` uses `uv.lock` as it is: it never resolves or rewrites the lock. `uv run` still creates `.venv` if missing and installs the locked dependencies and builds and installs the project itself (running its build backend), which can download packages; a stale lock is not reported. |
| `go.mod` | `go-fmt` (fails if `gofmt -l .` lists files), `go-vet: go vet ./...`, `go-test: go test ./...` |
| `pom.xml` | `java-maven: mvn -q verify`; under `--quick` with `java-quick` on only, `java-maven-compile: mvn -q compile` instead |
| `build.gradle(.kts)` | `java-gradle: ./gradlew check` if `gradlew` is executable in the project directory, else the nearest executable `gradlew` in a parent up to the repo root (`../../gradlew check`, for multi-project builds), else `gradle check`; under `--quick` with `java-quick` on only, `java-gradle-compile: <same wrapper> -q compileJava` instead |

A `package.json` that is not valid JSON, or whose `scripts` is not an object, produces a visible `node-package-json` FAIL, never silence.

A stack with no checks to run (for example a Python repo with no configured tool) counts as not detected.

## End-of-turn feedback (hooks)

`.claude/hooks/stack-check.sh` runs these checks when an agent tries to finish a turn, so TypeScript, Python, Go and Java edits get lint and typecheck feedback before the agent stops, not only in CI. When files changed on the branch (the working tree against the merge-base with the default branch, so work already committed with `git commit -am` still counts; plus untracked files, and tracked files hidden with `git update-index --skip-worktree` or `--assume-unchanged` whose bytes differ from the base; against `HEAD` when only HEAD's own copy is used, see below) include source or manifests for a stack that `--list` detects (or `stack.conf` adds a custom check), it runs `factory-stack.sh --run --quick --no-rust --config <base stack.conf>`. `CLAUDE_PROJECT_DIR` may be a sub-directory of the repository: the project's `scripts/factory-stack.sh` and `.factory/stack.conf` are then looked up under that directory. Only `--quick` checks run (no tests, `mvn verify` or `gradle check`; Java compile only when `java-quick` is on); the script never installs anything itself, but `uv run --frozen` syncs `.venv` from `uv.lock` (see the table). Claude Code runs it as a Stop hook (`"timeout": 330` in `.claude/settings.json` and the plugin's `hooks/hooks.json`); Codex (Stop), Gemini CLI (AfterAgent) and Cursor (stop) run it through `.agents/hooks/factory-guard.sh <tool> stack`. Copilot has no end-of-turn hook.

- **Diff-scoped blocking.** A failure blocks the stop (exit 2, the `FAIL:` lines then the last 40 lines of output sent to the agent) only when the output names a file you changed, as a whole path relative to the repo root, the project directory or a sub-project directory (`src/new.ts` matches `./src/new.ts:3:1` or an absolute path, not `src/new.tsx`). When a `/` comes right before the match, the text before it must be exactly that directory (the repo root, project or sub-project path) or `./`, so a changed root `package.json` or `go.mod` is not matched by `web/package.json` or `/elsewhere/go.mod`. A failure that names none of your files, such as an old lint error in an untouched file or a missing tool, never blocks: it is reported to the user. Linters that report without a file path (a summary line only) therefore never block.
- **Reviewed copy only.** The hook runs `scripts/factory-stack.sh` as it is at the merge-base of `HEAD` with the default branch (`origin/HEAD`, else `origin/main`, else `origin/master`; with no such remote ref, a local branch named exactly `main` or `master` that is not the current branch), extracted with `git show` into a private temp directory. The base copy of `.factory/stack.conf` is extracted the same way (an empty file when the base has none) and passed with `--config`, so the working-tree `stack.conf` is never read: adding, editing (even a comment), deleting or hiding it on the branch changes nothing until it is merged. Editing, committing, deleting or hiding (`skip-worktree`, `assume-unchanged`) the working copy of the script changes nothing either; a deleted working copy is noted in the message. A default-branch `factory-stack.sh` older than `--config` makes `--list` fail, which is reported and does not block. When the current branch is itself the only `main`/`master` (no remote default branch and no other local one), the copies of the script and `stack.conf` committed at `HEAD` run, against uncommitted changes only, and a message says the protection is weaker (an agent that commits on that branch changes what runs). Only a repository with no commit at all, a `HEAD` with no merge-base with the default branch, or a base without `factory-stack.sh` makes the hook not run; it says why. Git runs from the repository top with `core.fsmonitor=false`, `GIT_NO_REPLACE_OBJECTS=1` (so `git replace` cannot swap the reviewed blobs) and NUL-separated path lists; hidden files are compared byte for byte with `cmp`. It does not protect `package.json` scripts or linter configs (see Trust limits below).
- **Reports.** Non-blocking outcomes (refusal, timeout, failures that name none of your files) go to stderr and, for Claude Code, as `{"systemMessage": "..."}` on stdout, which Claude Code shows to the user (stderr of an exit-0 hook is not shown). The other tools get the stderr text only; `factory-guard.sh` treats only exit 2 as a block, any other non-zero exit is reported and does not block.
- `OPEN_FACTORY_STOP_TIMEOUT` (seconds, default 300, capped at 320 so the run ends inside the 330 s hook timeout) caps the run with a plain-bash watchdog (no GNU `timeout` needed, so it works on stock macOS): the check runs in its own process group, which gets `TERM` and 5 s later `KILL` (the hook waits for the `KILL`, so a process that ignores `TERM` does not outlive it). A timeout is reported and never blocks.
- After 3 blocks in a row the agent is let stop (same bound as `fmt-check.sh`). Each hook keeps its own counter, so failures that alternate between `stack-check.sh` and `fmt-check.sh` are bounded per hook (at most 3 blocks each), not jointly. If the counter cannot be written, a retry (`stop_hook_active`) is reported and let through rather than blocked.
- `OPEN_FACTORY_STOP_CHECKS` (shared with `fmt-check.sh`) defaults to `test stack`; a list without `stack`, `none` or an empty value turns it off.
- **Auto-fix risk.** The hook runs the detected commands as they are. `ruff check .` rewrites files when your ruff config sets `fix = true`, and an npm `lint` script may run `eslint --fix` or `prettier --write`; then the Stop hook edits files the agent did not review. Keep fixing out of the check commands (or set `fix = false` / override the check in `.factory/stack.conf`, for example `python-ruff=ruff check --no-fix .`).
- Tests: `bash tests/hooks/run.sh` (stack-check section, stub `npm`).

## Override file

`.factory/stack.conf` holds one `name=command` per line (`#` comments). A name from the table (including a sub-project name such as `node-lint:apps/web`) replaces that check in both `--list` and `--run`; a new name adds a `custom` check. Names may use `A-Za-z0-9_.:/@+-` and cannot start with `-`. Commands run through `bash -c` in the project root. An empty command is rejected: a check cannot be disabled silently (delete the line you do not want only by replacing it with a real command, for example `go-vet=go vet -tags ci ./...`). Overriding a slow Java check (`java-maven`, `java-gradle`, or the same with `:DIR`) also drops its built-in quick compile sibling in that directory (`java-maven-compile`, `java-gradle-compile`), since you replaced how that project builds; override the sibling too if you want a quick compile with your own command. The line `java-quick=1` (or `0`) is an option, not a check: see the `--quick` paragraph at the top.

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

## Allow list for unattended runs

`scripts/factory-allowlist.sh [--cargo] < LIST` turns `factory-stack.sh --list` output into exact commands for an unattended agent's allow list, one per line. `scripts/factory-run.sh` runs the default branch's copy of it (see [factory-run.md](factory-run.md)); it holds the only table. Entries are chosen by check NAME; the listed command is only compared with the built-in form, so a check overridden in `stack.conf` (or with extra text) drops out, and command text from the list is never copied. Lines contain only `A-Za-z0-9._/:-` and spaces: no `*`, no `cd`, no `&&`.

| Check | Root command | Sub-project `<check>:DIR` command |
| --- | --- | --- |
| `node-<s>` (`lint`, `typecheck`, `test`, `format:check`) | `<pm> run <s>` | `npm --prefix DIR run <s>`, `pnpm --dir DIR run <s>`, `yarn --cwd DIR run <s>`, `bun --cwd DIR run <s>` |
| `python-ruff`, `python-mypy`, `python-pytest` | `ruff check .`, `mypy .`, `pytest` | `ruff check DIR`, `mypy DIR`, `pytest DIR` |
| same, uv project | `uv run --frozen ruff check .`, `uv run --frozen mypy .`, `uv run --frozen pytest` | `uv run --frozen --directory DIR ruff check .` (`mypy .`, `pytest`) |
| `go-fmt`, `go-vet`, `go-test` | `gofmt -l .`, `go vet ./...`, `go test ./...` | `gofmt -l DIR`, `go -C DIR vet ./...`, `go -C DIR test ./...` |
| `java-maven` (adds the compile form) | `mvn -q verify`, `mvn -q compile` | `mvn -q -f DIR/pom.xml verify` (and `compile`) |
| `java-gradle` (adds the compile form) | `./gradlew check` or `gradle check`, plus `-q compileJava` | root wrapper: `./gradlew -p DIR check`; own wrapper: `DIR/gradlew -p DIR check`; else `gradle -p DIR check` (plus `-q compileJava`) |
| `--cargo` (for other callers; `factory-run.sh` adds these four itself whenever `Cargo.toml` is committed at `HEAD`, without this script) | `cargo fmt --all -- --check`, `cargo clippy --workspace --all-targets -- -D warnings`, `cargo test --workspace`, `cargo check --workspace` | |

DIR must be relative, without `..`, not start with `-`, and use only `A-Za-z0-9._/-`; otherwise the row is skipped with a note on stderr. Custom checks, overrides and anything else without an exact form are skipped and counted in one stderr note; add them with `factory-run.sh --allow-cmd`. The exact sub-project forms assume the tools' documented directory flags (`npm --prefix`, `pnpm --dir`, `yarn --cwd`, `bun --cwd`, `uv run --directory`, `go -C` from Go 1.20, `gradle -p`, `mvn -f`); `ruff check DIR`, `mypy DIR` and `pytest DIR` run from the repo root, so config discovery can differ from `cd DIR`: mypy in particular reads only `mypy.ini`, `.mypy.ini`, `pyproject.toml` or `setup.cfg` in the current directory (then user-level config), so `mypy DIR` from the root ignores `DIR/pyproject.toml`'s `[tool.mypy]` and uses the root's config, if any; add the sub-project command you need with `--allow-cmd` (for example `mypy --config-file DIR/pyproject.toml DIR`) when that matters. `yarn --cwd DIR run <s>` is UNVERIFIED for Yarn 2+ (berry), where `--cwd` handling differs from Yarn 1; check it with your yarn version. Tested by `tests/allowlist/run.sh` (text in, text out; no tool runs).

Tested only with stub tools (`tests/stacks/run.sh`): real npm, pnpm, yarn, bun, uv, ruff, mypy, pytest, go, mvn and gradle were not run. Windows (PowerShell) has no equivalent. Bash 3.2 compatibility was kept by construction but not run on macOS.

## Overrides and detection errors

- An override of a sub-project check (`node-test:web=cmd`) keeps running in that project directory (`web`); `--list` shows it as `cd web && cmd`. Overrides of root checks run at the root.
- If `find` cannot read part of the tree (an unreadable directory), the script prints a warning and treats detection as incomplete, so `--require-complete` exits 3. Errors are no longer discarded.

## First-run behavior

- `pytest` exiting 5 (no tests collected) prints a NOTE and passes, so a fresh project is not red. Other pytest failures still fail.
- A failing `node-*` check prints a hint to run your package manager's install first; a missing Python tool hints at `uv sync` or `pip install`; a failing ruff check hints at `ruff check --fix .`.
- The installer ships `scripts/factory-allowlist.sh` and ignores `.gradle/`. Unattended runs read both scripts from the default branch, so commit the kit there first.

A Markdown-only repo (no other stack detected, `scripts/factory-docs.sh` installed) gets one check, `docs-links: bash scripts/factory-docs.sh`: broken relative links and anchors, plus markdownlint when installed. It does not count as a stack for the Rust-agents decision at install time.
