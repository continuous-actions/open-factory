# factory-run: capped headless runs

`scripts/factory-run.sh` starts one unattended run of Claude Code, Codex, Gemini CLI or Cursor CLI (`cursor-agent`) with the same guard rails, whichever tool you use. It builds the tool's headless command, applies caps, runs it on its own branch under a wall-clock timeout, and leaves a run record. It never merges and never pushes to `main`. Needs bash, git and jq.

## Quick start
```bash
# See exactly what would run (runs nothing, writes nothing):
scripts/factory-run.sh "Fix the flaky retry test in crates/net" --tool claude --dry-run

# Run it (defaults: 40 turns, 10 USD, 60 minutes):
scripts/factory-run.sh tasks/retry.md --tool claude

# Look at a plan first, then approve it:
scripts/factory-run.sh tasks/retry.md --tool codex --plan-first
scripts/factory-run.sh --approve 20260101-0930-retry
```
The task is literal text (a positional argument is always literal, even if it happens to name a file), `-` for stdin, or `--task-file FILE` (resolved relative to where you ran the command). The task is written to a temp file and handed to the tool on stdin inside a fixed wrapper (never merge, never push to main, stop and record a blocking question). It is never placed in a shell string or in an `eval`, and (except for Cursor, below) never on a command line, so quotes, newlines and `$(...)` in a task stay plain text.

| Option | Meaning |
|---|---|
| `--tool claude\|codex\|gemini\|cursor` | required |
| `--max-turns N`, `--max-budget-usd N`, `--timeout-min N` | caps; defaults 40, 10, 60 |
| `--plan-first` | read-only pass; stops for approval |
| `--task-file FILE` | read the task from FILE |
| `--approve ID [--plan-sha SHA]` | run the approved plan (task, tool and caps come from the plan record); `--plan-sha` is needed only if you edited the plan, and must be the sha256 of the edited file |
| `--usage-total [--since YYYY-MM-DD]` | no task: print token, cost and turn totals from the run records (see Cost visibility) |
| `--dry-run` | print the command, run nothing |
| `--sandbox` (or env `OPEN_FACTORY_SANDBOX=1`) | opt-in: run only the agent tool inside `scripts/factory-sandbox.sh` (see Sandbox below) |
| `--ignore-breaker` | run even though the last 3 runs all failed (see Kill switch and retry breaker) |
| `--allow-high` | permit caps above the hard maxima (200 turns, 50 USD, 480 minutes) |

## What it refuses (exit 2)
- A dirty working tree, including untracked files. The message lists every dirty path. Exactly three things are ignored, and only when untracked: files under `.factory/runs/`, the file `.open-factory/audit.enabled` and files under `.open-factory/audit/`. Exact paths, no prefix globs. Nothing else.
- A second run in a checkout while `.factory/runs/.tree.lock` is held. The lock is an atomic `mkdir` holding pid, start time, hostname and process start time; it is stale only when the pid is dead or its start time differs, and the exit trap removes it. Run records (which an agent can write) never block.
- A symlinked `.factory`, `.factory/runs` or record file: nothing is ever written through a symlink (files are written to a temp file inside the real directory, then renamed).
- A branch name outside `[A-Za-z0-9._/-]`.
- Running on a protected branch (the remote default from `origin/HEAD`, `main`, `master`, `trunk`, `develop`, `release*`) or a detached HEAD: it creates and switches to `factory/<run id>` instead (`--dry-run` only says it would).
- Zero, non-numeric or negative caps, and caps above the hard maxima unless `--allow-high`.
- `--approve` for an unknown id, a run already approved, running or interrupted, a task or plan whose sha256 no longer matches the plan record, a HEAD that moved since planning, or a different branch than the plan ran on.

Exit codes otherwise: the tool's own code, 124 when the timeout killed it, 130/143 when the runner got SIGINT/SIGTERM (outcome `interrupted`), 3 when the default branch moved during the run (outcome `main_modified`). The timeout is wall-clock and enforced by the script for all tools: the tool runs in its own process group (`setsid`), and on timeout or interrupt the whole group gets SIGTERM, then SIGKILL after 3 seconds, so grandchildren die too. Without `setsid` (stock macOS) the runner walks the process tree with `pgrep -P` instead, which cannot catch a child that detaches itself. `OPEN_FACTORY_RUN_TIMEOUT_SECS` is a test hook honoured only with `OPEN_FACTORY_RUN_TEST=1`; otherwise the timeout is always `--timeout-min`.

