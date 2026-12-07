# Issue to pull request

Label an issue `factory` and an agent works it and a separate job opens a **draft** pull request. Claude Code is the default; Codex is opt-in. Nobody has to type `claude -p` or `codex exec`. Nothing is merged.

## Per-agent setup

| | Claude Code (default) | Codex (opt-in) |
| --- | --- | --- |
| Turn it on | nothing (default) | repository variable `OPEN_FACTORY_AGENT` = `codex` (Settings, Secrets and variables, Actions, Variables) |
| Secret | `ANTHROPIC_API_KEY` | `OPENAI_API_KEY` |
| Action | `anthropics/claude-code-action@d305b0f2…` (v1, full SHA) | `openai/codex-action@306c6a19…` (v1.14, full SHA), installing `@openai/codex` 0.174.0 |
| App | the Claude GitHub App (`claude-code-action`'s standard setup; this workflow passes the workflow token, so check whether your setup still asks for it) | none |
| What limits commands | `--allowedTools`: exact verification commands for your stack plus a few `git` and factory script entries, enforced by Claude Code | the Codex sandbox (`workspace-write`: writes only inside the checkout, network off by default) and `safety-strategy: drop-sudo`. There is no per-command list; the same command list is given in the prompt as guidance only |
| Caps | `--max-turns 60`, `--max-budget-usd 10`, 45 minute job timeout | 45 minute job timeout only (no turn or spend cap) |
| Commits | the agent commits locally; `.git/config` is restored from before the run before any later `git` command | the agent leaves changes in the working tree; a workflow step commits them using a copy of `.git` taken before Codex ran |

Both jobs have a read-only token and hand the same bundle to the same `publish` job.

## What you need
- The secret and setup for the agent you chose (table above).
- The Actions setting "Allow GitHub Actions to create and approve pull requests" turned on.
- A person with write access to apply the label. PRs opened with the workflow token do not start your CI on their own (see below).

## Set up
1. Install the workflow with `install.sh --tool claude --workflow` (or `install.ps1 -Tool claude -Workflow`). It is off by default because it needs the secret and settings below. Or copy `.github/workflows/factory.yml` by hand.
2. Enable Settings, Actions, General, "Allow GitHub Actions to create and approve pull requests" (off by default; without it the draft PR cannot be opened). Add the secret for your agent and a label `factory`; for Codex also set the variable `OPEN_FACTORY_AGENT` to `codex`.
3. `--workflow` also installs `scripts/factory-publish.sh` (copy it by hand otherwise); commit it to the default branch. The checkout steps detect SHA-1 or SHA-256 repositories themselves. Commit `scripts/factory-stack.sh` (and `.factory/stack.conf` if you use one) to the default branch too: the allowed verification commands come from there (next section). You do not edit `--allowedTools` for your stack.
4. Write an issue with a goal and acceptance criteria, then add the label.

The pull request is created with the workflow token, so GitHub does not start your CI on it. After reading the diff, close and reopen the PR (or push to it) to start CI (it runs agent-written code with repository secrets), or switch the publish job to a GitHub App token.

## Which commands the agent may run
A trusted `allowlist` job runs first. It checks that the person who added the label has write access, checks out the **default branch** (never the issue or a PR), runs `bash scripts/factory-stack.sh --list --no-rust` there with a minimal environment, and maps each check **name** through a fixed table of exact commands, the same table `scripts/factory-run.sh` uses:

| Stack | Allowed (exact, no `*`) |
| --- | --- |
| Rust, only when `Cargo.toml` exists on the default branch | `cargo fmt --all -- --check`, `cargo clippy --workspace --all-targets -- -D warnings`, `cargo test --workspace`, `cargo check --workspace` |
| Node (`lint`, `typecheck`, `test`, `format:check` scripts) | `npm run <script>` (or `pnpm`, `yarn`, `bun` per lockfile) |
| Python | `ruff check .`, `mypy .`, `pytest` |
| Go | `gofmt -l .`, `go vet ./...`, `go test ./...` |
| Java | `mvn -q verify`, `./gradlew check` or `gradle check` |

The command text the stack script prints (flags, `cd dir &&`) is never copied, so a `.factory/stack.conf` override that is not one of these exact commands is simply not allowed.

**Sub-projects (monorepos).** When the default branch has `scripts/factory-allowlist.sh`, the job runs `bash scripts/factory-allowlist.sh [--cargo] < stack-list` there instead of the table above (`--cargo` when `Cargo.toml` exists; same minimal environment and 60 second limit). It prints one exact command per line, sub-projects included (`pnpm --dir web run lint`, `go -C svc/api test ./...`). Each line must pass the list's character check (letters, digits, space and `.:/_-`; no `*`, quotes, `;`, `&`, `|`, `$` or redirections) and must not start with `-`; a failing line is dropped with a warning. If the script fails, the job falls back to the table with a warning. Without the script, sub-project checks (`node-test:web`) are not allowed unattended and the job logs a warning with their count. No `factory-stack.sh` on the default branch means no stack commands (only the Rust entries, if `Cargo.toml` exists). The list becomes the job output `tools`; the agent jobs check out the same commit it was built from. Exact entries stop the agent from typing other commands or flags (`pytest -q tests/x.py` is refused, only `pytest` runs), but they are not containment: the agent can edit the scripts and configuration those commands run (`package.json` scripts, `conftest.py`, `build.rs`, `Makefile`), so an allowed command can run anything. The boundary is the job's read-only token, the runner and, for Codex, its sandbox.

`bash scripts/factory-check.sh *`, `python3 -I scripts/factory-memory.py brief *` and `check`, and `git status/diff/log/add/commit` are always on the Claude list.

## Dependencies: installed before the agent starts
The allowed `npm run test` or `pytest` only pass if the toolchain and dependencies are there, and Codex's sandbox has no network, so both agent jobs set them up in trusted steps **before** the agent runs. The `allowlist` job decides what to set up from the default-branch commit: the root plus every sub-project directory the stack list names (names with characters outside `A-Za-z0-9._/-`, `..`, a leading `-` or a symlink are skipped), and in each the lockfile it finds.

| Found on the default branch | Toolchain step (pinned by full commit SHA) | Install (`auto`) | `ignore-scripts` |
| --- | --- | --- | --- |
| `package-lock.json` / `npm-shrinkwrap.json` | `actions/setup-node` v7.2.0 (`.nvmrc` or `.node-version`, else Node 24) | `npm ci` | `npm ci --ignore-scripts` |
| `pnpm-lock.yaml` | same, pnpm through `corepack enable` | `pnpm install --frozen-lockfile` | `+ --ignore-scripts` |
| `yarn.lock` (`.yarnrc.yml` means Yarn Berry) | same, yarn through corepack | `yarn install --frozen-lockfile` (classic) or `yarn install --immutable` | `--ignore-scripts` (classic), `YARN_ENABLE_SCRIPTS=false` (Berry) |
| `uv.lock` | `actions/setup-python` v7.1.0 and `astral-sh/setup-uv` v10.4.2 | `uv sync --frozen`; each `.venv/bin` is put on `PATH`, the root one first | `uv sync --frozen --no-build --no-install-project` |
| `requirements.txt` (no `uv.lock`) | `actions/setup-python` (`.python-version`, else 3.13) | `python -m pip install -r requirements.txt` | `+ --only-binary=:all:` |
| `go.mod` | `actions/setup-go` v7.1.0 (version from the first `go.mod`) | `go mod download` | same (runs no package code) |
| `pom.xml` / `build.gradle(.kts)` | `actions/setup-java` v6.3.0 (Temurin; `.java-version`, else 21) | `mvn -B -q dependency:go-offline` / `./gradlew --no-daemon -q dependencies` (best effort) | skipped (build files are code) |

Each install runs in its own directory with a 10 minute limit and is best effort: a failure is a warning, and `$RUNNER_TEMP/in/setup.txt` (which the prompt points the agent at) lists what was installed and what failed, so the PR description can say which checks could not run. `node_modules/`, `.venv/` and `.yarn/install-state.gz` are added to `.git/info/exclude` so installed files never reach the agent's commit; a warning is logged if an install changed tracked files. Bun lockfiles, Poetry, and `pyproject.toml` without `uv.lock` or `requirements.txt` get no install.

**Security.** `auto` runs the default branch's package lifecycle scripts (`postinstall`, Python build backends, Gradle build files) on the runner. That code is already on the default branch, so it is as trusted as the workflow itself, not agent output; but a compromised dependency in your lockfile runs here too, as it would in your CI. The install step's environment holds no secret: only the plan and the mode are passed in, the API keys are given to the agent step alone, the checkout did not persist the read-only token, and `GITHUB_TOKEN`, `GH_TOKEN` and `ACTIONS_*` token variables are removed from each install command's environment. No dependency cache is saved from these jobs (the agent runs later in the same job and could poison a saved cache that other workflows restore): caching is off for Node, uv and Go, and `setup-java` restores a Gradle or Maven cache read-only.

**Repository variable `OPEN_FACTORY_SETUP`:**
- `auto` (default, also when unset): toolchains and installs as above.
- `ignore-scripts`: toolchains, and installs with lifecycle scripts and source builds disabled where the tool supports it (right column). Packages that need a build step (native modules, `esbuild`'s binary) may then not work. An unknown value is treated as `ignore-scripts`, with a warning.
- `off`: no toolchain step and no install; the agent gets the bare runner image, as before.

**Optional Postgres.** Set the repository variable `OPEN_FACTORY_POSTGRES` to `true` to start a throwaway `postgres:17` service (pinned by image digest) and set `DATABASE_URL=postgresql://postgres:postgres@localhost:5432/postgres` for the agent. The password is a fixed throwaway value; the database lives only as long as the job. When the variable is not `true` the service image is empty, so no container starts.

## How it is split
- **`allowlist` job:** read-only token, runs no agent. Builds the command list above.
- **`agent` job (Claude) or `codex` job (Codex):** read-only token, so it cannot push, comment or merge. It sees the issue text as it was when the label was applied (later edits and comments are never read), and only runs the tools in `--allowedTools` (Claude) or inside the Codex sandbox. It commits locally (Codex: a workflow step commits) and writes the PR description. After the agent, every `git` command runs with `core.fsmonitor=false`, `core.hooksPath=/dev/null` and submodules ignored, and the job fails if any `.git` exists below the top level (a planted nested repository could otherwise run its own config outside the sandbox). Only `result.bundle`, `pr-body.md` and `question.md`, each a regular file (not a symlink) under a size cap, are copied into a fresh directory outside the checkout and uploaded, kept for one day.
- **`publish` job:** write token, runs no agent code. It refuses a bundle that does not build on the starting commit, or touches `.github/`, agent settings or hooks (renames and case variants included; also skills, `AGENTS.md`, `.mcp.json`), or adds a submodule or nested repository (a gitlink, mode 160000), or whose added lines contain an obvious secret, pushes one branch `factory/issue-N`, and opens a draft PR. If the agent wrote a question instead, it comments it on the issue.
- Caps: see the per-agent table. The label must be applied by a person with write access (checked in the `allowlist` job; `codex-action` checks it again).

## What it does not do
The allow list is not a sandbox. The agent can write code and run `cargo test`, `npm run test` or `pytest`, and that code (including `package.json` scripts, `conftest.py` and `build.rs` the agent edited) runs on the runner with your API key reachable and open network access. Codex's sandbox is stronger on paper (no network, writes only in the checkout, sudo dropped) but has no per-command list, and no turn or spend cap. Untrusted issue text could try to steer it there. Use the reduction above (no write token in that job), keep production credentials off the runner, and treat every run as unreviewed code until a person reads the PR. GitHub-hosted runners give code the agent runs passwordless `sudo`, and the run happens in the default-branch context, so such code could also poison Actions caches (for example `rust-cache`) that your other workflows restore. Do not restore shared caches in workflows that hold secrets, or use a runner without `sudo` for the agent job. Runs for the same issue are serialized by a workflow-level concurrency group (publish included, never cancelled), but GitHub keeps only one pending run per group; delete the `factory/issue-N` branch before re-labeling.

## Status
UNVERIFIED end to end for both agents: it needs your API keys and the actions, which this repository's CI cannot supply.

What is verified, by `tests/factory-workflow/run.sh` in CI:
- the workflow parses; every job except `publish` has no write permission; the Codex job is opt-in, pinned by full SHA, `workspace-write` or narrower, never `unsafe`, and uses `OPENAI_API_KEY`;
- the allow list comes only from the `allowlist` job output, is built after a default-branch checkout with `factory-stack.sh --list`, and every table entry is an exact command without `*`;
- the allowlist script itself, run against local fixture repositories: Rust, Node (npm and pnpm), Python, Go; no cargo entries without `Cargo.toml`; sub-project and `stack.conf` commands with other text are refused; no stack script means no stack commands; a `scripts/factory-allowlist.sh` on the base is used (with `--cargo` and the stack list on stdin), its lines with other characters are dropped, and a failing one falls back to the table; the setup plan names each lockfile and its directory, skips unsafe directory names, and enables only the detected toolchains;
- the setup steps (static): every toolchain action is pinned, conditional on a detected stack and on `OPEN_FACTORY_SETUP` not being `off`, runs before the agent (and, for Codex, before the `.git` snapshot), gets no secret and saves no cache; the install step is identical in both jobs and its environment is only the plan and the mode; the Postgres service is opt-in and digest-pinned;
- the install step, run from the workflow text with stub package managers (`tests/factory-workflow/setup.sh`): each lockfile is installed in its directory with the right command; no token reaches any install command; `ignore-scripts` adds the flags and skips Maven and Gradle; an unknown mode falls back to `ignore-scripts`; a failed install is a warning reported in `setup.txt`; plan entries outside the checkout, with a leading dash or through a symlink are skipped; a plan with unexpected characters runs nothing; installed directories are excluded from the commit;
- every action is pinned by full commit SHA; the post-agent steps, run from the workflow text against fixture repositories (`tests/factory-workflow/collect.sh`): a nested repository with `core.fsmonitor` fails the job without running it, a poisoned top-level `.git/config` does not run, symlinked or oversized outputs and a symlinked `factory-out` are not uploaded; the publish script refuses gitlinks;
- mutants (a secret in the install step, a setup step that ignores `off` or saves a cache, an unpinned setup action or Postgres image, installs moved after the Codex agent, an unchecked `factory-allowlist.sh` line, a wildcard entry, copying the listed command, a write token on any agent job, Codex not opt-in, unpinned or `danger-full-access`, plain `git` after the agent, no nested-repo check, uploading the checkout, a symlink copied) are caught.

Not verified: a live run of either action; any of the setup actions or installs on a real runner (the corepack, Yarn Berry, `uv --no-build --no-install-project` and Gradle commands were only run against stubs); that an empty service `image` really starts no container; that Codex's sandbox can reach the Postgres service on `localhost` (its network is off, which may block it) or sees the `.venv/bin` added to `PATH`; that the Codex sandbox can read the issue file under `$RUNNER_TEMP`; that `codex-action`'s own write-access check works with a `contents: read` token; that `drop-sudo` leaves the later commit and bundle steps working. The Codex SHA (tag `v1.14`) was read with `git ls-remote` on 2026-12-07 and its inputs from that commit's `action.yml`. The `claude-code-action`, `upload-artifact` (v4.6.2), `download-artifact` (v4.3.0), `setup-node` (v7.2.0), `setup-python` (v7.1.0), `setup-uv` (v10.4.2), `setup-go` (v7.1.0) and `setup-java` (v6.3.0) SHAs were read the same way on 2026-12-07, and the setup actions' inputs from each commit's `action.yml`. The `postgres:17` digest is the multi-arch index digest Docker Hub returned on 2026-12-07. Keep branch protection on the default branch ([unattended.md](unattended.md)).
