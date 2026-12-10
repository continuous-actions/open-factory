# Risk tiers

`scripts/risk-tier.sh` sorts a change into a tier from its changed paths (and, in git mode, a few diff lines). The tier decides who reviews it. Review runs at agent speed; humans are kept for the top tier.

Tiers are path-based (plus a few diff-line triggers): a new source file that spawns processes at init time is not detected, so read the diff of new code. `.envrc`, `.tool-versions` and `mise.toml` at the repo root are T2 ("auto-run on cd"): they run on the host when someone enters the directory.

```
scripts/risk-tier.sh [--base REF] [--head REF] [--files-from FILE|-] [--json] [--explain] [--allow-empty]
```

Output starts with `TIER=T0|T1|T2|T3`, then `REVIEW=none|one-narrow|two-narrow|human`, then `REASON=` lines. `--explain` adds one `FILE=<tier> <path> (<why>)` line per file. Exit 0 on success, 1 if the tier could not be computed, 2 on bad usage. A missing or empty `TIER=` line means T3. Git mode without `--head` covers commits since the merge base plus the index and the working tree (staged, unstaged, untracked non-ignored; a staged edit later undone on disk still counts); with `--head` only base...head. Every `git diff` runs with `--no-color`, so a `color.diff=always` config cannot hide lines from the content checks. The script never runs `gh`.

When it cannot compute a tier it prints `TIER=T3`, the reason, and one `NEXT=` line with the step that gets a real tier (with `--json`, a `"next"` field; the same text goes to stderr):

| Situation | Result | `NEXT=` says |
|---|---|---|
| Git mode, base resolved, diff empty, and either no `--head` or a head with commits beyond the base | `T0`, exit 0, `no changes vs base <base>: nothing to review` | (not a failure) |
| `--head` not ahead of the base (merge base = head: swapped `--base`/`--head`, or a stale head) | `T3`, exit 1 | fetch the current PR head and pass `--base <target> --head <PR head>` |
| `--files-from` list empty | `T3`, exit 1 (an empty list can mean `gh` failed) | check the producer's output, use git mode, or `--allow-empty` |
| No `origin/main`/`main`/`master`, or `--base` unknown | `T3`, exit 1 | `git fetch origin`, or pass `--base` |
| `--head` unknown | `T3`, exit 1 | fetch the PR head, or pass `--head` |
| No shared history (shallow clone) | `T3`, exit 1 | `git fetch --unshallow` (or `--deepen`) |
| Not a git repository | `T3`, exit 1 | run inside the repo, or use `--files-from` |
| `git diff` / `git ls-files` failed | `T3`, exit 1 | run the git command by hand to see the error |

| Tier | What | Review |
|---|---|---|
| T0 | Docs, markdown, images, `README`/`LICENSE`/`CHANGELOG`-like text and `.txt` under `docs/`: no executable or config effect | none, checks only |
| T1 | Ordinary source and tests (new test files too: the test suite runs them); any unknown file type | one narrow independent read-only reviewer |
| T2 | Supply chain: dependency manifests, lockfiles, `vendor/`, version catalogs, `settings.gradle*`; request gates: web `middleware.*`/`proxy.*`, `next.config.*`; `build.rs`, macro crates, `unsafe`/FFI/wasm-bindgen in changed lines, Go `//go:generate`/`//go:linkname`/`#cgo`/`import "C"`/`unsafe` in changed `*.go` lines, release and CI pipeline config outside `.github/`, public API files, installers, release or publish scripts, any shell script (`*.sh`), CMake/Make/just files, `unsafe_code`/`forbid(unsafe`/`#![allow(` lint changes, config keys, mode changes, deleted tests, unusual path characters; the business-sensitive categories below | two narrow reviewers with different concerns, both approve; no self-merge otherwise |
| T3 | Everything `scripts/pr-guard-paths.sh` protects, build-tool wrappers and dependency verification metadata (below), agent/skill/hook/settings/instruction files, `Self-merge:` lines, paths matching `*auth*` `*crypto*` `*secret*` `*credential*` `*token*`, `safe-merge`/`land-pr`, symlinks, submodules, traversal or control characters, renames into any of these | human review; an agent prepares the PR and never merges |

