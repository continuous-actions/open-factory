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