## What actually enforces safety
Be plain about this: the prompt and the allow list are not the boundary. Enforcement is (1) **branch protection on the remote** (no direct pushes to the default branch, required review) and (2) the **main-branch check**: before launch the runner records the local and `origin` SHAs of the default branch (`origin/HEAD`, `main`, `master`, `trunk`, `develop`); after the run it compares them (`git ls-remote`; skipped with a note in `main_check.remote` when offline or no remote) and records `main_sha_unchanged` (`true`, `false` or `null`). A change makes the run `main_modified`, exit 3. This detects a push; it cannot undo one, so protect the branch.

The Claude allow list permits `git push origin HEAD:refs/heads/<this run's exact branch>` and no other push pattern (no `*`, so no flags and no extra refspecs). For stacks other than Rust the runner reads `scripts/factory-stack.sh --list`, `scripts/factory-allowlist.sh` and `.factory/stack.conf` from the **default branch only**, never HEAD or the working tree. The default branch is resolved to a commit SHA, never trusted by name: `git ls-remote --symref origin HEAD` when the remote is reachable (local refs and `.git/refs/remotes/origin/HEAD` are ignored), otherwise only the local branch named exactly `main` or `master`, whose SHA is recorded in `.factory/runs/.guard.json` at launch and compared after the run (`default_branch_moved` in the run record). If the local ref differs from the recorded value, or a run moved it, stack extraction is refused (no stack commands) until you check it and delete `.guard.json`; with a remote this check does not apply. That SHA is what `git archive` extracts: the agent can commit to a reused feature branch, and this script runs outside the agent's sandbox. If the default branch has no `scripts/factory-allowlist.sh` (kit update not merged yet), no stack entries are added and the runner prints why. The four exact cargo entries do not depend on any of this: they are added whenever `Cargo.toml` is committed at `HEAD` (deduplicated if the allow list prints them too). The default branch is extracted with `git archive` into a private scratch dir and its scripts run there (`factory-stack.sh --list --no-rust`, then `factory-allowlist.sh`), with a minimal environment (`env -i` and the fixed `PATH=/usr/local/bin:/usr/bin:/bin`, never the inherited one); this read-only step also happens in `--dry-run`, and nothing else executes in a dry run. `factory-allowlist.sh` holds the only table of exact commands, chosen by check NAME (see [stacks.md](stacks.md#allow-list-for-unattended-runs)): root checks such as `pnpm run lint`, `uv run --frozen pytest`, `go vet ./...`, `mvn -q verify`, `./gradlew check`, and one command per sub-project check with no `cd` or `&&` (`npm --prefix web run lint`, `go -C services/go test ./...`, `./gradlew -p java/app check`). The text the list prints (extra flags, `cd dir &&` forms) is never copied, and the runner drops any line it gets back that has a character outside `A-Za-z0-9._/:-` and space. Every entry is exact, with no trailing `*`, so no extra arguments (`pytest --basetemp`, `ruff --output-file`, `mvn verify deploy`, `gradle check publish`, `go vet -vettool`) can ride along. Checks with no exact form (custom or overridden in `stack.conf`, or a directory name outside `A-Za-z0-9._/-`) are skipped with a note; add each one you want with a repeatable `--allow-cmd 'EXACT COMMAND'` (plain characters only; no `*`, `,`, `;`, `&`, `|`, `$`, backtick, `<`, `>`, parentheses, quotes or newlines). No entry is a package-manager install command (`npm install`, `pip install`, `uv sync`) or `curl`. Several allowed entries still install or download: `uv run --frozen ...` creates `.venv` and installs the packages pinned in `uv.lock` plus the project itself (`--frozen` only stops it from resolving or rewriting the lock), and `mvn`, `gradle`, `go` and `cargo` fetch dependencies. `--dry-run` prints the final list. **These all execute agent-written code** (build scripts, proc macros, tests) with your user's privileges and network. The allow list therefore cannot contain a determined agent: run the tool in a container or VM, or apply the sandbox settings fragment `docs/examples/unattended-settings.json` (see [security.md](security.md)). Codex, Gemini and Cursor caps for turns and spend are **not enforced** (`caps.enforced: false` in the record, and a warning on every real run); only the timeout and the tool's own sandbox apply (Cursor has no sandbox here: its run pass is `--force`, which runs commands without asking, so use a container or VM).

