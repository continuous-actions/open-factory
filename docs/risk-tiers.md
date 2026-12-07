# Risk tiers

`scripts/risk-tier.sh` sorts a change into a tier from its changed paths (and, in git mode, a few diff lines). The tier decides who reviews it. Review runs at agent speed; humans are kept for the top tier.

```
scripts/risk-tier.sh [--base REF] [--head REF] [--files-from FILE|-] [--json] [--explain] [--allow-empty]
```

Output starts with `TIER=T0|T1|T2|T3`, then `REVIEW=none|one-narrow|two-narrow|human`, then `REASON=` lines. Exit 0 on success, 1 if the tier could not be computed (it prints `TIER=T3`, fail closed), 2 on bad usage. A missing or empty `TIER=` line means T3. Zero changed files is never T0 (`TIER=T3`, exit 1) unless `--allow-empty`. Git mode without `--head` covers commits since the merge base plus the working tree (staged, unstaged, untracked non-ignored); with `--head` only base...head. The script never runs `gh`.

| Tier | What | Review |
|---|---|---|
| T0 | Docs, markdown, images, images, `README`/`LICENSE`/`CHANGELOG`-like text and `.txt` under `docs/`: no executable or config effect | none, checks only |
| T1 | Ordinary source and tests (new test files too: `cargo test` runs them); any unknown file type | one narrow independent read-only reviewer |
| T2 | Dependency manifests and lockfiles, `build.rs`, macro crates, `unsafe`/FFI/wasm-bindgen in changed lines, public API files, installers, release or publish scripts, any shell script (`*.sh`), CMake/Make/just files, `unsafe_code`/`forbid(unsafe`/`#![allow(` lint changes, config keys, mode changes, deleted tests, unusual path characters | two narrow reviewers with different concerns, both approve; no self-merge otherwise |
| T3 | Everything `scripts/pr-guard-paths.sh` protects, agent/skill/hook/settings/instruction files, `Self-merge:` lines, paths matching `*auth*` `*crypto*` `*secret*` `*credential*` `*token*`, `safe-merge`/`land-pr`, symlinks, submodules, traversal or control characters, renames into any of these | human review; an agent prepares the PR and never merges |

`scripts/` is T3 as a whole, while `*.sh` elsewhere is T2: scripts an adopter adds get stricter review than app code. Also T3: `evals/` (the eval gate, graders, hidden tests and baselines decide what gets promoted), `tests/eval-compare/`, `.open-factory/`, and the target of any tracked symlink that sits at a T3 path. The highest tier of any changed file wins. Both sides of a rename are checked. Unknown types are T1, never T0.

## Why narrow reviewers

Each reviewer gets one concern (correctness, security, wasm, tests), read-only tools, and the diff. A reviewer that is also asked "is this good overall" drifts to style. A reviewer with write tools can be talked into fixing instead of judging. A reviewer that wrote the change shares its blind spots. Two different concerns at T2 means two chances to catch what the first one's framing missed.

## Why humans only at T3

T3 paths are the ones that decide what the agents may do: hooks, permissions, review and merge rules, secrets. A reviewing agent there would be judging changes to its own constraints. Everything below that is reversible code, where independent agent review plus CI is proportionate, and human attention is better spent on T3.

## Extending

Add `.open-factory/risk-tiers.conf`, lines `T2 glob` or `T3 glob` (case-insensitive, `*` crosses `/`, a trailing `/` means everything under it, `#` comments):

```
T3 crates/billing/*
T2 migrations/
```

An override can only raise a tier. Malformed lines are ignored, never an error. The file is itself T3, so a PR cannot edit its own rules past a human.

## Enforcement

The agent tiers its own change, so the tier is advisory unless something else holds it. `land-pr` runs the BASE branch's copy of the script on fetched refs, never the PR's. Recommended, not shipped: a CODEOWNERS entry for T3 paths and a required CI check that runs the tier script from the base.

```
# CODEOWNERS (human owners for T3 paths)
/.github/   @your-org/maintainers
/.claude/   @your-org/maintainers
/.agents/   @your-org/maintainers
/scripts/   @your-org/maintainers
/evals/ @your-org/maintainers
/tests/eval-compare/ @your-org/maintainers
AGENTS.md   @your-org/maintainers
```

## Limits

- It is a path heuristic. A one-line change in a T1 file can still be dangerous; reviewers read the diff, not just the tier.
- `--files-from` sees only the paths it is given: not the old path of a rename, modes, deleted tests or content. land-pr uses git mode instead, after the guard script.
- Content checks (`unsafe`, `Self-merge:`) work only in git mode and only on added or removed lines.
- A PR description, comment or commit message never lowers a tier. The `*auth*` globs also catch `author.md`; that is deliberate, not a bug.
- Reviewer verdicts are advisory until the reviewer is trust-rated (`scripts/reviewer-trust.sh`, when present).
