# Parallel lanes

`scripts/factory-lanes.sh` lets one orchestrator run several subagents at once without them editing the same files. It is tool-neutral shell plus git worktrees; the `fan-out` skill tells the agent when and how to use it. With `run` it also launches the agents itself: one capped, headless [`factory-run.sh`](factory-run.md) per lane, in parallel, with Claude Code, Codex or Gemini CLI. It is the Open Factory answer to tools that run many worktree subagents natively.

```
factory-lanes.sh plan [--tasks DIR] FILE   validate a manifest (and its tasks)
factory-lanes.sh start [--tasks DIR] FILE  one worktree + branch per lane; stores each lane's task
factory-lanes.sh run --tool T [...]        one factory-run.sh per lane, in parallel; never merges
factory-lanes.sh check          FAIL if a lane touched files outside its globs
factory-lanes.sh merge          refuses unless check passes; --no-ff in manifest order
factory-lanes.sh clean [--force] remove merged lanes (unmerged only with --force)
```

Manifest: one `lane-name: glob glob ...` per line; `#` comments and blank lines allowed. A lane's task (needed only for `run`) is either a `lane-name.task: path/to/task.md` line (relative paths are relative to the manifest's directory; the path may contain spaces) or a file `<lane>.md` in the directory given with `--tasks DIR`. A lane may not have both.

```
api:  crates/api/ docs/api.md
web:  web/src/*.ts
api.task: tasks/api.md
web.task: tasks/web.md
```

## Running the lanes headless (`run`)
```
factory-lanes.sh run --tool claude|codex|gemini [--max-parallel N] [--setup 'EXACT COMMAND']
                     [--max-turns N] [--max-budget-usd N] [--timeout-min N] [--allow-high] [--dry-run]
```
Example, after `start`:
```bash
bash scripts/factory-lanes.sh run --tool claude --max-budget-usd 5 --dry-run   # see every command first
bash scripts/factory-lanes.sh run --tool claude --max-budget-usd 5 --setup 'npm ci'
bash scripts/factory-lanes.sh check && bash scripts/factory-lanes.sh merge     # you, after reviewing each lane
```
- For each lane, `run` copies the lane's stored task to a private mode-700 temp dir outside the repo, then (with cwd = the lane worktree, stdin from `/dev/null`) runs the optional setup command and then `bash scripts/factory-run.sh --tool T --max-turns N --max-budget-usd N --timeout-min N --task-file <that copy>`. The runner therefore uses the lane's worktree, branch and `.factory/runs/`, and is given only its own task. Every lane needs a task; `run` refuses and names the lanes without one.
- Caps are per lane and default to factory-run's own defaults (40 turns, 10 USD, 60 minutes). `run` prints the total budget (per-lane budget x lanes) before starting and refuses if a per-lane cap, or the total budget, is above factory-run's hard maxima (200 turns, 50 USD, 480 minutes) unless `--allow-high` (passed on to each runner). Codex and Gemini enforce no spend or turn caps; only the timeout applies, and `run` says so.
- `--max-parallel N` (1 to 8, default 4) lanes run at once; the rest wait for a free slot. Each lane runs in its own process group. `--setup` is validated like factory-run's `--allow-cmd`: one plain command (letters, digits, spaces and `_ . / : = @ % + -`), split on spaces and run as argv, never through a shell or `eval`. A failing setup marks that lane `setup_failed` and its runner is not started. Setup must leave the lane's tree clean (ignored files only, such as `node_modules/`), or factory-run refuses the dirty tree.
- At the end it prints one row per lane: `lane`, `outcome` (factory-run's outcome such as `completed`, `failed`, `timed_out`, or `setup_failed`, `runner_refused`, `interrupted`, `not_started`), `exit`, the run record path and its `usage` (cost, tokens, turns, or `n/a`). It exits 1 if any lane did not complete. Setup and runner output is in `<git-common-dir>/factory-lanes/logs/`.
- On SIGINT or SIGTERM it sends SIGTERM to every running lane's process group (factory-run then kills its tool's group and records `interrupted`), waits up to 15 seconds, sends SIGKILL to what is left, prints the table and exits 130 or 143. Lanes not yet started are `not_started`.
- `--dry-run` validates everything, prints the totals and each lane's setup and runner command, and runs nothing.
- `run` never merges and never runs `check`: you review each lane, then run `check` and `merge`.

