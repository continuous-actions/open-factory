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

Plans are opt-in. With no file named, `plan-check` reads every `*.md` and `*.markdown` file (any case) under `docs/plans/` (subfolders and hidden files included) and checks only factory plans: files with a Scenarios heading (in any form) or a heading-like line carrying an evidence tag. A `# Plan:` title alone does not opt a file in, so a free-form `# Plan: migrate to Postgres` note, like any other Markdown there (design notes, older plans), is listed as `skip PATH: not a factory plan` and left alone. Upgrade note: an existing note in `docs/plans/` that has a Scenarios heading in any form (`## Scenarios`, `### scenarios`) is checked as a plan and fails the gate until it follows the grammar below; the first fail line for such a file says it was checked because of its Scenarios heading. Move notes that are not factory plans out of `docs/plans/` to skip them. A file named on the command line is always checked. If `docs`, `docs/plans` or anything under it is a symlink, plan-check fails and reads nothing there. If any Markdown is under `docs/plans/` but `scripts/factory-verify.py` (or `python3`) is missing, the gate fails the plans step as UNVERIFIED instead of skipping it. The plans step never counts as "something checked" for `factory-check.sh --require-checks`: a repo whose only check is its plans still fails that flag.

```
# Plan: {title}

Status: draft            # draft | ready | built | shipped

## Goal
## Glossary              # - **Term**: definition with an example. _Avoid_: synonym, synonym
## Scenarios             # ### {behaviour} {one evidence tag}, then Given / When / Then lines
## Out of scope
## Assumptions           # optional: - TRUSTED: <what is relied on and why>
```

Each `###` heading under `## Scenarios` carries exactly one evidence tag at its end; a tagged heading at any other level (`#` to `######`) or anywhere else fails the plan:

| Tag | Means |
|---|---|
| `@planned` | Not built or not yet tested |
| `@test(PATH::NAME)` | A named test in `PATH` covers it. `PATH` must exist inside the repo and may not be in `docs/plans/` or end in `.md` or `.txt`; `NAME` must be at least 3 characters and appear in the file as a whole identifier (not inside a longer name) |
| `@receipt(NAME)` | The receipt `NAME` (below) is the evidence; `plan-check --receipts` requires it to pass |
| `@refuted(REASON)` | The scenario was shown wrong or deliberately dropped; the reason goes in the report |

Plans are plain Markdown read through an allowlist, so what the checker reads is what a reader sees. A plan fails when any of these is broken:

- **Characters**: no lone CR and no U+2028 or U+2029 line separator (CRLF line endings and a BOM are fine); no Unicode format characters (zero-width, bidi controls, soft hyphen) outside code spans and fences; no look-alike for `@` anywhere (`&#64;`, `&#x40;`, `&commat;`, fullwidth or small `@`).
- **Status**: exactly one line written exactly `Status: <value>`, as its own paragraph (a blank line before and after) before the first `##` heading. Any other line that reads like a status label fails, anywhere: `**Status:** built`, `Status :`, `# Status`, a `| Status |` table row, look-alike letters, or one in a code block, a comment, a list or a quote. The one exception is a glossary bullet `- **Status**: ...` under `## Glossary`.
- **Blocks**: code fences open only at column 0, never inside a list item or quote; headings only at column 0 outside lists and quotes; no setext heading (a line of only `-` or `=` right under text). Fences follow CommonMark, so a scenario cannot hide behind a line the checker reads as a fence and a renderer does not.
- **Headings**: one `# ` title, then `## ` sections; `###` and deeper headings only under `## Scenarios`; no second heading that reads as Scenarios in any dress (emphasis, a link, a code span, an escape, odd spaces). Plans that git ignores fail, since no receipt could cover them.
- **Scenarios section**: only blank lines, `### title TAG` headings at column 0, and prose lines that start at column 0 with a letter, a backtick or emphasis. No lists, quotes, tables, indented lines or HTML, and each scenario has at least one prose line (its Given / When / Then).
- **Inline**: no raw HTML (a line or an inline tag outside code spans; autolinks such as `<https://example.com>` are fine), so write `Vec<T>` or `a & b;` inside backticks; no character reference such as `&amp;` outside code spans; no link reference definition (`[label]: ...`); comments only as whole lines (an opener starts its line and a closer ends it). HTML comments are removed before parsing, and one left open fails the plan.
- **Sections**: Goal, Glossary, Scenarios and Out of scope each appear exactly once.
- **Avoided words**: words listed after `_Avoid_` in a glossary entry may not appear in the scenarios, so each claim uses one defined term. The label is matched in any case (`_avoid_:` counts), the list splits on commas and semicolons, quotes around a word are stripped, and a word also catches its simple plural (`total` catches `totals`).

