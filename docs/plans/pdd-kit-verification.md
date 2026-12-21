# Plan: pdd-kit-style verification and skills

Status: built

Adapted from ideas in [githubnext/pdd-kit](https://github.com/githubnext/pdd-kit) (MIT, Copyright GitHub, Inc.), studied at commit `da04251`. No pdd-kit code is copied; the formats below are open-factory's own, in bash and stdlib Python.

## Goal

Give open-factory a way to tie every "done" claim to evidence that still holds for the current files, a plan format whose claims a script can check, an adversarial verification step with a catalogue of ways tests look green without being right, and tests that stop key skill rules being deleted by accident.

## What pdd-kit does, and what fits

| pdd-kit mechanism | Fits open-factory? | Why |
|---|---|---|
| Plan, Prove, Ship loop with formal proof backends (Verus, Lean, TLA+, Gobra, F*) | Ideas only | The proof tools need Node, Lean or Java and target proof engineering; open-factory is a stack-neutral bash/python harness. The loop maps onto understand-plan, implement-verify, audit-deliver. |
| Plan files with a Status line, glossary, Gherkin scenarios tagged with evidence (`@planned`, `@test`, `@refuted`), checked by `tool plan check` | Yes | A stdlib checker can enforce headings, status values and tags, and confirm a tagged test exists. |
| Three outcomes: pass, fail, unchecked; unchecked is never a pass | Yes | open-factory already marks UNVERIFIED in reports; the new checks exit non-zero on unchecked too. |
| Receipts: a check counts only if it passed on the current files (git fingerprint) | Yes | Stops a stale green run being quoted after more edits. |
| Two independent reviewers or adversaries, same-round pass rule, round caps, "not attacked" is never a pass | Yes | Matches the user's critic and bad-actor practice and the existing adversarial-reviewer agent. |
| Cheat catalogue per backend (ways a proof looks good but is not) | Yes, for tests | Rewritten for ordinary test suites: skipped tests, weakened asserts, mocked subject, zero tests collected and so on. |
| Rule-presence tests: each key skill rule must still be in the skill text | Yes | Cheap pytest-style guard; `factory-skills.py` already lints skills. |
| Mutation testing of specs, trust ledger, `// TRUSTED:` gate | Later | Worth having, but needs per-language tooling; noted in the roadmap. |
| One skill source, sync script, drift test | Already present | `adapters/generate.py --check` does this today. |
| Person-only skills (`disable-model-invocation`) | Already present | address-review and land-pr. |

## Glossary

- **Receipt**: a JSON record of one check run: the command, its exit code, the tail of its output and a fingerprint of the working tree. Example: `.factory/receipts/check.json`. _Avoid_: log, proof
- **Fingerprint**: a sha256 over the raw bytes of tracked and untracked, not-ignored files (submodules and nested repos included), minus `.factory/receipts/` and `.factory/runs/`. Gitignored files are not covered. _Avoid_: hash of the commit
- **Unchecked**: a check that could not run or read its input. It is reported apart from pass and fail and never counts as a pass. _Avoid_: skipped
- **Scenario**: one Given/When/Then statement in a plan, carrying exactly one evidence tag. _Avoid_: test case

## Scenarios

### Plan check accepts a well-formed plan @test(tests/verify/run.sh::plan-ok)
Given a plan with a Status line, the required headings and one evidence tag per scenario
When `factory-verify.py plan-check` runs on it
Then it prints pass and exits 0

### Plan check rejects a tagged test that does not exist @test(tests/verify/run.sh::plan-missing-test)
Given a scenario tagged `@test(path::name)` where the file or name is absent
When the plan is checked
Then the scenario is reported as a failure by name

### A built plan may not keep planned scenarios @test(tests/verify/run.sh::plan-built-planned)
Given a plan with `Status: built` and a scenario still tagged `@planned`
When plan-check runs
Then it fails

### A stale receipt is not a pass @test(tests/verify/run.sh::receipt-stale)
Given a receipt recorded with exit 0
When a tracked file changes and `receipt check` runs
Then it reports stale and exits non-zero

### A deleted skill rule fails the rule check @test(tests/skills/run.sh::must-keep-missing)
Given a must-keep rule whose pattern no longer matches the skill text
When `factory-skills.py rules` runs
Then it fails and names the rule

### Every plan in docs/plans passes in the gate @test(tests/verify/run.sh::factory-check runs the plans step (pass))
Given `docs/plans/*.md` exist
When `scripts/factory-check.sh` runs
Then it runs plan-check on them and fails the gate on fail or unchecked

## Out of scope

- Formal proof backends and their toolchains.
- Mutation testing and a trust ledger (roadmap).
- Making receipts tamper-proof: they guard against stale claims, not forgery; CI reruns the checks.

## Assumptions

- TRUSTED: `git` is available wherever receipts are used; outside a git repo the result is unchecked.
