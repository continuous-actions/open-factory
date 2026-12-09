# Gap analysis: hosted agent builders vs Open Factory

Checked 2026-12-07 with web search against vendor and third-party pages; sources disagree on dates and prices, so treat the competitor column as indicative and re-verify before relying on it.

Open Factory is a kit (plain files, no daemon). It does not try to be a hosted product. The goal is that an adopter who today picks Grok Build, Codex cloud, Copilot's cloud agent, Jules or Devin can get the same *workflow* from any agent tool they already have, with safer defaults, and own the result.

## What the hosted tools offer

| Capability | Grok Build | Cloud agents (Codex cloud, Copilot, Jules, Devin) |
|---|---|---|
| Plan mode: approve or rewrite the plan before edits | yes | Jules shows plan and diff before PR |
| Parallel subagents, each in its own git worktree | up to 8 | many parallel tasks, one sandbox each |
| Headless mode and editor protocol (ACP) | yes | trigger from issue, chat, schedule |
| Extensibility: AGENTS.md, skills, hooks, MCP, memory | yes | partial |
| Sandboxed execution, background tasks | yes | isolated VM or ephemeral Actions runner per task |
| Usage and cost metering | credits | credits, ACUs, task quotas |
| Any language | yes | yes |

## Where Open Factory stands (after PRs 84 to 101)

Strong: independent review with trust ratings, risk tiers, audit log, lessons memory, eval gate, skill lifecycle, five-tool adapters, issue-to-PR workflow.

## Gaps, ranked by value to adopters

| # | Gap | Why it ranks here | Delivered as |
|---|---|---|---|
| 1 | **Rust only.** The gate, hooks and rules assume Cargo. Most adopters use Node, Python or Go. | Blocks adoption outright. | `scripts/factory-stack.sh` detects the stack and `factory-check.sh` runs its verify commands (docs/stacks.md) |
| 2 | **No parallel lanes.** The rules say "use parallel agents" but nothing creates worktrees, assigns file ownership or checks that lanes stayed in them. | Grok Build's headline feature; the main speed-up. | `scripts/factory-lanes.sh` and the `fan-out` skill (docs/parallel-lanes.md) |
| 3 | **No tool-neutral headless runner.** Unattended runs are a hand-built `claude -p` line. No caps, no plan checkpoint, no run record across tools. | Needed for overnight and scheduled work in every tool. | `scripts/factory-run.sh` (docs/factory-run.md) |
| 4 | Cost and quota visibility per run | Adopters ask "what did that cost". | Run record `usage` field written by gap 3 |
| 5 | Editor and chat front ends (ACP, IDE panels) | Nice, but each tool already has its own. | Not planned: the kit stays tool-neutral |
| 6 | Hosted VM per task | Needs infrastructure. | Not planned: documented path is a container or the opt-in issue-to-PR workflow |
| 7 | Non-code workspaces | Already on docs/roadmap.md. | Not in this batch |

Every item above must keep the security layers: least privilege (no new standing permissions), risk-tiered review (new scripts under `scripts/` count as T2 or higher), run records that feed the audit log and miner, and evals or tests before a skill is promoted.

## Simulated adopter test (2026-12-07)

Five read-only agents each played one adopter, installed the kit into a scratch project of their stack and ran what they could without model calls. Scores are 1 to 10 and are opinions of a model, not user research. Treat them as a way to find blockers, not as a measurement.

| Persona | Satisfaction | Quality | Productivity | Pick over Grok Build? |
|---|---|---|---|---|
| Solo indie dev (TypeScript) | 2 | 3 | 2 | no |
| Startup lead (FastAPI, overnight parallel) | 3 | 6 | 2 | no |
| Enterprise security team (Go, Java) | 4 | 5 | 3 | only if |
| Non-developer ops user | 2 | 4 | 2 | no |
| Codex and Cursor polyglot | 3 | 5 | 3 | no |
| **Average** | **2.8** | **4.6** | **2.4** | 0 of 5 |

Round 1 blockers, in order: the gate printed `ok` with zero checks outside Rust; no parallel lanes; no tool-neutral headless runner or cost figure; AGENTS.md described a Rust-only factory; `audit-report.sh --json` blanked fields.

Round 2, on a tree with those fixed (PRs 103 to 107 and 109):

| Persona | Satisfaction | Quality | Productivity | Pick over Grok Build? |
|---|---|---|---|---|
| Solo indie dev (TypeScript) | 4 | 5 | 3 | no |
| Startup lead (FastAPI, overnight parallel) | 4 | 6 | 3 | no |
| Enterprise security team (Go, Java) | 5 | 6 | 4 | only if |
| Non-developer ops user | 3 | 5 | 3 | no |
| Codex and Cursor polyglot | 5 | 6 | 4 | no |
| **Average** | **4.2** | **5.6** | **3.4** | 0 of 5 |

