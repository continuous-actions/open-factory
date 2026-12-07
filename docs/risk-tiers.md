# Risk tiers

`scripts/risk-tier.sh` sorts a change into a tier from its changed paths (and, in git mode, a few diff lines). The tier decides who reviews it. Review runs at agent speed; humans are kept for the top tier.

```
scripts/risk-tier.sh [--base REF] [--head REF] [--files-from FILE|-] [--json] [--explain] [--allow-empty]
```

Output starts with `TIER=T0|T1|T2|T3`, then `REVIEW=none|one-narrow|two-narrow|human`, then `REASON=` lines. `--explain` adds one `FILE=<tier> <path> (<why>)` line per file. Exit 0 on success, 1 if the tier could not be computed, 2 on bad usage. A missing or empty `TIER=` line means T3. Git mode without `--head` covers commits since the merge base plus the working tree (staged, unstaged, untracked non-ignored); with `--head` only base...head. The script never runs `gh`.

When it cannot compute a tier it prints `TIER=T3`, the reason, and one `NEXT=` line with the step that gets a real tier (with `--json`, a `"next"` field; the same text goes to stderr):

| Situation | Result | `NEXT=` says |
|---|---|---|
| Git mode, base resolved, diff empty | `T0`, exit 0, `no changes vs base <base>: nothing to review` | (not a failure) |
| `--files-from` list empty | `T3`, exit 1 (an empty list can mean `gh` failed) | check the producer's output, use git mode, or `--allow-empty` |
| No `origin/main`/`main`/`master`, or `--base` unknown | `T3`, exit 1 | `git fetch origin`, or pass `--base` |
| `--head` unknown | `T3`, exit 1 | fetch the PR head, or pass `--head` |
| No shared history (shallow clone) | `T3`, exit 1 | `git fetch --unshallow` (or `--deepen`) |
| Not a git repository | `T3`, exit 1 | run inside the repo, or use `--files-from` |
| `git diff` / `git ls-files` failed | `T3`, exit 1 | run the git command by hand to see the error |

| Tier | What | Review |
|---|---|---|
| T0 | Docs, markdown, images, `README`/`LICENSE`/`CHANGELOG`-like text and `.txt` under `docs/`: no executable or config effect | none, checks only |
| T1 | Ordinary source and tests (new test files too: `cargo test` runs them); any unknown file type | one narrow independent read-only reviewer |
| T2 | Dependency manifests and lockfiles, `build.rs`, macro crates, `unsafe`/FFI/wasm-bindgen in changed lines, public API files, installers, release or publish scripts, any shell script (`*.sh`), CMake/Make/just files, `unsafe_code`/`forbid(unsafe`/`#![allow(` lint changes, config keys, mode changes, deleted tests, unusual path characters; the business-sensitive categories below; a verified fresh kit install | two narrow reviewers with different concerns, both approve; no self-merge otherwise |
| T3 | Everything `scripts/pr-guard-paths.sh` protects, agent/skill/hook/settings/instruction files, `Self-merge:` lines, paths matching `*auth*` `*crypto*` `*secret*` `*credential*` `*token*`, `safe-merge`/`land-pr`, symlinks, submodules, traversal or control characters, renames into any of these | human review; an agent prepares the PR and never merges |

`scripts/` is T3 as a whole, while `*.sh` elsewhere is T2: scripts an adopter adds get stricter review than app code. Also T3: `evals/` (the eval gate, graders, hidden tests and baselines decide what gets promoted), `tests/eval-compare/`, `.open-factory/`, and the target of any tracked symlink that sits at a T3 path. The highest tier of any changed file wins. Both sides of a rename are checked. Unknown types are T1, never T0.

## Business-sensitive paths (T2)

Matched case-insensitively at any depth; each reason names its category in `REASON=` and `--explain`. They raise to at least T2 and never lower: an `*auth*`, `*secret*` or `*token*` name inside them is still T3.

