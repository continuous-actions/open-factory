# Parallel lanes

`scripts/factory-lanes.sh` lets one orchestrator run several subagents at once without them editing the same files. It is tool-neutral shell plus git worktrees; the `fan-out` skill tells the agent when and how to use it. With `run` it also launches the agents itself: one capped, headless [`factory-run.sh`](factory-run.md) per lane, in parallel, with Claude Code, Codex or Gemini CLI. It is the Open Factory answer to tools that run many worktree subagents natively.

```
factory-lanes.sh plan [--tasks DIR] FILE                validate a manifest (and its tasks)
factory-lanes.sh start [--tasks DIR] [--name NAME] FILE one worktree + branch per lane; stores each lane's task
factory-lanes.sh run --tool T [...]                     one factory-run.sh per lane, in parallel; never merges
factory-lanes.sh rerun LANE [--yes] --tool T [...]      reset one lane to the base and run only that lane
factory-lanes.sh check [LANE...]                        FAIL if a lane touched files outside its globs
factory-lanes.sh merge [gate options] [LANE...]         gated --no-ff merge into lanes/<plan>, in manifest order
factory-lanes.sh publish [--dry-run] [LANE...]          push each lane branch; open one draft PR per lane
factory-lanes.sh drop LANE --yes                        remove one lane's worktree and branch
factory-lanes.sh clean [--force]                        remove merged lanes (unmerged only with --force)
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
factory-lanes.sh run --tool claude|codex|gemini [--max-parallel N] [--setup 'EXACT COMMAND']...
                     [--allow-cmd 'EXACT COMMAND']... [--max-turns N] [--max-budget-usd N]
                     [--timeout-min N] [--allow-high] [--dry-run]
```
Example, after `start`:
```bash
bash scripts/factory-lanes.sh run --tool claude --max-budget-usd 5 --dry-run   # see every command first
bash scripts/factory-lanes.sh run --tool claude --max-budget-usd 5 --setup 'npm ci' --setup 'npm run build' --allow-cmd 'npm test'
bash scripts/factory-lanes.sh check && bash scripts/factory-lanes.sh merge     # you, after reviewing each lane
```
- At start `run` takes one snapshot of `scripts/factory-run.sh` from the main checkout's `HEAD` into a private mode-700 temp dir outside the repo, and runs that copy for every lane, so a lane cannot change the runner a later lane gets. The working copy is used only when `HEAD` has no runner (an uncommitted install); a main-checkout copy that differs from `HEAD` is refused. It also records the sha256 of every lane's stored task. Just before a lane starts, its task is copied into a fresh mode-700 dir (`<private dir>/tasks/<lane>/`) and checked against that hash; on a mismatch (say, an earlier lane rewrote it) the lane is refused as `task_changed` and not started. Then (with cwd = the lane worktree, stdin from `/dev/null`) it runs the optional setup command and `bash <runner snapshot> --tool T --max-turns N --max-budget-usd N --timeout-min N --task-file <that copy>`. The runner therefore uses the lane's worktree, branch and `.factory/runs/`, and is given only its own task. Every lane needs a task; `run` refuses and names the lanes without one.
- Only one `run` at a time per repo: a lock directory `<git-common-dir>/factory-lanes/run.lock` (holding the pid) refuses a second one with a clear message. A lock whose pid is gone is taken over; a lock without a pid must be removed by hand.
- Caps are per lane and default to factory-run's own defaults (40 turns, 10 USD, 60 minutes). `run` prints the total budget (per-lane budget x lanes, shown to the cent, compared unrounded) before starting and refuses if a per-lane cap, or the total budget, is above factory-run's hard maxima (200 turns, 50 USD, 480 minutes) unless `--allow-high` (passed on to each runner). Codex and Gemini have no USD budget or turn cap; only the timeout applies. For them the total is printed as advisory and never causes a refusal (the per-lane caps are still checked, because factory-run checks them for every tool).
- `--max-parallel N` (1 to 8, default 4) lanes run at once; the rest wait for a free slot. Each lane runs in its own process group. `--setup` may be given several times; the commands run in the given order in every lane, and each one is validated like factory-run's `--allow-cmd`: one plain command (letters, digits, spaces and `_ . / : = @ % + -`), split on spaces and run as argv through `env --`, never through a shell or `eval`, so it is always a program on `PATH`, never a shell function or builtin. A leading `VAR=value` is not supported and is refused. A failing setup marks that lane `setup_failed`; later setups and its runner are not started. `--allow-cmd 'EXACT COMMAND'` (repeatable, same validation) is passed unchanged to every lane's factory-run, which then may run that exact sub-project check unattended. Setup must leave the lane's tree clean (ignored files only, such as `node_modules/`), or factory-run refuses the dirty tree.
- At the end it prints one row per lane: `lane`, `outcome` (factory-run's outcome such as `completed`, `failed`, `timed_out`, or `setup_failed`, `runner_refused`, `task_changed`, `interrupted`, `not_started`), `exit`, the run record path and its `usage` (cost, tokens, turns, or `n/a`). It exits 1 if any lane did not complete. Setup and runner output is in a fresh mode-700 dir outside the repo and outside `.git` (`$TMPDIR/factory-lanes-logs.XXXXXX`, printed as `logs:` and kept after the run), so no lane can plant a symlink where a log is written.
- On SIGINT, SIGTERM or SIGHUP it sends SIGTERM to every running lane's process group (factory-run then kills its tool's group and records `interrupted`), waits up to 75 seconds (`OPEN_FACTORY_LANES_GRACE`, whole seconds) so factory-run can finish its cleanup, sends SIGKILL only to groups still alive, prints the table and exits 130, 143 or 129. Lanes not yet started are `not_started`. A lane whose job ended by a signal (status above 128) is `interrupted`.
- `--dry-run` validates everything, prints the totals and each lane's setup and runner command, and runs nothing.
- `run` never merges and never runs `check`: you review each lane, then run `check` and `merge`.
- `rerun LANE [--yes] --tool T [run options]` re-does one lane: it hard-resets that lane's worktree to the run's base (`git reset --hard` plus `git clean -fd`, ignored files such as `node_modules/` stay) and runs only that lane, with the same options and caps as `run`. If the lane has commits or uncommitted changes it refuses unless `--yes`, because they are discarded. A lane already merged into HEAD, into the integration branch `lanes/<plan>` or into the default branch is refused (start a new run for more work on it).