`scripts/` is T3 as a whole, while `*.sh` elsewhere is T2: scripts an adopter adds get stricter review than app code. Also T3: `evals/` (the eval gate, graders, hidden tests and baselines decide what gets promoted), `tests/eval-compare/`, `.open-factory/`, and the target of any tracked symlink that sits at a T3 path. The highest tier of any changed file wins. Both sides of a rename are checked. Unknown types are T1, never T0.

## Supply chain and request gates

Matched case-insensitively at any depth; the reason starts with `supply chain:`, `request gate:`, `release config:`, `CI pipeline config:` or `lint config:`.

| Tier | Paths | Why |
|---|---|---|
| T3 | `gradlew`, `gradlew.bat`, `gradle/wrapper/*` (`gradle-wrapper.jar`, `gradle-wrapper.properties`), `mvnw`, `mvnw.cmd`, everything under `.mvn/` (`wrapper/*`, `extensions.xml`, `maven.config`), `gradle/verification-metadata.xml`, `gradle/verification-keyring*`, `.yarn/releases/*`, `.yarn/plugins/*`, `.pnpmfile.cjs` | build-tool wrappers and package-manager binaries execute, and verification metadata decides what may execute, on every dev and CI machine |
| T3 | `.yarnrc`, `.yarnrc.yml`, `.npmrc` | package-manager config can point every install at arbitrary code (`yarnPath`, `pnpmfile=`, `node-options`, `script-shell`). `.npmrc` is T3 rather than T2 on purpose: a path-only check cannot tell a registry URL from a `pnpmfile=` line, and `.npmrc` edits are rare enough that a human look costs little |
| T2 | Lockfiles (`Cargo.lock`, `package-lock.json`, `npm-shrinkwrap.json`, `yarn.lock`, `pnpm-lock.yaml`, `bun.lock*`, `go.sum`, `go.work.sum`, `poetry.lock`, `Pipfile.lock`, `uv.lock`, `pdm.lock`, `Gemfile.lock`, `composer.lock`, `gradle.lockfile`, `*.lockfile`, `flake.lock`, `Package.resolved`, `Podfile.lock`, `mix.lock`, `pubspec.lock`, `packages.lock.json`), `vendor/`, version catalogs (`libs.versions.toml`, `gradle/*.versions.toml`), `settings.gradle*` | supply chain: they pin or carry third-party code |
| T2 | Manifests and registry config: `Cargo.toml`, `package.json`, `go.mod`, `go.work`, `requirements*.txt`, `pyproject.toml`, `Pipfile`, `Gemfile`, `composer.json`, other `.yarnrc*` files | supply chain: they choose dependencies and registries. In git mode an added `replace` directive in `go.mod` or `go.work` adds a `REASON=` naming it (`replace directive in changed lines: <old> => <new>`); the tier stays T2 |
| T2 | Build files that declare dependencies and run plugins: `pom.xml`, `build.gradle`, `build.gradle.kts`, `setup.py` (root or nested), and Gradle build logic under `buildSrc/` and `build-logic/` | supply chain: build code runs on every build |
| T2 | `.goreleaser.{yml,yaml}`, `.goreleaser.*.{yml,yaml}`, `goreleaser.{yml,yaml}` | release config: builds, signs and publishes release artifacts |
| T2 | `Jenkinsfile*`, `.gitlab-ci.{yml,yaml}`, `.gitlab-ci/`, `azure-pipelines*.{yml,yaml}`, `.azure-pipelines/`, `.azuredevops/`, `.circleci/`, `bitbucket-pipelines.yml`, `.travis.yml`, `.buildkite/`, `.drone.yml`, `.woodpecker.{yml,yaml}`, `.woodpecker/`, `.gitea/workflows/`, `.forgejo/workflows/`, `.gitlab/ci/`, `*.gitlab-ci.{yml,yaml}`, `appveyor.yml`, `cloudbuild.{yml,yaml,json}`, `buildspec.{yml,yaml}`, `.tekton/` | CI pipeline config: runs with CI secrets and can publish or deploy (`.github/` is already T3 as a guard path) |
| T2 | `.golangci.{yml,yaml,toml,json}` | lint config: can disable security linters (`gosec`, `errcheck`) repo-wide |
| T2 | Go source (`*.go`) whose changed lines add or remove `//go:generate`, `//go:linkname`, `#cgo`, `import "C"` (also a grouped `"C"` import), `C.<name>` calls, `#include` (edits inside a cgo preamble), the `"unsafe"` import or `unsafe.<Name>` (git mode only); `vendor/` files are tiered by path (T2) and never content-scanned; unchanged context lines never count. Native code files `*.syso` and `*.s` are always T2, and `*.c`, `*.cc`, `*.cpp`, `*.m`, `*.h` are T2 when a `go.mod` exists in the file's directory or an ancestor (checked on disk): reason `native code linked into the build`. A `replace` REASON ignores `//` comment lines | `go:generate` runs commands, cgo links C, linkname and unsafe bypass the type system. A plain Go change stays T1, and words like `unsafety` do not match |
| T2 | `middleware.{js,ts,jsx,tsx,mjs,cjs,mts,cts}`, `_middleware.{js,ts,jsx,tsx}`, `proxy.{js,ts,mjs,cjs,mts,cts}` (Next.js 16), `next.config.*` | request gate: runs before every matched request, or sets headers, redirects and rewrites |