## Kill switch and retry breaker
An unattended loop (cron, a scheduler, an issue bot) must be stoppable and must not retry a failing run forever.
- **Kill switch:** `touch .factory/STOP` refuses every new run (exit 2), including dry runs, in that checkout and in all its lane worktrees (the main checkout's file counts). `factory-lanes.sh run` also refuses while the main checkout's file exists (checked once, before any lane starts). Delete the file to resume. It does not interrupt a run already in progress; send that runner Ctrl-C or SIGTERM.
- **Retry breaker:** when the last 3 finished runs (by start time) all ended `failed`, `timed_out` or `main_modified`, the runner refuses (exit 2) until you read those records, fix the cause and pass `--ignore-breaker`. Records started in the future are ignored. The breaker reads only this checkout's records, so a fresh lane worktree or clone starts with none (lane results are copied back into the main checkout as `lane-*` records, which do count there). Any `completed` run resets it; `git_state_modified` counts neither way; `interrupted`, `running` and `plan_ready` records are not counted.
Both are checked by the runner outside the agent, but run records are files the agent can write, so the breaker is a loop brake, not a security boundary.

## Parallel work
One checkout is one working tree: the runner refuses to start while another run holds the tree lock. For parallel runs, give each its own git worktree with `scripts/factory-lanes.sh` and run `scripts/factory-run.sh` from inside that lane directory (no `--cwd` option is needed or offered). A lane worktree has its own branch (kept as is unless it is protected or detached), its own `.factory/runs` records and its own dirty-tree check, so lanes never block each other.

## Usage in the record
`usage` is `null` for tokens, cost and turns, with a `note`, whenever the tool did not report usage or the run failed before it produced any (tool crash, non-zero exit with all-zero counters). It is never recorded as 0 tokens, 0 cost or 1 turn.

## Plan first
`--plan-first` runs a read-only pass (Claude: `Read,Glob,Grep` only; Codex: `--sandbox read-only`; Gemini: `--approval-mode plan`; Cursor: `--mode plan`, a prompt-level mode this runner cannot enforce, so after a Cursor plan pass the runner requires a clean tree and an unmoved HEAD and otherwise records `outcome: failed` (exit 3), writes no plan, and reverts nothing), writes `.factory/runs/<id>.plan.md` and `<id>.task.md`, records `outcome: plan_ready` with the sha256 of the plan and task and the HEAD sha, prints the plan sha and stops. Then `--approve <id>`: the runner copies the plan and task to a private temp dir, verifies their sha256, the stored HEAD and branch, claims a one-shot lock, marks the record `outcome: running` and only then launches, so an interrupted or concurrent approve is refused. If you edit the plan, pass `--approve <id> --plan-sha <sha256 of the edited file>`; the record keeps both shas and `edited_after_planning: true`. The approve pass keeps the plan pass's caps unless you override them.

## Run record
`.factory/runs/<id>.json` extends [run evidence](run-evidence.md) (`goal`, `status` built or blocked with `blocked_on`, `acceptance`, `checks`, `reviews`, `usage`; tokens include cache creation and read tokens, and an exit 0 with all-zero counters records null with a note) with `id`, `tool`, `branch`, `started`, `ended`, `exit_code`, `timed_out`, `outcome` (`running`, `completed`, `failed`, `timed_out`, `interrupted`, `main_modified`, `plan_ready`), `head_sha`, `main_sha_unchanged` and `main_check`, `caps.enforced`, `phase`, `caps`, `plan` and a `docs` line. `acceptance`, `checks` and `reviews` stay empty: the tool's own `audit-deliver` step fills them in. The tool's raw stdout and stderr are not stored. The agent's final report is kept (non-plan passes) as `<id>.report.md`, first 20 KB with well-known token shapes redacted, and its list items under a "Harness problems" heading (placeholders such as "None" dropped; at most 20 lines of 300 characters) go into `harness_problems`.

`.factory/runs/` holds records, plans and locks: **do not commit it**. The runner writes `.factory/runs/.gitignore` containing `*` when it creates the directory.

### Cost visibility
`usage` holds `tokens`, `cost_usd`, `turns` and a `note`. Claude reports these in `claude -p --output-format json`, so they are recorded. Codex runs as `codex exec --json`: the runner reads its JSONL events and records `tokens` (input + output; cached input is part of input), `input_tokens`, `output_tokens` and `turns` from the `turn.completed` events (summed), or from the last `token_count` event when there are none; `cost_usd` stays `null`. The final agent message becomes the plan text. If the output has no usable usage (an older CLI, a different event shape, unparsable lines), `usage` is `null` with a note and the run is not failed. For Cursor the runner reads `.result` from `cursor-agent --output-format json` and records tokens only if the JSON has a numeric `.usage` input/output pair (`input_tokens`/`output_tokens` or camelCase); otherwise, and always for cost and turns, `null` with a note. For Gemini, and for Codex cost, the runner records `null` with a note: read per-task cost from the vendor's usage dashboard or export for the run's `started` to `ended` window. `usage` is the latest pass; `usage_passes` lists every pass (plan, then run) so an approve never overwrites the plan pass's usage. Spend is only capped by the tool (Claude's `--max-budget-usd`); Codex and Gemini get the timeout and their sandbox setting, Cursor the timeout only, so use a low `--timeout-min` there.

