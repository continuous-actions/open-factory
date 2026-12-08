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

The command text the stack script prints (flags, `cd dir &&`) is never copied, so a `.factory/stack.conf` override that is not one of these exact commands is simply not allowed. Sub-project checks (`node-test:web`) are not allowed unattended; the job logs a warning with their count. No `factory-stack.sh` on the default branch means no stack commands (only the Rust entries, if `Cargo.toml` exists). The list becomes the job output `tools`; the agent jobs check out the same commit it was built from. Exact entries stop the agent from typing other commands or flags (`pytest -q tests/x.py` is refused, only `pytest` runs), but they are not containment: the agent can edit the scripts and configuration those commands run (`package.json` scripts, `conftest.py`, `build.rs`, `Makefile`), so an allowed command can run anything. The boundary is the job's read-only token, the runner and, for Codex, its sandbox.

`bash scripts/factory-check.sh *`, `python3 -I scripts/factory-memory.py brief *` and `check`, and `git status/diff/log/add/commit` are always on the Claude list.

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
- the allowlist script itself, run against local fixture repositories: Rust, Node (npm and pnpm), Python, Go; no cargo entries without `Cargo.toml`; sub-project and `stack.conf` commands with other text are refused; no stack script means no stack commands;
- every action is pinned by full commit SHA; the post-agent steps, run from the workflow text against fixture repositories (`tests/factory-workflow/collect.sh`): a nested repository with `core.fsmonitor` fails the job without running it, a poisoned top-level `.git/config` does not run, symlinked or oversized outputs and a symlinked `factory-out` are not uploaded; the publish script refuses gitlinks;
- mutants (a wildcard entry, copying the listed command, a write token on any agent job, Codex not opt-in, unpinned or `danger-full-access`, plain `git` after the agent, no nested-repo check, uploading the checkout, a symlink copied) are caught.

Not verified: a live run of either action; that the Codex sandbox can read the issue file under `$RUNNER_TEMP`; that `codex-action`'s own write-access check works with a `contents: read` token; that `drop-sudo` leaves the later commit and bundle steps working. The Codex SHA (tag `v1.14`) was read with `git ls-remote` on 2026-12-07 and its inputs from that commit's `action.yml`. The `claude-code-action`, `upload-artifact` (v4.6.2) and `download-artifact` (v4.3.0) SHAs were read the same way on 2026-12-07. Keep branch protection on the default branch ([unattended.md](unattended.md)).