`.cargo/` (including `.cargo/config` and `.cargo/config.toml`, which can set a `rustc-wrapper` or a registry) is already T3 as a guard path.

A gate under an `auth` path (`src/auth/middleware.ts`, `app/api/auth/**`) is T3 by the `*auth*` rule. `proxy.*` matches at any depth and over-matches on purpose.

## Business-sensitive paths (T2)

Matched case-insensitively at any depth; each reason names its category in `REASON=` and `--explain`. They raise to at least T2 and never lower: an `*auth*`, `*secret*` or `*token*` name inside them is still T3.

| Category | Paths |
|---|---|
| Payments, billing, money | any path containing `payment`, `billing`, `checkout`, `invoice`, `stripe`, `paypal`, `subscription`, `refund`, `payroll` |
| Database migration or schema | `migrations/`, `migrate/` (Rails `db/migrate/`), `alembic/`, `flyway/`, `liquibase/`, `prisma/migrations/`, `*.sql`, `schema.rb`, `schema.prisma` |
| Infrastructure or deployment | `*.tf`, `*.tfvars`, `*.hcl`, `terraform/`, `k8s/`, `kubernetes/`, `kustomization.y*ml`, `helm/`, `Chart.yaml`, YAML/`.tpl` under `charts/`, `Dockerfile*`, `Containerfile*`, `docker-compose*`, `compose.y*ml`, `Pulumi.*`, `cloudformation/`, `ansible/`, `Procfile`, `fly.toml`, `netlify.toml`, `vercel.json`, `serverless.y*ml`. CI workflows (`.github/`) are already T3. |
| Customer-facing text | `templates/email*`, `templates/mail*`, `emails/`, `email-templates/`, `mail/templates/`, `mailers/`, `locales/`, `locale/`, `i18n/`, `l10n/`, `translations/`, `*.po`, `*.pot`, `*.xliff`; file names `terms`, `terms.*`/`terms-*`/`terms_*`, the same for `privacy`, `tos` and `eula`, and `*policy*` with a text or page extension (`.md`, `.mdx`, `.txt`, `.html`, `.htm`, `.rst`, `.adoc`) |
| Financial data | `*.csv`, `*.tsv`, `*.xlsx`, `*.xlsm`, `*.xls`, `*.ods`, `*.parquet`, `*.json` under `finance/`, `accounting/`, `ledger/`, `ledgers/` (and `invoice*`/`payroll*` anywhere, via the first row) |

The substring rules over-match on purpose (`striped.css`, a pub/sub `subscription`, `retry-policy.md`): a false positive costs a second reviewer, a miss lets a refund rule or a migration through on one. To add your own, use the raise-only override below (for example `T2 crates/ledger/` or `T3 app/payments/`); to send a whole category to a human, use a preset (`preset payments T3`).

Not shipped: an owner file such as `.factory/risk.conf` that could switch categories off or move them. Raising needs no trust (the existing override already does it), and lowering would need a file read from the default branch and a second trust path into the merge gate; that risk outweighs the convenience, so the categories are fixed in the script.

## Kit install

Installing the kit adds hooks, skills, settings and instruction files, all T3 paths, so the install change is T3 and a human reviews it. The tier is never lowered for it: the hashes in `.open-factory/manifest.json` are written in the same change, so a match proves only that the files agree with a manifest the same author could have written, not that they are the genuine kit.

