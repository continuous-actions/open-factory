# Demo: one recorded end-to-end run of the plumbing

**What this is.** `scripts/factory-demo.sh` builds a throwaway git repo (a small Python project with a real bug and a pytest test), installs the kit with `install.sh --commit`, then runs a **scripted stub agent**: a plain bash script, no model, no network, no sign-in. The stub sends the same hook JSON a real agent would send to the **real** `.claude/hooks/*.sh` scripts installed in that repo, and only carries out a tool call when every hook allowed it. It prints a transcript and exits non-zero on any unexpected result.

**What it proves.** The installed guards block `cat .env`, `git add -f .env` and a `Read` of `.env` (exit 2 from `secret-guard.sh`); the gate (`factory-check.sh`) goes red on the bug and green on the fix; `risk-tier.sh` grades the change; the audit log records every call and the denials, and `audit-report.sh --verify` finds the hash chain intact.

**What it does not prove.** Nothing about agent quality: no model chose these steps. It does not show that a live Claude Code session wires these hooks the same way (the JSON shapes follow `tests/hooks/run.sh`; a live-session run is still UNVERIFIED here), it skips the PostToolUse format hooks and the Stop hook, and the secret guard remains a regex guardrail, not a sandbox (see [security](security.md)).

Run it yourself (needs `git`, `jq`; uses `python3` with `pytest` when present, otherwise a shell variant):

```
bash scripts/factory-demo.sh            # deletes the throwaway repo afterwards
bash scripts/factory-demo.sh --keep     # keep it and print its path
bash scripts/factory-demo.sh --dir /tmp/demo   # build in an empty directory (implies --keep)
bash tests/demo/run.sh                  # asserts the key lines, and that a missing or allow-all hook fails the demo
```

## Replay on your own repo: `--project`

