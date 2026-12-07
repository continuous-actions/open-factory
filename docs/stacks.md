# Stack-aware gate

`scripts/factory-check.sh` always runs the Rust checks (panic scan, fmt, clippy). For every other stack it calls `scripts/factory-stack.sh`, which detects stacks from manifests in the project root and runs their checks.

```
scripts/factory-stack.sh --list [--no-rust] [--quick]   # stack<TAB>name<TAB>command
scripts/factory-stack.sh --run  [--no-rust] [--quick]   # run them; exit 1 if any fails
```

A missing tool or a failing command is a FAIL (a missing tool exits 127 and is reported as such). Nothing is skipped silently. `--quick` drops the slow checks (tests, `mvn verify`, `gradle check`), matching `factory-check.sh --quick`, so the pre-commit hook stays fast.

## Detection

| Manifest | Checks (name: command) |
| --- | --- |
| `Cargo.toml` | handled by `factory-check.sh` itself (`--no-rust` hides it from the stack script) |
| `package.json` | for each script it defines among `lint`, `typecheck`, `test`, `format:check`: `node-<script>: <pm> run <script>`. `<pm>` is pnpm (`pnpm-lock.yaml`), yarn (`yarn.lock`), bun (`bun.lockb`/`bun.lock`), else npm. npm's placeholder "no test specified" script is ignored. Needs `jq`. |
| `pyproject.toml`, `requirements*.txt`, `setup.cfg`, `setup.py` | `python-ruff: ruff check .` if ruff is configured (`[tool.ruff]`, `ruff.toml`) or in a requirements file; `python-mypy: mypy .` likewise; `python-pytest: pytest` if configured, in requirements, or a `tests/` dir or `conftest.py` exists |
| `go.mod` | `go-fmt` (fails if `gofmt -l .` lists files), `go-vet: go vet ./...`, `go-test: go test ./...` |
| `pom.xml` | `java-maven: mvn -q verify` |
| `build.gradle(.kts)` | `java-gradle: ./gradlew check` if `gradlew` is executable, else `gradle check` |

A stack with no checks to run (for example a Python repo with no configured tool) counts as not detected.

## Override file

`.factory/stack.conf` holds one `name=command` per line (`#` comments). A name from the table replaces that check; a new name adds a `custom` check. Commands run through `bash -c` in the project root. An empty command is rejected: a check cannot be disabled silently (delete the line you do not want only by replacing it with a real command, for example `go-vet=go vet -tags ci ./...`).

**In CI this file must come from the default branch, never from the pull request under test.** A PR that edits it could swap every check for `true`, or run arbitrary code on the runner. Check it out from the base branch (or compare it with the base copy) before running the gate. Locally it is your own file and is trusted.

## When nothing is checked

If there is no `Cargo.toml` and no stack check at all, `factory-check.sh` prints `factory-check: NOTHING CHECKED (no supported stack detected)` instead of `ok` and exits 0. Pass `--require-checks` (recommended in CI) to exit 1 instead. The existing memory check does not count as a check.

## Limits

- Detection looks at the project root only. Monorepo sub-projects need `stack.conf` entries such as `web-test=cd web && npm test`.
- `--changed` and `--staged` scope only the Rust panic scan; stack checks always cover the whole project.
- Node script names are fixed (`lint`, `typecheck`, `test`, `format:check`); the manifest contents are never interpolated into a shell command. `stack.conf` commands are shell strings by design.
- There is no panic-scan equivalent for non-Rust code; the gate runs your linters and tests, nothing more.

## UNVERIFIED

Tested only with stub tools (`tests/stacks/run.sh`): real npm, pnpm, yarn, bun, ruff, mypy, pytest, go, mvn and gradle were not run. Windows (PowerShell) has no equivalent. Bash 3.2 compatibility was kept by construction but not run on macOS.