A plan moves `draft` → `ready` after two independent reviewers pass it in the same round (any fix starts a new round; at most 5 rounds; a plan that could not be reviewed is reported as "not reviewed") and plan-check passes. `implement-verify` retags scenarios as evidence lands. `built` and `shipped` plans may not keep `@planned` scenarios.

```
python3 -I scripts/factory-verify.py plan-check [PLAN.md ...]              # default: factory plans under docs/plans/
python3 -I scripts/factory-verify.py plan-check --receipts [PLAN.md ...]   # also: every @receipt in a built or shipped plan passes now
```

Plain `plan-check` (what the gate and CI run) checks shape and tags only; for a built or shipped plan that cites a receipt it prints `note PATH: receipts not checked (use --receipts)`. Receipts live in the gitignored `.factory/receipts/`, so CI and fresh clones have none, and the gate cannot depend on the receipt it is in the middle of recording. `--receipts` is for the moment of claiming done. The order `audit-deliver` follows:

1. Set `Status: built` (an edit, so it goes first).
2. `receipt record --name check -- bash scripts/factory-check.sh` on the final files.
3. Re-record every other receipt the plan cites, each with its own full command (`receipt list` shows it).
4. `plan-check --receipts docs/plans/<key>.md`; each receipt line shows the command it recorded.
5. `receipt check --expect-cmd "bash scripts/factory-check.sh" check`.

Every receipt recorded before step 1 is stale after it, so setting `built` later, or skipping step 3, fails step 4.

## Receipts