## Rules the script enforces
- Protected paths are never lane-ownable: `.git/`, `.factory/`, `.claude/`, `.agents/`, `.github/`, `AGENTS.md`, `CLAUDE.md`, `scripts/pr-guard-paths.sh`, `scripts/risk-tier.sh` (case-insensitive). `plan` rejects literal globs naming them; `check` fails any changed path under them even when a wildcard such as `*` or `*.md` matches.
- `check` inspects the lane branch (`base..refs/heads/<branch>`, what `merge` takes) plus uncommitted and untracked files in the worktree. The worktree HEAD must be the lane branch (detached fails), the base must be a commit and an ancestor of the branch, and any git error fails the check.
- Run state (base, owned globs, main HEAD) is stored in `<git-common-dir>/factory-lanes/`, not in the lane-writable `.factory/lanes/`. Every git call runs with `core.hooksPath=/dev/null` and `core.fsmonitor=` so hooks or fsmonitor planted in the shared `.git` do not run. This is hardening, not a sandbox: a lane that can write `.git` can still tamper.
- `check` also fails if the main checkout gets new commits or uncommitted changes after `start` (merges made by the script are tracked). Edit shared files after the merge.
- `start` writes state before creating worktrees and rolls everything back if one fails. Keep the manifest outside the repo.
- `merge` prints why it refused. `clean` removes a lane only when its branch tip and its worktree HEAD are merged into HEAD, so commits on a detached lane HEAD are never lost; `--force` discards and needs the user's consent.
- 1 to 8 lanes; names `[a-z0-9-]+`; no duplicates; no empty lane.
- Globs are repo-relative: no absolute paths, no `..` or `.` components, no protected paths. A trailing `/` means everything below. Globs are bash patterns where `*` also crosses `/`. Globs cannot contain spaces (they separate globs); use `?` or `*` for a space in a name.
- Overlap detection is conservative: two globs overlap when one literal prefix (the text before the first wildcard) starts the other. It can reject lanes that do not truly overlap (`src/*.rs` vs `src/x/*.py`); split the manifest more finely.
- `start` needs a clean main worktree and one active run at a time. Worktrees live in `.factory/lanes/`, which the script adds to `.git/info/exclude`. Branches are `factory/<run-id>/<lane>` from HEAD.
- `merge` also refuses if a lane has uncommitted or untracked files, and aborts the merge on the first conflict (earlier lanes stay merged). It never forces. `clean` removes a lane only when its branch is merged into the current HEAD.
- Manifest text is never evaluated or run; glob expansion is off. Task text is data: `start` copies it byte for byte into `<git-common-dir>/factory-lanes/<lane>.task.md`, and factory-run hands it to the tool on stdin inside its fixed wrapper; it is never put on a command line or in a shell string.

## Honest limits
- A worktree is not a sandbox. An agent in a lane can still read or write any path it can reach, run commands, and use the network. `check` finds edits outside the lane afterward; it does not prevent them, and it cannot see side effects outside the repository. Use a real sandbox for untrusted work (`docs/security.md`).
- `check` compares file paths only. It does not catch a lane that breaks another lane's behavior; the merged result still needs the full test suite and independent review.
- Lanes do not share build caches or untracked local files (`.env` is deliberately not copied); a lane may need its own dependency install.
- Both a lane and the base may change the same lines; that surfaces as a merge conflict and is left to you.
- `run` gives each runner only its own worktree as cwd and its own task file, but that is not isolation: an agent can still read the other lanes' worktrees and the stored tasks under the shared `.git`. If a runner is killed with SIGKILL after the 15-second grace, its tool's process group (which factory-run started with `setsid`) can outlive it. Many lanes cost many times one lane's tokens; the printed total is a cap, not an estimate.
- Tested with temp git repos on one platform (`tests/lanes/run.sh`, `run` with a stub `claude` on `PATH`; no real model). UNVERIFIED: Windows (needs Git Bash), git older than 2.20, repos with submodules, Bash 3.2 (written for it, run only on bash 5), and any live multi-agent run in Claude Code, Codex, Cursor, Gemini CLI or Copilot, including `run` with a real tool.