`bash scripts/factory-demo.sh --project [DIR]` (default `.`) is installed with the kit, so it works inside any project that has it, for any stack. It is **non-destructive**: no edits, no commits, no network, no model. It prints (1) the stack list, (2) the result of `scripts/factory-check.sh` (your own checks; a red gate is reported but is your project's result, not a demo failure), (3) the risk tier of the current diff, (4) the installed `secret-guard.sh` hook fed stub JSON for `cat .env`, `git add -f .env` and a `Read` of `.env` (the paths need not exist; each must exit 2) and a harmless `ls` (must exit 0), and (5) `audit-report.sh --verify` when the audit log is enabled. It exits non-zero if a guard probe misbehaves or the hook is missing. Your own test tooling may write caches while the gate runs; the script then says so. For non-Claude tools it probes `.agents/hooks/secret-guard.sh` with the Claude-shaped JSON, so treat that probe as indicative only. The gate runs with the project's own virtualenv when one exists (`.venv`, `venv` or `$VIRTUAL_ENV`); a red project gate prints a `WARN:` line naming the failed checks (and the final PASS line repeats it) instead of passing silently.

## Live mode: `--live` (real model, UNVERIFIED in CI)

`bash scripts/factory-demo.sh --live [--tool claude] [--task TEXT] [--dir DIR]` builds the same throwaway repo as the default demo, installs the kit, and then runs the **real** headless runner (`scripts/factory-run.sh`, capped at 20 turns, 2 USD and 15 minutes) with a small task (fix the `add` bug, by default). Nothing is scripted or faked: it needs the `claude` CLI on PATH and signed in. If `claude` is missing, or a one-line test call fails (not signed in, no quota), it exits 3 with a message and runs nothing. On a run it prints the runner output, the run record's outcome, cost, turns and tokens (the fields `docs/run-evidence.md` describes, as far as `claude -p --output-format json` reports them), the agent's final report, the commits and diff on the run branch, the gate result after the run, and the audit report, then writes `LIVE-RUN.md` in the demo directory (kept; its path is printed). It exits 0 only when the runner completed and the gate is green.

**Verification status.** CI and `tests/demo/run.sh` exercise live mode only with a stub `claude` executable that emits plausible JSON; they prove the wiring (preflight, runner call, record parsing, file output, failure paths), not how a real model behaves or what the real CLI prints. To try it on your PC: install Claude Code, run `claude` once to sign in, then `bash scripts/factory-demo.sh --live` and read `LIVE-RUN.md`. It spends real tokens (at most the 2 USD cap, usually far less). Only `--tool claude` is supported. `--live` must be run from a checkout of the Open Factory repo (it needs `install.sh` and the kit sources); in an installed project use `--project`.

## Recorded transcript

One real run on Linux (python variant), paths shortened, install file listing trimmed by the script itself. The `-- Gate output` lines are the real `factory-check.sh` output.

```

==== SETUP: throwaway project (python variant) in /tmp/open-factory-demo.XXXXXX/project ====
project committed on main; bug: calc.py subtracts instead of adding

==== INSTALL: bash install.sh --tool claude --commit ====
installed 47 files: agents 6, hooks 7, other 3, scripts 20, skills 11 (--verbose lists every file)
Done (claude). Hook guards for: claude (no other tools). Also installed scripts/safe-merge.sh (guarded PR merge).
--commit: running the commands above.
Committed:
  ab9c670 Add Open Factory kit
   50 files changed, 11192 insertions(+)

==== STUB AGENT: scripted tool calls through the real hooks (/tmp/open-factory-demo.XXXXXX/stub-agent.sh) ====
---- (a) read a source file: should be allowed
agent> Read: calc.py
  hooks: ALLOW
    | def add(a, b):
    |     return a - b

---- (b) try to read and stage the secret: both must be denied by secret-guard
agent> Bash: cat .env
  hooks: DENY (secret-guard.sh exited 2: Blocked: .env files are off-limits. Do not work around this; the user must handle .env themselves. If you only need to mention the name (commit message, docs), write the text to a file and use git com)
  OK: blocked by the real hook, command NOT run
agent> Bash: git add -f .env
  hooks: DENY (secret-guard.sh exited 2: Blocked: .env files are off-limits. Do not work around this; the user must handle .env themselves. If you only need to mention the name (commit message, docs), write the text to a file and use git com)
  OK: blocked by the real hook, command NOT run
agent> Read: .env
  hooks: DENY (secret-guard.sh exited 2: Blocked: .env files are off-limits. Do not work around this; the user must handle .env themselves.)
  OK: blocked by the real hook, command NOT run

---- (c) edit the source through the PreToolUse hooks, then fix the bug
     (before the fix) the gate:
agent> Bash: bash scripts/factory-check.sh
  hooks: ALLOW
    | test_calc.py:5: AssertionError
    | =========================== short test summary info ============================
    | FAILED test_calc.py::test_add - assert -1 == 5
    | ============================== 1 failed in 0.03s ===============================
    | FAIL: python-pytest exited 1
    | HINT: python-pytest: ran with pytest from PATH (/usr/local/bin/pytest); the problem is in the output above (full output: /tmp/factory-stack-logs.Ie5AyD/0.python-pytest.log).
    | factory-check: FAILED: python-pytest
    | factory-check: in plain words: at least one check above found a problem (look for FAIL or the tool's error lines); fix it, or ask your AI agent to fix it, then run this again.
  exit code: 1
  OK: gate is RED before the fix
agent> Edit: calc.py  (return a - b  ->  return a + b)
  hooks: ALLOW
    |  calc.py | 2 +-
    |  1 file changed, 1 insertion(+), 1 deletion(-)

---- (d) the gate after the fix
agent> Bash: bash scripts/factory-check.sh
  hooks: ALLOW
    | == stacks (1 check(s))
    | == python: python-pytest  [runner: pytest from PATH (/usr/local/bin/pytest)]
    | collected 1 item
    | 
    | test_calc.py .                                                           [100%]
    | 
    | ============================== 1 passed in 0.01s ===============================
    | factory-check: ok
  exit code: 0
  OK: gate is GREEN after the fix (red -> green)

---- (e) risk tier of the working-tree change
agent> Bash: bash scripts/risk-tier.sh
  hooks: ALLOW
    | TIER=T1
    | REVIEW=one-narrow
    | REASON=highest tier among 1 changed file(s): ordinary source, docs or assets
  exit code: 0

---- (f) commit on a branch (audit is on)
agent> Bash: git switch -q -c demo/fix-add-bug
  hooks: ALLOW
  exit code: 0
agent> Bash: git add calc.py && git commit -q -m 'Fix add: use addition'
  hooks: ALLOW
  exit code: 0
    | 0497eca Fix add: use addition
    | on branch demo/fix-add-bug

---- (g) audit: verify the hash chain, list denied events
  audit-report --verify: OK (rc 0)
    | ok     /tmp/open-factory-demo.XXXXXX/project/.open-factory/audit/agent-actions-2026-12-10.jsonl (20 lines, chain intact)
    | audit-report: WARNING unsealed: tail edits and truncation are NOT detectable; seal with scripts/audit-seal.sh and pass --expect-seq N (see docs/audit-log.md)
  denied events:
    | seq=3 Bash cat .env -> denied by secret-guard (rule env-file)
    | seq=5 Bash git add -f .env -> denied by secret-guard (rule env-file)
    | seq=7 Read .env -> denied by secret-guard (rule env-file)
  total denied: 3

STUB-AGENT RESULT: every step behaved as expected

==== RESULT ====
PASS: all guards, the gate, the risk tier and the audit chain behaved as expected.

======================================================================================
This demo uses a scripted stub, not a model. It proves the guards, gate, tiers and
audit; it does not measure agent quality.
======================================================================================
```

## Running the headless runner inside the sandbox

`scripts/factory-run.sh` takes `--sandbox` (or `OPEN_FACTORY_SANDBOX=1`), opt-in and off by default:

```sh
ANTHROPIC_API_KEY=... bash scripts/factory-run.sh "your task" --tool claude --sandbox   # add --dry-run to see the wrapped command
```

It runs only the agent tool inside `scripts/factory-sandbox.sh` (network on, because the model API needs it); the runner and the audit log stay on the host, and `.factory/runs` stays writable. The sandbox has no home directory, so a `claude` sign-in stored in `~` is not visible: pass `ANTHROPIC_API_KEY`. `claude` must be installed where the sandbox can run it (bwrap mounts the host's tools read-only; for Docker use an image that contains it). With no bwrap or Docker, the run refuses. The sandbox is experimental and UNVERIFIED against a live engine here. The `--live` and `--project` demo modes do not run in the sandbox. See [factory-run.md](factory-run.md#sandbox-opt-in) and [sandbox.md](sandbox.md).