A receipt is a JSON record of one check run, kept in `.factory/receipts/NAME.json`: the command, its exit code, the tail of its output and a fingerprint of the working tree. The fingerprint is a sha256 over every file git lists as tracked, staged, or untracked and not ignored: each path, its kind, its owner-execute bit and its bytes on disk read raw (no git filters, so line-ending, clean-filter, `ident` and `fileMode` settings change nothing; a symlink counts by its target text). Submodules and untracked nested repositories are fingerprinted the same way, recursively, honouring only their `.gitignore` files (a nested repo's own `info/exclude` and `core.excludesFile` cannot hide its files). The result is unchecked when a repository cannot be read, when a nested repository shares its git folder with the parent or another repository already read, past 200,000 listed files, or when one file is over 512 MiB. `.factory/receipts/` and `.factory/runs/` (at the git top level and in the project root) are left out. An edit to any covered file changes the fingerprint, so an old green run cannot be quoted for new files. Gitignored files (`.env`, build outputs, caches) are not covered: editing them leaves a receipt at `pass`. Staged content counts too: when a file is staged with content other than HEAD's and that staged copy differs from the file on disk (a different version, mode or submodule commit, or a staged deletion of a file still on disk), or the index holds a merge conflict, the fingerprint is unchecked: `receipt record` refuses to run and `receipt check` never says pass, since a commit would ship bytes no check ran on. Stage or restore the file and record again. An ordinary unstaged edit, staging the checked bytes and committing them leave the receipt as it was. A receipt written by an older version of the script reads `stale`.

```
python3 -I scripts/factory-verify.py receipt record --name check -- bash scripts/factory-check.sh
python3 -I scripts/factory-verify.py receipt check --expect-cmd "bash scripts/factory-check.sh" check
```

The project root is where `receipt record` runs the command, where receipts live and where `plan-check` finds `docs/plans/` and resolves `@test` paths. Without `--root` it is found the way `factory-check.sh` finds it: walking up from the current folder to the git top level, the first folder that is the kit's own parent or holds `scripts/factory-check.sh` or `scripts/factory-verify.py`; else the git top level; outside a git repository, the current folder. The git top level is used only to list the files of the fingerprint, so a kit installed in a sub-folder of a bigger repository (`mono/svc`) works from `svc` and its sub-folders, and the fingerprint still covers the whole repository.

`receipt check` first prints `root: <project root>`, and `git: <git top level>` when that differs, so you can see what it read, then one line per name; a line for a receipt that exists ends with `  cmd: <recorded command>`. `receipt list` prints name, exit, status and command for every receipt.

| Status | Means |
|---|---|
| `pass` | Recorded command exited 0 and the files are unchanged since |
| `failed` | The recorded command exited non-zero |
| `stale` | Files changed since it ran |
| `none` | Never recorded |
| `unchecked` | Could not read the receipt or fingerprint the tree |
| `fail NAME (recorded command was: ...)` | With `--expect-cmd "CMD"`: the recorded command, shell-joined, is not exactly `CMD` |

`--expect-cmd` is what stops `receipt record --name check -- true` standing in for the gate. `receipt check` exits 0 when every name is `pass`; 1 when any is `failed`, `stale` or `none` or fails `--expect-cmd`; otherwise 2 when any is `unchecked` (also outside a git repository, or when the tree cannot be fingerprinted).

## Pass, fail, unchecked

Every new check has three outcomes. Unchecked means it could not run or read its input; it is reported apart from pass and fail, exits 2, and is never counted as a pass. In reports and run records it becomes `UNVERIFIED` with the reason.

`plan-check` prints one line per file: `pass PATH`, `fail PATH: reason`, `unchecked PATH: reason`, or `skip PATH: not a factory plan` for Markdown in `docs/plans/` that is not a factory plan. Skipped files are neither passes nor failures; they are listed so a plan that lost its Scenarios heading is visible. Exit 0 when every checked plan passes, 1 on any fail, 2 on unchecked with no fail.

## Attack-verify and the cheat catalogue

After `implement-verify`, the `attack-verify` skill runs for risk tier T2 or T3 (`scripts/risk-tier.sh`, see [risk tiers](risk-tiers.md)), security or data-loss sensitive work, or tests that went green suspiciously easily. Two attackers in fresh contexts (`adversarial-reviewer`, plus a second on another model family, or `security-auditor` for security work) get the goal, the plan, the diff and the check commands, not the author's view, and try to break the change. A break counts only with a command, its exit code and its output; an unreproduced claim is UNVERIFIED. The change passes only when both attackers find nothing in the same round, against the same receipt; any fix starts a new round, with at most 10 rounds. The author scans the diff against the cheat catalogue and fixes what it finds before recording the gate receipt, so the first round attacks the cleaned-up files; any later change means recording again. If the attackers cannot be started the change is reported as "not attacked", never as passed.

`.agents/skills/attack-verify/cheats.md` lists ways a test suite looks green without being right, in six classes, each entry with a `Detect:` hint: tests that did not run (skipped, zero collected, filtered, wrong target), weakened assertions (removed, loosened, tautological, regenerated snapshots), a faked subject (mocking the unit under test, test-only branches in production code), expectations copied from the implementation, swallowed errors (broad catches, `|| true`, pipes) and stale or borrowed evidence (older files, another branch, caches, a receipt for a trivial command, a `@test` tag that cites a non-test, evidence that lives only in gitignored files, someone else's word).

## Rule-presence tests

Some skill sentences are load-bearing: "unchecked is never a pass", "Self-merge is off by default", "Never weaken a test to pass it". A rewrite can drop one without anyone noticing. `factory-skills.py rules` checks that each listed rule is still there:

```
python3 -I scripts/factory-skills.py rules [--file FILE] [--root DIR]
```

`FILE` (default `.factory/skill-rules.json`) is `{"rules": [{"id", "skill", "file", "pattern", "why"}]}`. Each pattern is a Python regex searched, case-insensitively and per line (`^`/`$`), in one file of the skill under `.agents/skills/<skill>/` (falling back to `.claude/skills/<skill>/`): `file`, default `SKILL.md`, may name another `.md` file in that folder by bare name (no path). HTML comments, fenced code blocks and link reference definitions (with their titles) are removed first, since none of them renders as a rule. Each pattern runs in a child process with a 3-second limit, so a pattern that backtracks catastrophically fails instead of hanging CI. Rewording a rule so the pattern still matches keeps it passing; deleting it, moving it to another file or hiding it in a comment, a code fence or a link reference definition fails. Anchor patterns to whole sentences (sentence start, closing full stop) so a qualifier tacked on ("off by default only for forks") breaks the match. The kit's own list is `tests/skills/must-keep.json`, checked by `tests/skills/run.sh`. Add a rule to your project's `.factory/skill-rules.json` when you change a skill and want a sentence kept. Details: [skills lifecycle](skills-lifecycle.md#rule-presence-check).

## Limits

- The fingerprint describes the files on disk, not the next commit. A file removed from git with `git rm --cached` and then committed, but left on disk, still counts (as untracked), so the receipt keeps passing although a clone would not have that file. Before the commit, the staged deletion makes the fingerprint unchecked.
- Receipts are not tamper-proof. They are plain JSON in a gitignored folder; anyone who can write files can write a passing one. They guard against quoting a stale or partial run by mistake, not against forgery. CI reruns the checks itself.
- A `@test(PATH::NAME)` tag is satisfied when `NAME` appears with identifier boundaries anywhere in `PATH`, even if only in a comment or a string. plan-check shows that the name is there, not that a test by that name runs; reviewers and attackers check that.
- Gitignored files are outside the fingerprint (see Receipts), and so are run records in `.factory/runs/`: editing one does not make a receipt stale.
- A `@receipt(NAME)` other than `check` proves only that the recorded command passed on the current files, not that it is the right command: `receipt record --name payments -- true` satisfies `@receipt(payments)`. `plan-check --receipts` prints each receipt's command so a reviewer can read it, and `receipt check --expect-cmd` pins one.
- A tree of more than 200,000 files, or one with a file over 512 MiB, cannot get a passing receipt: the result is unchecked.
- The plan grammar is an allowlist of plain Markdown, not a full CommonMark parser. It refuses the constructs known to render differently from what the checker reads; reviewers still read the rendered plan.
- Plan files and receipts are hand-written or tool-written text and JSON with no signature; a well-formed file proves only its shape.
- Rule-presence tests catch a deleted or moved sentence and some inversions, not every rewording that changes the meaning while keeping the words (a following sentence that undoes the rule still passes). Indented code blocks are not removed before matching, only fences, comments and link reference definitions.

## Not done yet

- Mutation testing of plans and tests (do the tests fail when the code is wrong?), a trust ledger tying every `TRUSTED:` assumption to a reason, and a gate on escape hatches such as `|| true` or skip markers.
- Plan-check confirms a tagged test exists, not that it tests the scenario; reviewers and attackers judge that.

## Credit

The ideas on this page are adapted from [githubnext/pdd-kit](https://github.com/githubnext/pdd-kit) (MIT License, Copyright GitHub, Inc.): evidence-tagged plan scenarios, worktree-fingerprinted receipts, the pass/fail/unchecked verdict, two independent reviewers or adversaries with a same-round pass rule and round caps, cheat catalogues with detection hints, and rule-presence tests for skills. pdd-kit targets formal proof tools; open-factory rewrites the ideas for ordinary test suites in bash and standard-library Python. Ideas adapted; no code copied, and the wording here and in the skills is our own.
