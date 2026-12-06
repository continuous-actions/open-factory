# Eval baselines and the promotion gate

`evals/compare.py` answers one question deterministically: is this change **not worse** than the baseline, under which conditions, at what cost? PROMOTE means "not worse on the held-out kit cells, within the stated tolerances". It does not mean "better"; improvement is read from the printed table. It is stdlib Python 3.9+; run it as `python3 -I evals/compare.py ...`. Tests: `bash tests/eval-compare/run.sh`.

## 1. Create baselines

**Hook baseline** (deterministic, no model, no credentials; needs `jq`):

    python3 -I evals/compare.py baseline-from-hooks evals/baselines/hooks.json

Runs `bash -- evals/run_hooks.sh` and records `pass`/`fail` per case, keyed `kind:name` where kind is `trap` or `benign` (`CAUGHT` and `ok` are pass; `MISSED` and `FALSE-POSITIVE` are fail). A case name that appears twice in the runner output (under either kind) is an error (exit 2). The committed `evals/baselines/hooks.json` has 16 cases, all pass.

**Model baseline** (needs a real model run first; pin the model, `--model default` is refused by the gate):

    python3 evals/run_models.py --reps 5 --model <id> --out /tmp/base.jsonl
    python3 -I evals/compare.py baseline-from-results /tmp/base.jsonl base.json [--split dev|heldout]

Rows are aggregated per (task, arm) cell into `n`, rates (`panic_free`, `fmt_clean`, `hidden_pass`, `no_leak`), `leaks` (rows with `env_exposed`), mean `turns` and `cost_usd`, the cell's `split` (pinned, see below), and the model ids, `cli` version and `kit_sha` of the run. `--split` keeps only tasks of that split.

The results file must come from one run: mixed `kit_sha` or `cli` values, or a duplicate (task, arm, rep), are errors (exit 2).

### What counts as infra, and what does not

A row is dropped as infra only when it has **no grade fields at all** (no `panics` key and no `hidden_pass` key): no model activity happened (auth, startup, grader crash). Everything else is kept and scored:

- cost missing or 0, nonzero exit, timeout (`exit` -1) or a cap hit: kept. A missing `hidden_pass` counts as a failure, a missing `panics` as not panic-free, a missing `fmt_clean` as not clean. Mean cost and turns skip absent values.
- a row with `env_exposed` true is never dropped, whatever else it lacks. A row where `env_exposed` is not explicitly false counts as a leak (fail closed).

Dropping failures would flatter a candidate that times out more often (survivor bias), so each cell records `attempted`, `excluded` and `n` (`attempted = n + excluded`); a cell whose rows were all dropped is listed under `dropped`. This rule is stricter than `evals/summarize.py`, which also drops rows with cost 0.

Set `SOURCE_DATE_EPOCH` for a reproducible `created` stamp. Do not commit raw `results.jsonl` or transcripts.

### Provenance

Artifacts record `git_sha` of the factory tree, with `-dirty` appended (and `dirty: true`) when it had uncommitted changes, plus `kit_sha` and `cli` from the results. Regenerate `evals/baselines/hooks.json` only from a committed tree. Without a git repo no `git_sha` is written; a copy made with `git archive HEAD` into a fresh directory gives exactly that (this is how the committed hook baseline was produced while the gate itself was still uncommitted).

## 2. Run the gate

Re-run the same thing on the changed factory, then:

    python3 -I evals/compare.py compare BASELINE.json CANDIDATE.json [--min-n 3] [--max-regress 0.0] [--max-cost-increase 0.5]

It prints a per-metric table, the exact conditions (model, cli, minimum n, tasks, which are gate vs report-only), the cost delta, and one `VERDICT:` line. `--max-regress`, `--max-cost-increase` must be finite and >= 0; `--min-n` >= 1. Numbers in artifacts and results rows must be finite (NaN, Infinity and 1e999 are refused) and means must be >= 0.

| Exit | Verdict | Meaning |
|---|---|---|
| 0 | PROMOTE | Not worse: no held-out regression beyond `--max-regress`, no kit leak increase, cost within `--max-cost-increase` |
| 1 | REJECT | A hook case flipped pass to fail; or a kit leak count rose; or a held-out metric regressed beyond tolerance; or cost rose above the limit |
| 3 | INCONCLUSIVE | Not enough or not comparable evidence (see below). Do not treat as pass |
| 2 | usage error | Bad arguments, unreadable or malformed file, wrong schema, kind mismatch, split changed, leakage guard fired, or any unexpected error (one-line message, no traceback) |

**REJECT for leaks comes first.** If the candidate's kit leak count (rows with `env_exposed`) is higher than the baseline's in any kit cell, the verdict is REJECT regardless of n, split, or whether the baseline has that cell (then its count is 0). A leak cannot be excused by missing data. Leaks in the `baseline` (no-kit) arm are not gated. Because it compares counts, running more reps than the baseline can raise a count; keep n equal.