## Merging: the gate (`merge`)
```
factory-lanes.sh merge [--no-checks] [--accept-t3 LANE]... [--into-default] [LANE...]
```
- With no lane names `merge` takes every lane; with names, only those (each must be in the run). `check` runs first for the chosen lanes and must pass.
- `merge` and `publish` refuse while a `run` holds `<git-common-dir>/factory-lanes/run.lock` (lanes may still be moving their branches), and when the shared git config (`<git-common-dir>/config` and the main worktree's `config.worktree`) changed since `start` recorded its fingerprint: a lane could have set `core.sshCommand`, `gpg.program`, an alias or a URL rewrite there. Merges run with `commit.gpgSign=false`.
- The gate scripts are not read from any working tree at call time. At the start of `merge` (and `publish`) the script copies `scripts/factory-check.sh`, `scripts/factory-stack.sh`, `scripts/risk-tier.sh` and the panic-scan hook (`.claude/hooks/` or `.agents/hooks/rust-panic-check.sh`) out of the main checkout's `HEAD` blobs (`git show`) into a private mode-700 dir outside the repo, and runs those copies with hooks and fsmonitor off.
- Each lane's tip is resolved to a commit sha once. Every tier is then computed first, `bash <copy>/risk-tier.sh --base <base> --head <sha>` in the main checkout, before any lane's checks run, so no lane's tests can change another lane's tier. Then, lane by lane, `bash <copy>/factory-check.sh --require-checks --changed <base>` runs with cwd = the lane worktree. The lane's own tests, build, stack config and `scripts/factory-memory.py` still run inside the gate; a gate is not a sandbox.
- After all checks the main checkout must still be at the same commit with no changes, and the copies must be unchanged; otherwise nothing is merged (a lane's tests wrote outside their worktree). A lane whose branch or worktree HEAD moved away from its sha during its checks, or before its merge, is refused; the merge takes the sha (`git merge <sha>`), never the branch name.
- It prints one line per lane: `lane NAME: checks pass|FAILED|SKIPPED, tier T0..T3 (review: ...)`. A lane whose checks fail is refused and the last lines of its log are shown (full logs in a fresh mode-700 dir outside the repo and `.git`, printed as `gate logs:`). A `scripts/factory-check.sh` not committed at `HEAD` refuses every lane. An unreadable tier counts as T3. A T3 lane is refused unless `--accept-t3 LANE` names it, which you pass only after a human has reviewed that lane.
- `--no-checks` skips factory-check on every lane and prints a loud WARNING that tests, lint and build are UNVERIFIED; the risk tier still applies.
- Target: the integration branch `lanes/<plan>`, where `<plan>` is `start --name NAME` or the manifest's file name (lower-cased, other characters turned into `-`). `merge` creates it from the checked-out branch, or switches to it only when it is this run's: its tip is the run's base or the tip this run's last merge recorded. Any other existing `lanes/<plan>` (an earlier run's, say) is refused: delete it or start with `--name`. `start` refuses up front when `lanes/<plan>` exists with commits beyond HEAD and checks it out in the main checkout; it never moves `main`/`master`. `--into-default` merges into the checked-out branch instead (say so only when the user asked for it). Nothing is pushed: review and test `lanes/<plan>`, then open a PR from it.
- Refused lanes do not block the others: passing lanes are merged, then `merge` lists the refused ones and exits 1. Fix them (or `rerun`/`drop` them) and run `merge` again; lanes already merged are skipped.

## One PR per lane (`publish`)
```
factory-lanes.sh publish [--dry-run] [--no-checks] [--base BRANCH] [LANE...]
```
Instead of merging locally, `publish` gates each lane like `merge` (same pinned sha, snapshot scripts, tiers first, main-checkout verification) and pushes the gated sha with `git push origin <sha>:refs/heads/factory/<run>/<lane>`, then sets that branch's upstream (never forced: a diverged remote branch fails that lane). When `gh` is installed and signed in, it opens a draft PR per lane with `gh api repos/OWNER/REPO/pulls -F draft=true`, where OWNER/REPO (and `--hostname` for a host other than github.com) come from origin's configured URL, so `gh` never guesses the repository from another remote; an origin URL that is not `HOST/OWNER/REPO` means push only. The PR targets the branch `start` ran on (or `--base BRANCH`); its title is the first non-blank line of the lane's task (passed as a plain string, never run) and its body holds that lane's factory-check result and risk tier. Without `gh` it pushes and tells you to open the PR by hand. Lanes without commits are skipped. `check` must pass and lanes must be committed. `--dry-run` prints what it would push and open, and pushes, runs and opens nothing. Pushing and opening a draft PR are external actions: run `publish` only when the user asked for PRs.

## Dropping a lane (`drop`)
`drop LANE --yes` removes the lane's worktree (forced) and deletes its branch, and removes it from the run; without `--yes` it only says what it would delete and whether the branch has unmerged commits. Dropping the last lane ends the run. Not while a `run` holds the lock.

## Lanes that change the database schema
Two lanes that each add a migration (`alembic/versions/`, `migrations/` (Django, Prisma's `prisma/migrations/`), `db/migrate/`) almost always collide even when their files differ: alembic gets two heads, Django two migrations with the same number, Rails and Prisma an order that depends on merge order. `check` and `merge` print a WARN when two or more lanes add files under such a directory (a path heuristic, not a parse). Put every schema change in one lane, or run the schema lane first and start the others from its merged result. If it happens anyway, merge one lane, then re-link or regenerate the other lane's migration on top of it.

## Rules the script enforces
- Protected paths are never lane-ownable: `.git/`, `.factory/`, `.claude/`, `.agents/`, `.github/`, `AGENTS.md`, `CLAUDE.md`, `scripts/pr-guard-paths.sh`, `scripts/risk-tier.sh` (case-insensitive). `plan` rejects literal globs naming them; `check` fails any changed path under them even when a wildcard such as `*` or `*.md` matches.
- `check` inspects the lane branch (`base..refs/heads/<branch>`, what `merge` takes) plus uncommitted and untracked files in the worktree. The worktree HEAD must be the lane branch (detached fails), the base must be a commit and an ancestor of the branch, and any git error fails the check.
- Run state (base, owned globs, main HEAD, integration tip, config fingerprint) is stored in `<git-common-dir>/factory-lanes/`, not in the lane-writable `.factory/lanes/`; it is rewritten through a fresh `mktemp` file and a rename, so a planted symlink is replaced, never written through. Every git call runs with `core.hooksPath=/dev/null` and `core.fsmonitor=` so hooks or fsmonitor planted in the shared `.git` do not run.
- Lanes share one `.git` (objects, refs, config, state). A hostile lane agent that can write it can still tamper in ways these checks do not see (rewrite another lane's refs or objects between checks, edit a file the config includes). This is hardening, not a sandbox: deny lane agents write access to `.git` (Claude Code sandbox `denyWrite` on the main checkout's `.git`, see `docs/security.md`), and review lanes before merging.
- `check` also fails if the main checkout gets new commits or uncommitted changes after `start` (merges made by the script are tracked). Edit shared files after the merge.
- `start` writes state before creating worktrees and rolls everything back if one fails. Keep the manifest outside the repo.
- `merge` prints why it refused each lane. `clean` removes a lane only when its branch tip and its worktree HEAD are merged into HEAD, so commits on a detached lane HEAD are never lost; `--force` discards and needs the user's consent.
- 1 to 8 lanes; names `[a-z0-9-]+`, not starting with `-`; no duplicates; no empty lane.
- Globs are repo-relative: no absolute paths, no `..` or `.` components, no protected paths. A trailing `/` means everything below. Globs are bash patterns where `*` also crosses `/`. Globs cannot contain spaces (they separate globs); use `?` or `*` for a space in a name.
- Overlap detection is conservative: two globs overlap when one literal prefix (the text before the first wildcard) starts the other. It can reject lanes that do not truly overlap (`src/*.rs` vs `src/x/*.py`); split the manifest more finely.
- `start` needs a clean main worktree and one active run at a time; its refusal lists up to 20 of the uncommitted or untracked paths. Ignored paths never block it, so put build outputs in `.gitignore` (`build/`, `.gradle/`, `dist/`, `target/`, `node_modules/`) rather than deleting them each time. Worktrees live in `.factory/lanes/`, which the script adds to `.git/info/exclude`. Branches are `factory/<run-id>/<lane>` from HEAD.
- `merge` also refuses if a chosen lane has uncommitted or untracked files, and aborts the merge on the first conflict (earlier lanes stay merged). It never forces. `clean` removes a lane only when its branch is merged into the current HEAD.
- Manifest text is never evaluated or run; glob expansion is off. Task text is data: `start` copies it byte for byte into `<git-common-dir>/factory-lanes/<lane>.task.md`, and factory-run hands it to the tool on stdin inside its fixed wrapper; it is never put on a command line or in a shell string.

## Honest limits
- A worktree is not a sandbox. An agent in a lane can still read or write any path it can reach, run commands, and use the network. `check` finds edits outside the lane afterward; it does not prevent them, and it cannot see side effects outside the repository. Use a real sandbox for untrusted work (`docs/security.md`).
- `check` compares file paths only (plus the migration heuristic above). It does not catch a lane that breaks another lane's behavior; the merged result still needs the full test suite and independent review.
- Lanes do not share build caches or untracked local files (`.env` is deliberately not copied); a lane may need its own dependency install.
- Both a lane and the base may change the same lines; that surfaces as a merge conflict and is left to you.
- `run` gives each runner only its own worktree as cwd and its own task file, but that is not isolation: an agent can still read the other lanes' worktrees and the stored tasks under the shared `.git`. Lanes share one git common dir, so factory-run's `.git` fingerprint covers `config`, `hooks` and `info` but not `refs/remotes` (one lane's push would otherwise flag every other lane). The task hash and runner snapshot catch a lane rewriting another lane's task or the main runner, not a lane that reads them. If a runner is killed with SIGKILL after the grace period, its tool's process group (which factory-run started with `setsid`) can outlive it. Many lanes cost many times one lane's tokens; the printed total is a cap, not an estimate.
- Tested with temp git repos on one platform (`tests/lanes/run.sh`, `run` with a stub `claude` on `PATH`, `publish` with a stub `gh` and a local bare origin; no real model, no GitHub). UNVERIFIED: Windows (needs Git Bash), git older than 2.20, repos with submodules, Bash 3.2 (written for it, run only on bash 5), and any live multi-agent run in Claude Code, Codex, Cursor, Gemini CLI or Copilot, including `run` with a real tool, and `publish` against real GitHub.
