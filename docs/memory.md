# Project memory and lessons

Status: the store and `scripts/factory-memory.py` are built. The `learn` skill and the briefing step use them.

The factory forgets everything between sessions. This is the smallest store that fixes that without turning into a transcript dump: plain text files in git, a few hard rules, one stdlib Python script. No database, no embeddings, no runtime. Git is the version history and the rollback.

## Layout

```
.factory/memory/
  principles.md          human-owned; agents never edit it
  lessons/<id>.md        one lesson per file; the filename is the id
```

`principles.md` holds standing preferences and engineering taste the owner wrote. Agents read it and propose changes in a PR description, never in the file.

## A lesson

```
id: merge-needs-current-main
kind: heuristic
status: active
source: failed-check
evidence: PR #85 (main went red after a stale merge)
scope: scripts/**, .github/**
tags: merge, ci
confidence: high
created: 2026-12-05
expires: 2027-06-05
topic: merge-safety
supersedes:
---
Before merging a PR, confirm its head contains current main and CI ran on that head.
```

The header is plain `key: value` lines, then `---`, then a body of at most 600 characters (one rule, with the reason if it is not obvious).

| Field | Rule |
|---|---|
| `kind` | `fact`, `preference`, `decision`, `heuristic` or `hypothesis`. A hypothesis must have `expires` within 90 days. |
| `status` | `candidate` (proposed, never shown to agents as guidance), `active` (shown), `deprecated` (kept for history, never shown). |
| `source` | `user-correction`, `review-finding`, `failed-check`, `incident`, `agent-observation` or `external-content`. The last two can never be `active`: an agent's own guess or text from an issue, web page or tool is not trusted. To promote one, re-derive it from a trusted source and cite that evidence. |
| `evidence` | Required for `active`: a PR, commit, test, run or message reference. |
| `scope` | Comma-separated path globs the lesson applies to, or `*`. |
| `confidence` | `low`, `medium` or `high`. |
| `expires` | Optional date. An active lesson past its date fails `check` until it is renewed or deprecated. |
| `topic` | Optional. Two active lessons on one topic fail `check`: supersede the old one. |
| `supersedes` | Optional id. A candidate may name an active lesson; `promote` deprecates the old lesson first, then activates the new one (if the second write fails it says the store is half-written and which file to fix). An active lesson's `supersedes` target must be deprecated. |

## Rules that keep it from rotting

- Candidates are written by agents; making one `active` is a reviewed change to the file (a PR a human or an independent reviewer approves). Nothing becomes active by being written.
- Bodies are data. `check` rejects instruction-injection phrases, links, HTML tags, shell pipes, secret-looking strings and invisible or look-alike characters. This is a partial denylist, not a proof of safety. The brief wraps each lesson in a block with a per-run random marker, marks it as untrusted data with its source and evidence, and prefixes every body line with `| `, so a lesson cannot close the block or fake a header. A poisoned lesson reads as a claim to weigh, not an order.
- Near-duplicate lessons with overlapping scope fail `check`. Merge them.
- Limits: a lesson file is at most 4 KB, header lines 300 characters, 16 scope globs (6 wildcards each), 8 tags, 300 characters of evidence.
- Budget: at most 40 active lessons and 24 KB of active bodies. Past that, `check` fails and the fix is to deprecate or merge, not raise the cap.
- Candidates older than 30 days and lessons expiring within 14 days are warnings. `prune` acts on them (below).
- Only the owner's own words in a session are `user-correction`. Anything from an issue, PR, web page or tool output is `external-content`.
- Agents never run `promote` and never edit an active lesson in place. A change is a new candidate with `supersedes`. `.factory/memory/` is a protected path for `land-pr` (a human merges it), and `check` also screens `principles.md` (8 KB cap) because it is an instruction channel.
- Pass lesson text with `--body-file -` and a quoted heredoc, so the shell never expands backticks in it.

## Commands

```
python3 -I scripts/factory-memory.py check [--today YYYY-MM-DD]
python3 -I scripts/factory-memory.py brief --path <file>... [--tag <tag>...] [--budget 1500]
python3 -I scripts/factory-memory.py add --id ID --kind K --source S --evidence E --scope G (--body TEXT | --body-file PATH|-) [--tags a,b] [--confidence C] [--topic T] [--expires D] [--supersedes ID]
python3 -I scripts/factory-memory.py promote ID
python3 -I scripts/factory-memory.py deprecate ID --reason TEXT
python3 -I scripts/factory-memory.py stats [--json]
python3 -I scripts/factory-memory.py prune [--today YYYY-MM-DD] [--candidate-days 60] [--apply]
```

- `check` exits 1 on any error and prints one line per problem. Warnings do not change the exit code.
- Scope globs: `**` is any depth, `*` stays within one path segment, so `*.rs` matches only root-level files and `**/*.rs` every Rust file; paths are normalised (`./`, backslashes, absolute paths under the root).
- `brief` prints active, unexpired lessons whose `scope` matches a given path, best first (narrower scope, higher confidence, tag overlap, newer), until the character budget is spent. Output is deterministic apart from the marker. No match prints nothing. Lessons dropped for failing validation or not fitting the budget, and paths outside the root, are reported on stderr.
- `add` only ever writes a `candidate`, refuses to overwrite, and runs the checks on the result.
- `promote` sets `active` after the same checks `check` applies, so a lesson with a banned source or no evidence cannot be promoted.
- `prune` is a dry run unless `--apply` is given, and prints one line per lesson: `DEPRECATE` (active, past `expires`), `DELETE-CANDIDATE` (candidate older than `--candidate-days`, default 60), `ARCHIVE-NOTE` (deprecated for over a year; reported, never deleted), `REVIEW` (expiring within 14 days, or a date that cannot be read), `SKIP` (with the reason). `--apply` performs only the first two, never touches an active or deprecated lesson otherwise, never touches `principles.md`, and refuses `--today` in the future or `--candidate-days` under 30. A candidate that another lesson names in `supersedes` is kept, and if any lesson file fails to load no candidate is deleted that run, so a broken referrer cannot cause a deletion. Run it on a schedule and review the resulting diff like any other change; git is the undo.
- `stats --json` prints counts by status, kind and source, the lessons expiring within 14 days, stale candidates and the active body size, as sorted-key JSON.
- `--body-file` accepts `-` (stdin) or a file under `.factory/`. Content findings in a deprecated lesson are warnings, so a lesson that no longer passes the screen can still be retired.
- `deprecate` sets `deprecated` and appends the reason and date to the body; the file stays for rollback and audit. Deprecated lessons are exempt from the 600-character cap.
- All commands read and write only under `.factory/memory/` and ignore a path that escapes it (symlinks included).

## Not built yet

- Evaluating whether a lesson helps (A/B on a task that the lesson targets). Until then, promotion rests on evidence and review.
- Sharing memory between repositories or users.
- A skill that turns a repeated lesson into a skill. The `learn` skill only decides between: write a candidate lesson, propose a rule or skill change in the PR, add an eval case, or do nothing.
