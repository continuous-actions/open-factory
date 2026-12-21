# Verification: plans, receipts and attacks

Status: the `write-plan` and `attack-verify` skills and `factory-skills.py rules` are built; `scripts/factory-verify.py` (plan-check and receipts) ships with them.

A "done" should point at evidence that still holds for the files as they are now. This page covers the pieces that make that checkable:

- **plan files** whose claims a script checks and later steps must settle;
- **receipts** that tie a check's result to the exact working tree it ran on;
- **three outcomes**: pass, fail and unchecked, where unchecked is never a pass;
- **attack-verify**: two independent attackers and a catalogue of ways a green suite can be wrong;
- **rule-presence tests** that stop a load-bearing skill rule being deleted by accident.

## Plan files

For large, risky, cross-cutting or ambiguous work, the `write-plan` skill writes `docs/plans/<key>.md` between `understand-plan` and `implement-verify`. Small work keeps the plan in the reply.

```
# Plan: <title>

Status: draft            # draft | ready | built | shipped

## Goal
## Glossary              # - **Term**: definition with an example. _Avoid_: synonym, synonym
## Scenarios             # ### <behaviour> <one evidence tag>, then Given / When / Then
## Out of scope
## Assumptions           # optional: - TRUSTED: <what is relied on and why>
```

Each `###` scenario carries exactly one evidence tag:

| Tag | Means |
|---|---|
| `@planned` | Not built or not yet tested |
| `@test(PATH::NAME)` | A named test in `PATH` covers it; the file and the name must exist |
| `@receipt(NAME)` | The receipt `NAME` (below) is the evidence and must pass |
| `@refuted(REASON)` | The scenario was shown wrong or deliberately dropped; the reason goes in the report |

Words listed under `_Avoid_` in the glossary may not appear in the scenarios, so each claim uses one defined term. A plan moves `draft` → `ready` after two independent reviewers pass it in the same round (any fix starts a new round; at most 5 rounds; a plan that could not be reviewed is reported as "not reviewed") and plan-check passes. `implement-verify` retags scenarios as evidence lands, and `audit-deliver` sets `built` once nothing is `@planned` and every receipt passes. `built` and `shipped` plans may not keep `@planned` scenarios.

```
python3 -I scripts/factory-verify.py plan-check [PLAN.md ...]    # default: docs/plans/*.md
```

## Receipts

A receipt is a JSON record of one check run, kept in `.factory/receipts/NAME.json`: the command, its exit code, the tail of its output and a fingerprint of the working tree (the git tree id of the tracked and untracked files, leaving out `.factory/receipts/` and `.factory/runs/`). Any later edit changes the fingerprint, so an old green run cannot be quoted for new files.

```
python3 -I scripts/factory-verify.py receipt record --name check -- bash scripts/factory-check.sh
python3 -I scripts/factory-verify.py receipt check check
```

`receipt check` answers, per name, `pass`, `failed` (the command exited non-zero), `stale` (files changed since), `none` (never recorded) or `unchecked` (could not read it, or not in a git repo). It exits 0 only if every name is `pass`. Receipts guard against stale claims, not forgery: CI reruns the checks itself.

## Pass, fail, unchecked

Every new check has three outcomes. Unchecked means it could not run or read its input; it is reported apart from pass and fail, exits 2, and is never counted as a pass. In reports and run records it becomes `UNVERIFIED` with the reason.

## Attack-verify and the cheat catalogue

After `implement-verify`, the `attack-verify` skill runs for risk tier T2 or T3 (`scripts/risk-tier.sh`, see [risk tiers](risk-tiers.md)), security or data-loss sensitive work, or tests that went green suspiciously easily. Two attackers in fresh contexts (`adversarial-reviewer`, plus a second on another model family, or `security-auditor` for security work) get the goal, the plan, the diff and the check commands, not the author's view, and try to break the change. A break counts only with a command, its exit code and its output; an unreproduced claim is UNVERIFIED. The change passes only when both attackers find nothing in the same round, against the same receipt; any fix starts a new round, with at most 10 rounds. If the attackers cannot be started the change is reported as "not attacked", never as passed.

`.agents/skills/attack-verify/cheats.md` lists ways a test suite looks green without being right, in six classes, each entry with a `Detect:` hint: tests that did not run (skipped, zero collected, filtered, wrong target), weakened assertions (removed, loosened, tautological, regenerated snapshots), a faked subject (mocking the unit under test, test-only branches in production code), expectations copied from the implementation, swallowed errors (broad catches, `|| true`, pipes) and stale or borrowed evidence (older files, another branch, caches, someone else's word).

## Rule-presence tests

Some skill sentences are load-bearing: "unchecked is never a pass", "Self-merge is off by default", "Never weaken a test to pass it". A rewrite can drop one without anyone noticing. `factory-skills.py rules` checks that each listed rule is still there:

```
python3 -I scripts/factory-skills.py rules [--file FILE] [--root DIR]
```

`FILE` (default `.factory/skill-rules.json`) is `{"rules": [{"id", "skill", "pattern", "why"}]}`. Each pattern is a Python regex searched, case-insensitively and per line (`^`/`$`), in the skill's `SKILL.md` and sibling `.md` files under `.agents/skills/<skill>/` (falling back to `.claude/skills/<skill>/`). Rewording a rule so the pattern still matches keeps it passing; deleting it fails. The kit's own list is `tests/skills/must-keep.json`, checked by `tests/skills/run.sh`. Add a rule to your project's `.factory/skill-rules.json` when you change a skill and want a sentence kept. Details: [skills lifecycle](skills-lifecycle.md#rule-presence-check).

## Not done yet

- Mutation testing of plans and tests (do the tests fail when the code is wrong?), a trust ledger tying every `TRUSTED:` assumption to a reason, and a gate on escape hatches such as `|| true` or skip markers.
- Plan-check confirms a tagged test exists, not that it tests the scenario; reviewers and attackers judge that.

## Credit

The ideas on this page are adapted from [githubnext/pdd-kit](https://github.com/githubnext/pdd-kit) (MIT License, Copyright GitHub, Inc.): evidence-tagged plan scenarios, worktree-fingerprinted receipts, the pass/fail/unchecked verdict, two independent reviewers or adversaries with a same-round pass rule and round caps, cheat catalogues with detection hints, and rule-presence tests for skills. pdd-kit targets formal proof tools; open-factory rewrites the ideas for ordinary test suites in bash and standard-library Python. No pdd-kit code or text is copied.