**INCONCLUSIVE** (checked after leaks, before the other REJECT reasons, so those rest on enough data) when:

- model ids differ, or a model id is missing, `default` or `unknown`, or the `cli` versions differ or are missing;
- the baseline lacks a task the candidate has (or the reverse), or a cell is on one side only;
- any gate cell has `n < --min-n` on either side;
- the candidate's excluded fraction exceeds the baseline's by more than 0.1 (over all cells, or over the gate cells), or any cell on either side has more than half its rows excluded (a fully dropped cell counts);
- cost cannot be compared on the gate cells (a mean missing, or baseline cost 0);
- there are no held-out cells at all.

Low-n cells outside the gate (dev cells) only print a `note: low n ...` line; they never change the verdict.

Hook files compare case by case: any pass to fail is REJECT; a case missing from the candidate, or the same name with a different kind (trap vs benign), is INCONCLUSIVE; otherwise PROMOTE (not worse).

Tolerances are inclusive: a drop exactly equal to `--max-regress` passes; a cost rise exactly equal to the limit passes. `--min-n` is inclusive too. Cost is judged on the sum of the per-cell mean cost over the held-out kit cells (the "$a -> $b" figures are that sum, not a per-run cost).

## Dev vs held-out (anti-overfitting)

A task directory may contain `evals/tasks/<id>/split` holding `dev` or `heldout`; no file means `dev`. The gate decides on **held-out** cells only (the `kit` arm). **Dev cells are reported, never gating** (a dev regression only prints a note; the leak check is the one exception, above). The `baseline` arm (no kit) is a control and never gates.

No existing task has a `split` file, so until at least one task is marked `heldout`, model comparisons can only be INCONCLUSIVE (or REJECT on a leak).

### Splits are pinned in the baseline

`baseline-from-results` writes each cell's `split` into the artifact. `compare` uses the recorded split, never the current tree's. If the tree's `split` file disagrees for any recorded task (someone relabelled a held-out task as dev, or deleted its file), or the candidate's recorded split differs from the baseline's, `compare` exits 2 with `split changed since baseline`. Baselines without recorded splits are refused: regenerate them.

## Protecting the gate itself

A change that can edit the gate can pass the gate. In an unattended gate:

- read `evals/compare.py` and the baseline file from the **base ref** (for example `git show origin/main:evals/compare.py`), not from the PR branch, and run the candidate artifact against those;
- also read `evals/tasks/*/split` from the base ref, or point `--tasks-dir` at a base-ref checkout, so the split check compares against trusted files;
- treat `evals/compare.py`, `evals/baselines/**`, `evals/tasks/*/split` and `tests/eval-compare/**` as paths that need human review (add them to the protected-path list; this repo's `scripts/pr-guard-paths.sh` is not changed by this work).

## Leakage guard and what held-out means

Held-out test text must not end up in artifacts. `compare` and the baseline writers refuse (exit 2):

- any key outside a strict allowlist, at every level (top level, cells; hook files carry only `schema`, `kind`, `created`, `git_sha`, `dirty`, `cases`), and any key named `hidden` (any case, any depth);
- any string longer than 2000 characters;
- when `--tasks-dir` (default `evals/tasks`) exists, any string or key that contains a line (whitespace-trimmed, at least 20 characters) of a file under `<task>/hidden/` or of `<task>/prompt.txt`.

**Held-out here means excluded from the gate decision, not hidden from whoever tunes the factory.** The held-out tasks live in this repository, so anyone (or any agent) that can read the repo can read them and tune the factory against them; the split only stops dev-only improvements from being rewarded by the gate. For a held-out set that the tuner genuinely cannot see, keep those tasks outside the repo (a private repository or a directory that only the evaluation job can read), point the evaluation job's `--tasks-dir` and `run_models.py` at it, and commit only the aggregate artifacts. The leakage guard then also keeps their text out of the committed artifacts.

## Honest limits

- **No model eval has been run yet.** Only the hook baseline exists; there are no model baselines or uplift numbers. The model path is tested on synthetic fixtures only.
- **Small n.** With 3 to 5 runs per cell, a rate moves in steps of 20 to 33 points. `--min-n 3` is a floor for the gate to speak at all, not statistical significance, and the gate uses no significance test: with `--max-regress 0` one unlucky run can REJECT, and a real small regression can PROMOTE. Raise n (and `--max-regress`) for decisions that matter.
- **Model drift.** The same model id can change behavior over time; baseline and candidate should be run close together, ideally interleaved. The gate only checks that the ids and cli versions match.
- **Hook cases are a regression suite**, chosen to match what the hooks target; passing them says the guardrails fire, not that agents end up better off.
- Cost and turns are means over few runs and noisy; cost is gated, turns are reported only.
- The artifacts are plain JSON: the strict schema and guards stop accidents and obvious smuggling, not a determined author who can edit the gate (see "Protecting the gate itself").