### Totals across runs
`scripts/factory-run.sh --usage-total [--since YYYY-MM-DD]` needs no task. It reads `.factory/runs/*.json` (skipping symlinks and unparsable files; `--since` compares the record's `started` date), never starts a tool and writes nothing, and handles record content as data through `jq` only. Per tool and overall it prints `runs` (records), `passes` (usage entries: a plan-first run has two), and for tokens, `cost_usd` and turns the sum of the numbers that were reported plus `(unreported N)`, the count of passes where the value was `null`. Nulls are never added as 0: a column with nothing reported prints `none reported`. Totals are only as good as what each tool reports (Gemini nothing, Codex no cost, Cursor see above), so treat them as a floor, not a bill. Records an agent could write are not trusted for anything but this report. Lane runs (`factory-lanes.sh run`) are counted too: it copies a data-only subset of each lane's record into the main `.factory/runs/` as `lane-<run>-<lane>-<id>.json` (see [parallel-lanes.md](parallel-lanes.md)).

## Audit log
When the audit layer is enabled (`OPEN_FACTORY_AUDIT=1` or `.open-factory/audit.enabled`, see [audit-log.md](audit-log.md)), the runner decides that itself, before the tool starts, and takes a private copy of the hook as committed at `HEAD` (temp dir mode 700, outside the repo). It pipes a `pre` and a `post` event (tool `factory-run`, run id as session, caps in the command text, exit code on `post`) through that copy only, so the lines share the hook's schema, redaction and hash chain, and nothing the agent writes into the repo during the run is ever executed. If audit is not enabled, or the hook is not committed, nothing runs. The tool's own actions are logged by that tool's hooks as before.

## Per-tool commands
| Tool | Command built | Turn cap | Spend cap | Status |
|---|---|---|---|---|
| Claude Code | `claude -p --max-turns N --max-budget-usd N --permission-mode dontAsk --allowedTools <narrow list> --output-format json`; prompt on stdin | yes | yes | flags checked against `claude --help` (2.x); the allow list is the one in [unattended.md](unattended.md) (cargo, git add/commit, push only to the run's exact branch, `gh pr create/view/checks`); no live run |
| Codex | `codex exec --json --sandbox workspace-write --cd <repo> -`; prompt on stdin | no | no | UNVERIFIED: CLI not installed here; flags from vendor docs |
| Cursor CLI | `cursor-agent -p --output-format json --force <prompt>` (plan pass: `--mode plan` instead of `--force`); the prompt is the last argument, not stdin | no | no | UNVERIFIED: `cursor-agent` is not installed here and the flags come from third-party write-ups of Cursor's headless docs (`-p`, `--output-format json`, `--force`, `--mode plan`), not a live run. The prompt, task included, is a single argv element (no shell, no eval, so it stays text) because no stdin prompt is documented; it is visible in `ps` and is refused above 100000 bytes. Usage fields in the JSON are undocumented, so usage is mostly `null`. `--dry-run` hides the prompt |
| Gemini CLI | `gemini --approval-mode auto_edit -p "Follow the instructions on stdin."`; prompt on stdin | no | no | UNVERIFIED: CLI not installed here; flags and stdin handling from vendor docs. `auto_edit` does not approve shell commands, so expect a run that edits but cannot run tests until you pick a looser mode yourself |

Check `<tool> --help` after upgrades. The tests use stub binaries, so they prove the runner's behaviour, not the vendors' flags.

## The five unattended questions
Mapping to [unattended.md](unattended.md):
1. **Done?** The task you pass; `--plan-first` makes the owner agree acceptance criteria before work starts.
2. **Self-check?** Claude's allow list includes fmt, clippy, test and check; the wrapper tells every tool to stop and record blockers. Run `scripts/factory-check.sh` and CI on the PR; the runner does not run them.
3. **May touch?** Own branch only (`factory/<id>` or your feature branch), clean tree required, narrow allow list (Claude) or workspace sandbox (Codex), plan pass read-only.
4. **Stops it?** Turn and spend caps with hard maxima (Claude), wall-clock timeout (all tools).
5. **Result and sign-off?** A branch plus a run record; the runner never merges or pushes to main, and a person opens or merges the PR.

Still read [unattended.md](unattended.md) on sandboxes and prompt injection: run on trusted repositories, inside a sandbox, without production credentials.

## Tamper checks and hardening

- Every git call the runner makes uses `-c core.hooksPath=/dev/null -c core.fsmonitor=false`, so hooks or an fsmonitor an agent wrote into `.git` never run in the runner.
- The runner hashes `.git/config`, the `.git/hooks` and `.git/info` listings (with file hashes) before and after the run (not `refs/remotes`: an allowed push, or another lane's push in a shared git dir, updates it). A change gives outcome `git_state_modified` (exit 3) and the next run is refused with a message until you inspect `.git`, repair it and delete `.factory/runs/.guard.json`. The guard file lives where an agent can write, so this is detection, not a sandbox.
- The `gh` entry is the single exact `Bash(gh pr create --draft --fill)` (no `--repo`, `--body-file` or other flags). `--allow-cmd` refuses a comma, since commas separate allow-list entries.
- The lock takeover compares pid, host and process start time of the renamed stale lock with what was judged stale and restores it if they differ. Process start time prefers `/proc` on Linux, else `LC_ALL=C TZ=UTC ps`. `.factory` and `.factory/runs` are re-checked for symlinks before every write.
- Without `timeout(1)` (stock macOS) a background kill timer bounds the stack script and `git ls-remote`.

## Sandbox (opt-in)

`--sandbox`, or `OPEN_FACTORY_SANDBOX=1`, wraps the agent invocation as `scripts/factory-sandbox.sh --net default --project <repo> [--env ANTHROPIC_API_KEY] -- <tool command>`. `--dry-run --sandbox` prints the wrapped command. It is **off by default**: the sandbox is experimental and unverified against a live engine here (stub-engine and dry-run tests only), and it needs bubblewrap or Docker. With neither installed, a real run refuses (exit 2, before any run record or tool call); it never falls back to running unsandboxed.

Only the tool runs inside it. The runner, the run record and the audit log stay on the host, so audit logging keeps working. The sandbox keeps `.factory/runs` writable (the runner creates it on the host first) and mounts the protective children of `.factory` and `.open-factory` read-only, as [sandbox.md](sandbox.md) describes. Network is `default` because the model API is a network call; there is no home inside, so a `claude` sign-in kept in `~` is not visible: export `ANTHROPIC_API_KEY` (passed by name, its value is never on a command line). On bwrap the host's tools are mounted read-only; on Docker the image (`OPEN_FACTORY_SANDBOX_IMAGE`) must contain the tool.

## Sandbox notes

**A sandboxed run cannot push or open a PR.** The sandbox has no home (no SSH key, credential helper or `gh` login), and `--net none` has no network. The agent commits on its branch; you deliver from the host after reading the result:

```sh
git switch factory/<run id>          # the branch the run printed (see .factory/runs/<id>.json, field "branch")
git log --oneline -5 && bash scripts/risk-tier.sh --explain   # read what the agent did first
git push -u origin HEAD
gh pr create --draft --fill          # on the host, with your own gh login
```

Prefer `--minimal-root` when you wrap the runner yourself (`scripts/factory-sandbox.sh --minimal-root ...`); see [sandbox.md](sandbox.md).


`--sandbox` (or `OPEN_FACTORY_SANDBOX=1|on|true`; `0|off|false`/empty is off; other values are refused) records `sandbox: true|false` in the run record. `--plan-first --sandbox` followed by `--approve ID` runs the write pass sandboxed as well, and the approve hint includes `--sandbox`. With `--sandbox` the runner warns when `claude` has no `ANTHROPIC_API_KEY`/`CLAUDE_CODE_OAUTH_TOKEN`, passes `OPENAI_API_KEY` (codex) or `GEMINI_API_KEY` (gemini) by name, and `--sandbox-bin DIR` makes a bin directory (for example a native `claude` install) available inside. See [`sandbox.md`](sandbox.md).