To make that review quick, when (in git mode) every changed file is a path the installer writes, added in this change, a regular file whose sha256 (CR bytes removed) equals its manifest entry, plus the manifest itself and at most `.gitignore` lines the manifest records, and the merge base has no manifest, the output keeps `TIER=T3` and adds, first among the reasons:

```
REASON=T3 kit install: looks like a fresh Open Factory install: compare against a clean install (diff -r) before approving
NEXT=install the same kit version into a clean checkout of the base, then diff -r it against this change; ...
```

(with `--json`, a `"next"` field). The reviewer installs the same kit version into a clean checkout and runs `diff -r` against the change; only the install summary should differ. Anything else in the change, a kit update (the base already has a manifest), or `--files-from` input (no content to hash) gets no hint.

## Why narrow reviewers

Each reviewer gets one concern (correctness, security, wasm, tests), read-only tools, and the diff. A reviewer that is also asked "is this good overall" drifts to style. A reviewer with write tools can be talked into fixing instead of judging. A reviewer that wrote the change shares its blind spots. Two different concerns at T2 means two chances to catch what the first one's framing missed.

## Why humans only at T3

T3 paths are the ones that decide what the agents may do: hooks, permissions, review and merge rules, secrets. A reviewing agent there would be judging changes to its own constraints. Everything below that is reversible code, where independent agent review plus CI is proportionate, and human attention is better spent on T3.

## Extending

Add `.open-factory/risk-tiers.conf`, lines `T2 glob`, `T3 glob` or `preset <name> T3` (case-insensitive, tier words too, `*` crosses `/`, a trailing `/` means everything under it, `#` comments, blank lines; a UTF-8 BOM on the first line is ignored):

```
T3 crates/billing/*
T2 migrations/
```

### Presets: a whole category to a human

A line `preset <name> T2|T3` raises every file in a built-in category:

| Preset | Raises |
|---|---|
| `customer-text` | email templates, translations, legal and policy pages |
| `payments` | payments, billing or money paths, and financial data files |
| `migrations` | database migrations and schema |
| `infra` | infrastructure and deployment config |
| `supply-chain` | wrappers, `.mvn/`, verification metadata, `.yarnrc*`, `.npmrc`, lockfiles, `vendor/`, version catalogs, dependency manifests, `pom.xml`, `build.gradle*`, `setup.py`, `buildSrc/`, `build-logic/` |

Teams that send customer email should add `preset customer-text T3`, so a template or translation change waits for a person, not two agents:

```
preset customer-text T3
preset payments T3
```

A raised file's `REASON=` names the override (`override: preset payments T3 in .open-factory/risk-tiers.conf`, or `override: T3 glob config/* in ...`), not the category it was raised from. `T2` is accepted but changes nothing (the categories are T2 already). A `preset` line that is not exactly `preset <known name> T2|T3` (an unknown or misspelled name, a missing or other tier, extra words) fails closed: `TIER=T3`, exit 1, and a `NEXT=` line listing the names, because an owner who asked for a human must not silently get agents.

Every other non-comment line (`T0`/`T1` lines, a missing or extra word, `presets payments T3`, `preset: payments T3`, `T3 preset payments`) fails closed the same way: a rule an owner wrote is never silently dropped. An override can only raise a tier. The file is itself T3, so a PR cannot edit its own rules past a human. Since it can only raise, it is read from the working tree (`--files-from` run outside any checkout reads `./.open-factory/risk-tiers.conf` if present, and otherwise prints a note on stderr and a `REASON=info: no risk-tiers.conf was read` line); nothing can lower a tier or switch off a built-in category.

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
- An empty git-mode diff is T0 only in working-tree mode or when `--head` has commits beyond the base; a `--head` at or behind the merge base is T3. An empty `--files-from` list is still T3.
- A PR description, comment or commit message never lowers a tier. The `*auth*` globs also catch `author.md`; that is deliberate, not a bug.
- Reviewer verdicts are advisory until the reviewer is trust-rated (`scripts/reviewer-trust.sh`, when present).

## Which branch the tier is computed against

A branch's tier is computed against the PR target branch (`origin/main`, then `main`, then `master` as the fallback; for a lane, the branch the run started from), via the merge base with it. So guard paths such as `.factory/stack.conf` count as changed whenever the branch differs from the default branch there. Land `.factory/stack.conf` (and the rest of the kit) on the default branch before starting lanes; otherwise every lane that carries or edits it is T3 and needs a human review. Later edits to `stack.conf` make that branch T3 too.