After round 2 we also shipped: monorepo detection (depth 1 and 2), runner permissions derived from the default branch's stack list, a stack-aware installer that skips Rust agents in non-Rust repos, `.gitignore` entries for lanes and runs, and `safe-merge.sh` in installs. `.factory/stack.conf` is a protected path (PR 110).

Still open after round 2: hooks give no feedback on non-Rust edits; the issue-to-PR workflow is Claude and Rust only; lanes do not launch agents or install dependencies; risk tiers do not treat payments, migrations or customer-facing text as sensitive; audit logging is opt-in and lives in the repo by default; non-code workspaces are roadmap only; nothing has run against a live model.

## Round 3 (on main plus PRs 111 to 114): 5.2 / 6.6 / 4.2, 0 of 5 pick, 2 "only if" (enterprise, polyglot)

Blockers found, since addressed by PRs 115 to 119: the workflow installed no toolchain or dependencies; monorepo sub-projects gave agents zero allowed commands; lanes could not take `--allow-cmd` and merged to local main ungated; the Stop hook was silent with no remote; stale Rust wording; risk tiers missed Gradle and Go vendor supply chain and customer text; pnpm and uv detection; Codex usage not recorded; secret guard missed some credential paths.

## Round 4 (2026-12-08, on main at PR 119)

Same method: five independent read-only agents, scratch projects, no model calls. Scores are model opinions, not user research.

| Persona | Satisfaction | Quality | Productivity | Pick over Grok Build? |
|---|---|---|---|---|
| Solo indie dev (TypeScript, pnpm) | 5 | 6 | 4 | only if |
| Startup lead (FastAPI, uv, overnight lanes) | 5 | 7 | 4 | only if |
| Enterprise security team (Go, Java) | 6 | 7 | 4 | only if |
| Non-developer ops user | 3 | 4 | 2 | no |
| Codex and Cursor polyglot | 6 | 7 | 5 | only if |
| **Average** | **5.0** | **6.2** | **3.8** | 0 of 5 yes, 4 only if |

Trend (satisfaction / quality / productivity): round 1 2.8/4.6/2.4, round 2 4.2/5.6/3.4, round 3 5.2/6.6/4.2, round 4 5.0/6.2/3.8. Scores did not rise: personas tested more deeply and found first-run problems that earlier rounds could not reach. The remaining "only if" conditions are the same everywhere: a first run that works without hand-editing, and proof from a live session.

### Ranked blockers

| # | Blocker | Personas | Evidence |
|---|---|---|---|
| 1 | **FIXED (PR 123 ships it in install.sh and install.ps1; install now says to commit to the default branch). Installer does not ship `scripts/factory-allowlist.sh`** (verified: a fresh install lacks it; `grep allowlist install.sh` is empty). The runner then allows no stack commands, so headless and lane agents cannot run tests. The first-run need to commit the kit to the default branch is also not explained. | indie, FastAPI, enterprise | `factory-run: no scripts/factory-allowlist.sh on the default branch` |
| 2 | **Stop hook noise and false pass**: long "no default branch" warning on every edit with no remote; a pre-existing failure on an untouched file hides a new one ("names none of the files you changed"). Custom `stack.conf` rows ignored on local-only main. | indie, FastAPI, polyglot | `stack-check.sh` |
| 3 | **First gate run is red or cryptic on fresh projects**: pytest exit 5 (no tests) is FAIL; no "run `pnpm install`" hint; empty `uv.lock` error; new project fails ruff I001; uv TLS warning noise; no `.gradle/` in installed `.gitignore` so risk tiers list cache files. | indie, FastAPI, polyglot, enterprise | `factory-stack.sh`, `install.sh` |
| 4 | **Lane ergonomics**: manifest format is strict and easy to get wrong, with no `lanes init` or example; lanes do not derive a setup (dependency install) or allowed stack checks from the detected stack. | indie, FastAPI, polyglot | `factory-lanes.sh`, docs/parallel-lanes.md |
| 5 | **Cursor cannot be driven by runner or lanes** (`unknown tool: cursor`); hook payload shapes for Codex and Cursor are unverified against a live session; nothing has fired in any live session. | polyglot, enterprise | `factory-run.sh`, `adapters/README.md` |
| 6 | **Enterprise evidence**: audit log opt-in and in-repo by default, no truncation detection, signing or SIEM shipper, no control mapping; no CVE, licence or SBOM scanning; no shipped container or devcontainer for isolation. | enterprise | docs/audit-log.md, docs/security.md |
| 7 | **Non-code work is still only a roadmap**: README does not say "code repos only today"; no docs or markdown stack (link check) so a KB repo says NOTHING CHECKED; connector write tools (for example Gmail send) are not guarded; install ships Rust rules and engineering-only agents into a non-code repo; quickstart assumes GitHub PRs. | ops | docs/roadmap.md, README.md |
| 8 | **Cost visibility**: only per-run JSON, no cross-run or per-lane total; Codex and Gemini cost is null. | indie | `.factory/runs/` |