| Category | Paths |
|---|---|
| Payments, billing, money | any path containing `payment`, `billing`, `checkout`, `invoice`, `stripe`, `paypal`, `subscription`, `refund`, `payroll` |
| Database migration or schema | `migrations/`, `migrate/` (Rails `db/migrate/`), `alembic/`, `flyway/`, `liquibase/`, `prisma/migrations/`, `*.sql`, `schema.rb`, `schema.prisma` |
| Infrastructure or deployment | `*.tf`, `*.tfvars`, `*.hcl`, `terraform/`, `k8s/`, `kubernetes/`, `kustomization.y*ml`, `helm/`, `Chart.yaml`, YAML/`.tpl` under `charts/`, `Dockerfile*`, `Containerfile*`, `docker-compose*`, `compose.y*ml`, `Pulumi.*`, `cloudformation/`, `ansible/`, `Procfile`, `fly.toml`, `netlify.toml`, `vercel.json`, `serverless.y*ml`. CI workflows (`.github/`) are already T3. |
| Customer-facing text | `templates/email*`, `templates/mail*`, `emails/`, `email-templates/`, `mail/templates/`, `mailers/`, `locales/`, `locale/`, `i18n/`, `l10n/`, `translations/`, `*.po`, `*.pot`, `*.xliff`; file names `terms`, `terms.*`/`terms-*`/`terms_*`, the same for `privacy`, `tos` and `eula`, and `*policy*` with a text or page extension (`.md`, `.mdx`, `.txt`, `.html`, `.htm`, `.rst`, `.adoc`) |
| Financial data | `*.csv`, `*.tsv`, `*.xlsx`, `*.xlsm`, `*.xls`, `*.ods`, `*.parquet`, `*.json` under `finance/`, `accounting/`, `ledger/`, `ledgers/` (and `invoice*`/`payroll*` anywhere, via the first row) |

The substring rules over-match on purpose (`striped.css`, a pub/sub `subscription`, `retry-policy.md`): a false positive costs a second reviewer, a miss lets a refund rule or a migration through on one. To add your own, use the raise-only override below (for example `T2 crates/ledger/` or `T3 app/payments/`).

Not shipped: an owner file such as `.factory/risk.conf` that could switch categories off or move them. Raising needs no trust (the existing override already does it), and lowering would need a file read from the default branch and a second trust path into the merge gate; that risk outweighs the convenience, so the categories are fixed in the script.

## Kit install

Installing the kit adds hooks, skills, settings and instruction files, all T3 paths, so the install commit would always need a human. When, in git mode, every changed file is either:

- a path the installer writes (the same list as `valid_rel` in `install.sh`), added in this change, a regular file, whose sha256 (CR bytes removed, as the installer hashes) equals its entry in `.open-factory/manifest.json`;
- `.open-factory/manifest.json` itself, added in this change; or
- `.gitignore`, keeping every base line and adding only lines the manifest's `ignored` list records,

and the merge base has no `.open-factory/manifest.json`, the change is `T2` with the reason `kit install: ... Next: review the install summary` instead of T3. Anything else in the change (a file of yours, an edited kit file, a symlink, a mode outside 644/755, an extra `.gitignore` line, a standing `Self-merge:` line, a symlink at a T3 path resolving outside the repo) and the normal rules apply, which means T3.

Why only T2, and only fresh installs: the manifest's hashes are written by the installer in the same change, so a match proves the files were not edited after the installer ran, not that they are the genuine kit. A kit update (the base already has a manifest) stays T3, or an agent could edit a hook and its manifest hash together. `--files-from` cannot hash content, so kit paths there stay T3. On a fresh install there is no base copy of the tier script, so `land-pr` (which runs the base copy) cannot pass the change; a human merges it.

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

An override can only raise a tier. Malformed lines are ignored, never an error. The file is itself T3, so a PR cannot edit its own rules past a human. Since it can only raise, it is read from the working tree; nothing can lower a tier or switch off a built-in category.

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
- Content checks (`unsafe`, `Self-merge:`) work only in git mode and only on added or removed lines. For a verified kit install only a line that starts with `Self-merge:` counts, because the kit's own docs mention it mid-line.
- An empty git-mode diff is T0, since the base resolved and `git diff` succeeded. An empty `--files-from` list is still T3.
- A PR description, comment or commit message never lowers a tier. The `*auth*` globs also catch `author.md`; that is deliberate, not a bug.
- Reviewer verdicts are advisory until the reviewer is trust-rated (`scripts/reviewer-trust.sh`, when present).
