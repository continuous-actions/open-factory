# Factory insights

`scripts/factory-insights.py` mines the run records that `audit-deliver` writes (`.factory/runs/*.json`, schema in [run-evidence.md](run-evidence.md)) so the factory can learn from its own history. It is read-only, stdlib-only Python 3.9+.

```bash
python3 -I scripts/factory-insights.py [--runs DIR] [--lessons DIR] [--json] [report|suggest]
```

`report` (the default) prints:

- run counts by status (`built`, `blocked`);
- check names ranked by FAIL then UNVERIFIED frequency, each counted once per run, with the `why` texts grouped (FAIL and UNVERIFIED reasons listed separately);
- per review agent: runs reviewed, verdict counts, accepted vs rejected findings, the rejected ratio, and the runs where review found at least one accepted finding ("review caught something");
- `blocked_on` questions that repeat;
- usage totals: `reviewers_started`, tokens and cost where reported, and how many runs did not report them.

`suggest` prints candidate lessons. A pattern becomes a proposal only when it appears in at least 2 distinct runs: the same check UNVERIFIED with the same `why`, the same `blocked_on`, the same rejected-finding reason, or the same line under the agent's "Harness problems" heading (`harness_problems` in the record). Texts are compared after Unicode NFKC, case folding, whitespace collapsing and trimming of edge punctuation; nothing else is stripped or cut. Each proposal is a ready command of this shape (the heredoc body is the pattern itself, one line):

```
python3 -I scripts/factory-memory.py add --id insight-<kind>-<10 hex> --kind hypothesis --source agent-observation --confidence low --evidence="<run files>" --scope "*" --tags "insight,<kind>" --body-file - <<'EOF'
review finding rejected: timeout
EOF
```

The script never runs it. The id is a hash of the pattern, so reruns give the same id. The body is only the pattern in a fixed template, reduced to `[a-z0-9 .,:_/-]`; caveats live here and in the tags, not in the body.

Every proposal is pre-checked with `factory-memory.py`'s own code (imported from the file next to this script): the content screen (`scan`) on the original record text and on the whole lesson, the id and field validators, and the near-duplicate and scope-overlap rules against the existing lessons and against the other proposals. A proposal that `add` would reject is printed as a comment, `# skipped <id>: <reason>`, instead of a command. Proposals are considered highest run count first, so when two patterns would collide as near-duplicates, the higher-count one is printed and the other is listed as skipped with that reason. Nothing is merged automatically into one combined lesson; write that by hand if you want it. A proposal is also dropped, and counted as suppressed, when a lesson with that id (file name or `id:` header) already exists. If `factory-memory.py` cannot be loaded, proposals are printed unchecked and a warning says so.

Evidence lists at most 6 run files, passed as `--evidence=VALUE`. Only names matching `YYYYMMDD-HHMM-name.json` (lowercase letters, digits, `-`) are used; other names are counted as skipped, and a proposal with no valid name is not printed.

`--json` gives the same data as JSON (`suggestions`, `not_proposed`, `suppressed`, `skipped`, `evidence_names_skipped`). Bad arguments, a missing explicit `--runs`, a `--runs` that is a symlink or not a directory, and any unexpected internal error exit 2 with a one-line message.

## Directories and root

Defaults are `<root>/.factory/runs` and `<root>/.factory/memory/lessons`, where `<root>` is `$FACTORY_MEMORY_ROOT` or the current directory: the same root `factory-memory.py` uses, and the printed commands add to that same root. A missing default runs directory is reported and exits 0. `--lessons` overrides the lessons directory only for the duplicate and suppression checks (used by tests); the printed commands still add to `<root>`, and a comment says so.

## Safety

Records are agent-written, so every value is untrusted.

- Secret-looking strings (the `factory-memory.py` secret patterns) are redacted in the original text, before any lowercasing, in the report and in proposals.
- Output escapes control, format and bidi characters, backticks and `$(` as `\uXXXX`, truncates displayed values to 120 characters and never prints a raw newline from a record. Truncation is for display only; grouping uses the full text.
- A proposal whose source text fails the `factory-memory.py` content screen (injection phrases, links, HTML, shell pipes, invisible characters) is skipped, not cleaned up into a command. The screen is a partial denylist, so proposals still need a human read.
- Numbers are accepted only when finite and between 0 and 1e15. Booleans, negatives, huge integers and `1e308` count as not reported, so `--json` never contains `Infinity` or `NaN`.
- Run and lesson files are opened with `lstat`, `O_NOFOLLOW`, `O_NONBLOCK` and an `fstat` regular-file check, so a FIFO cannot hang the tool and a symlinked file is never read. Symlinks and other non-regular files, files over 64 KB, malformed JSON (including integers too large to parse) and wrong-typed fields are skipped and counted instead of aborting the run. A leading UTF-8 BOM is stripped. A symlinked runs directory is refused (exit 2); a symlinked lessons directory is ignored.
- At most the newest 2000 run files and 16 MB are read, one file at a time; the rest is counted as beyond the caps.
- Records with identical content are counted once.

I/O errors on the runs directory itself and unexpected internal errors are not skipped: they exit 2.

## Running on a schedule

Run `suggest` weekly (cron, or a scheduled CI job) and read the output; do not pipe it to a shell.

```bash
0 7 * * 1  cd /path/to/repo && python3 -I scripts/factory-insights.py report && python3 -I scripts/factory-insights.py suggest
```

A human reads each proposal and runs the commands worth keeping. The resulting lessons are candidates and stay candidates: a lesson with `--source agent-observation` can never become active (`factory-memory.py check` rejects it). To use one, a human re-derives it as a new lesson from a trusted source (for example `review-finding` or `failed-check`, with real evidence) and deprecates the candidate. Candidate hypotheses expire after 90 days.

## Caveats

- Small n: with a handful of runs, two matches can be coincidence. Treat counts as hints.
- The records are written by the agent that did the work, so they can be wrong, incomplete or self-serving. Proposals are hypotheses that need human review, hence `--source agent-observation` and `--confidence low`.
- Grouping is by case-folded, whitespace-collapsed text, so differently worded reasons for the same cause are counted separately.
- "Not reported" usage means the record said null, omitted it or gave an unusable number, not zero.

Tests: `bash tests/insights/run.sh` (includes `tests/insights/e2e_add.py`, which feeds every printed command to `factory-memory.py add` and then runs `check`).

## Outcomes: did the work land?
A run that ended `completed` says little about whether its pull request merged. `scripts/factory-outcomes.sh` looks up the PR for each completed run's branch (`gh api`, needs `gh` and `jq`), writes `.factory/runs/<id>.outcome.json` (`state` merged, closed, open or none, the PR number and a check time) and prints merged, closed, open and none counts per tool. Closed-unmerged and none are the signal: work that was thrown away or never opened. Read them as a prompt to ask why (a review finding, a wrong plan) and record a lesson with `learn`. `--no-write` only prints. A PR counts only if it was created after the run started, so a reused branch name does not inherit an older outcome. Lane runs have no branch and are not counted. If every lookup fails it exits 1. It is installed by both installers. `factory-insights.py report` counts the `*.outcome.json` files by state in an Outcomes section (and an `outcomes` key with `--json`); they are never counted as runs.
