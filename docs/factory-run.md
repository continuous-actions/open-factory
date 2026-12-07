# factory-run: capped headless runs

`scripts/factory-run.sh` starts one unattended run of Claude Code, Codex or Gemini CLI with the same guard rails, whichever tool you use. It builds the tool's headless command, applies caps, runs it on its own branch under a wall-clock timeout, and leaves a run record. It never merges and never pushes to `main`. Needs bash, git and jq.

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
`TASK_FILE_OR_TEXT` is a file path, literal text, or `-` for stdin. The task is written to a temp file and handed to the tool on stdin inside a fixed wrapper (never merge, never push to main, stop and record a blocking question). It is never placed on a command line, in a shell string or in an `eval`, so quotes, newlines and `$(...)` in a task stay plain text.

| Option | Meaning |
|---|---|
| `--tool claude\|codex\|gemini` | required |
| `--max-turns N`, `--max-budget-usd N`, `--timeout-min N` | caps; defaults 40, 10, 60 |
| `--plan-first` | read-only pass; stops for approval |
| `--approve ID` | run the approved plan (task, tool and caps come from the plan record) |
| `--dry-run` | print the command, run nothing |
| `--allow-high` | permit caps above the hard maxima (200 turns, 50 USD, 480 minutes) |

## What it refuses (exit 2)
- A dirty working tree, including untracked files (only `.factory/runs/` is ignored).
- Running on `main`, `master` or a detached HEAD: it creates and switches to `factory/<run id>` instead (`--dry-run` only says it would).
- Zero, non-numeric or negative caps, and caps above the hard maxima unless `--allow-high`.
- `--approve` for an unknown id, an id already approved, or from a different branch than the plan ran on.

Exit codes otherwise: the tool's own code, or 124 when the timeout killed it. The timeout is wall-clock and enforced by the script for all tools (SIGTERM, then SIGKILL after 3 seconds).

## Plan first
`--plan-first` runs a read-only pass (Claude: `Read,Glob,Grep` only; Codex: `--sandbox read-only`; Gemini: `--approval-mode plan`), writes `.factory/runs/<id>.plan.md` and `<id>.task.md`, records `outcome: plan_ready` and stops. Read, edit if you like, then `--approve <id>`: the second run gets the task plus your approved plan, and the record stores the plan's sha256 and approval time. A plan can be approved once.

## Run record
`.factory/runs/<id>.json` extends [run evidence](run-evidence.md) (`goal`, `status` built or blocked with `blocked_on`, `acceptance`, `checks`, `reviews`, `usage`) with `id`, `tool`, `branch`, `started`, `ended`, `exit_code`, `timed_out`, `outcome` (`completed`, `failed`, `timed_out`, `plan_ready`), `phase`, `caps`, `plan` and a `docs` line. `acceptance`, `checks` and `reviews` stay empty: the tool's own `audit-deliver` step fills them in. The tool's stdout and stderr are not stored in the repo.

### Cost visibility
`usage` holds `tokens`, `cost_usd`, `turns` and a `note`. Claude reports these in `claude -p --output-format json`, so they are recorded. For Codex and Gemini the runner records `null` with a note: read per-task cost from the vendor's usage dashboard or export for the run's `started` to `ended` window. Spend is only capped by the tool (Claude's `--max-budget-usd`); Codex and Gemini get the timeout and sandbox only, so use a low `--timeout-min` there.

## Audit log
When the audit layer is enabled (`OPEN_FACTORY_AUDIT=1` or `.open-factory/audit.enabled`, see [audit-log.md](audit-log.md)), the runner pipes a `pre` and a `post` event (tool `factory-run`, run id as session, caps in the command text, exit code on `post`) through `.claude/hooks/audit-log.sh`, so the lines share its schema, redaction and hash chain. The tool's own actions are logged by that tool's hooks as before. If the hook file is not installed nothing is logged.

## Per-tool commands
| Tool | Command built | Turn cap | Spend cap | Status |
|---|---|---|---|---|
| Claude Code | `claude -p --max-turns N --max-budget-usd N --permission-mode dontAsk --allowedTools <narrow list> --output-format json`; prompt on stdin | yes | yes | flags checked against `claude --help` (2.x); the allow list is the one in [unattended.md](unattended.md) (cargo, git add/commit, push only to `factory/*`, `gh pr create/view/checks`); no live run |
| Codex | `codex exec --sandbox workspace-write --cd <repo> -`; prompt on stdin | no | no | UNVERIFIED: CLI not installed here; flags from vendor docs |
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