### Suggested workstreams (separable file ownership)

1. First-run reliability: items 1 and 3 and the install-time gitignore. Owns `install.sh`, `install.ps1`, `scripts/factory-stack.sh`, `scripts/factory-allowlist.sh`, `docs/stacks.md`, `docs/quickstart.md`.
2. Hook feedback: item 2. Owns `hooks/`, `.agents/hooks/stack-check.sh`, `tests/hooks/`.
3. Lanes and runner: items 4, 5 and 8. Owns `scripts/factory-lanes.sh`, `scripts/factory-run.sh`, `docs/parallel-lanes.md`, `docs/factory-run.md`.
4. Enterprise evidence: item 6. Owns `docs/audit-log.md`, `docs/security.md`, `docs/unattended.md`, audit hook and a new devcontainer example.
5. Non-code workspaces: item 7. Owns `README.md`, `docs/roadmap.md`, `agents-src/` non-code agents, connector guard in `adapters/`.

### Round 4 blocker status (2026-12-09)

Checked against main: items 1 to 5, 7 and 8 are delivered (PRs 123, 125, 126, 128, 129 and the lanes `init` and runner work already on main); item 6 now has a control mapping in [controls.md](controls.md) on top of `factory-scan.sh`, the devcontainer and the audit seals. Still open and unprovable from here: a live session run of every adapter, and Codex and Cursor hook payload shapes.

## Round 5 (2026-12-09, on main at PR 133): 5.2 / 6.6 / 4.2, 0 of 5 pick, 4 "only if", ops "no"

| Persona | Satisfaction | Quality | Productivity | Pick over Grok Build? |
|---|---|---|---|---|
| Indie TS (Next.js, pnpm) | 6 | 7 | 5 | only if the fresh install is quiet and green, and a live transcript exists |
| FastAPI lead (uv, Postgres) | 5 | 7 | 4 | only if a live end-to-end run exists and adopters get PR-triggered CI |
| Enterprise Go/Java security | 6 | 7 | 5 | only if run inside your own sandbox with network egress control |
| Non-developer ops | 3 | 5 | 2 | no (nothing to run for non-code work yet) |
| Codex/Cursor polyglot | 6 | 7 | 5 | only if hooks are proven in live Codex and Cursor sessions |

Round 4 blockers 1 to 5, 7 and 8 were confirmed fixed by the personas. Scores are flat against round 3 and up on round 4 (5.0 / 6.2 / 3.8): the kit is well guarded but still has no live-session proof, which every "only if" depends on.

### Ranked blockers (by number of personas hitting them)

1. `lanes init` proposed the kit's own `scripts/` as a lane and split `migrations` and `alembic` into two lanes (3 personas). Fixed in this round; the manifest still defaults to `<repo>.lanes` outside the repo, on purpose, so `start` sees a clean checkout.
2. The Stop-time stack check is noisy on a fresh install (no remote, and it reports the kit's own commit as unchecked source) (2). Open: another thread owns the Stop hooks.
3. Python-only repos with no configured linter report "NOTHING CHECKED (no supported stack detected)", and the installer then ships Rust agents on Codex and Cursor (2). Open.
4. A markdown-only repo with the kit installed was not detected as docs, because the kit's own `.py` scripts counted as source (1, ops). Fixed in this round.
5. `.env*` was not gitignored by the installer while the runner allows `git add -A` (1). The gitignore half is fixed in this round; replacing `git add -A` in `factory-run.sh` is open (another thread owns that file).
6. No PR-triggered gate workflow for adopters (1). Fixed after round 5: copy-and-edit template at docs/templates/factory-gate.yml (not auto-installed).
7. `audit-report.sh` did not mention a broken hash chain unless `--verify` was passed (1). Fixed in this round: every report now verifies the chain and exits 3 when it is broken.
8. A fresh pnpm project fails the gate because `node_modules` is missing, and nothing offers to install (1). Open.
9. Non-code work: no document, support or spreadsheet agents, and the connector guard misses `move-pages` tools (1). Fixed after round 5: `move`, `restore`, `execute` and `run_action` names are blocked. Rest open (see the roadmap).
10. Never run against a live model: every persona's "only if". Open and not provable from this environment.

