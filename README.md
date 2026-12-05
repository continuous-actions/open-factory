# Open Factory

A drop-in Claude Code kit that turns Claude into a ~99%-autonomous engineering team for Rust/WASM workspaces. You give direction; it investigates, delegates, implements, verifies, reviews and reports.

## Install (30 seconds)
```
git clone https://github.com/continuous-actions/open-factory
./open-factory/install.sh /path/to/your/rust-project
```
Needs `jq` (the installer checks). Existing files are never overwritten (`.gitignore` only gets one line appended); conflicts land beside them as `*.factory-new`.
Then run `claude` in your project and ask for something.

### Or install as a Claude Code plugin
```
/plugin marketplace add continuous-actions/open-factory
/plugin install open-factory@open-factory
```
Pick the plugin or `install.sh`, not both: with both, the hooks fire twice. The hooks need `jq` either way. (`claude plugin validate .` is not run in CI because the Claude CLI is not installed on the runner; run it locally before releases.)

## What you get
| Path | Purpose |
|---|---|
| `CLAUDE.md` | Short contract: when to ask, workflow, commands, gotchas |
| `.claude/rules/` | Path-scoped Rust and core-crate rules, loaded only when matching files are touched |
| `.claude/agents/` | dependency-scout, architecture-researcher, rust-specialist, wasm-specialist, security-auditor, test-engineer, adversarial-reviewer, pr-reviewer (merge gate); each tuned, see below |
| `.claude/skills/` | `understand-plan`, `implement-verify`, `audit-deliver`, `land-pr` (self-merge after CI + independent review) |
| `.claude/settings.json` + `hooks/` | Light guards: block `.env`/secret writes, flag production `unwrap`/`panic!` (opt out per line with `// factory:allow-panic`), `cargo fmt --check` on stop |

## Agent tuning
Each agent has its own `model`, `effort` and `maxTurns` (frontmatter fields from the [subagents docs](https://code.claude.com/docs/en/sub-agents); levels and defaults from [model config](https://code.claude.com/docs/en/model-config)). The docs suggest `haiku` for cheap read-heavy lookups, `sonnet` for balanced daily coding, `opus` for complex reasoning and review, and `low`/`medium` effort for search, `high` or above where verification matters. The table applies that guidance; retune for your budget.

| Agent | Model | Effort | Tools | Why |
|---|---|---|---|---|
| dependency-scout | haiku | low | Read, Glob, Grep | Fact lookup, no judgment |
| architecture-researcher | sonnet | medium | Read, Glob, Grep | Broad read-only exploration |
| rust-specialist | sonnet | high | all | Implementation where correctness matters |
| test-engineer | sonnet | high | all | Edge cases and failure paths |
| wasm-specialist | sonnet | high | + Bash | Needs `cargo check` for targets |
| security-auditor | opus | xhigh | + Bash | Adversarial reasoning, `cargo audit` |
| adversarial-reviewer | opus | xhigh | Read, Glob, Grep | Independent defect hunting |
| pr-reviewer | opus | xhigh | Read, Glob, Grep | Merge gate |

## Design
- Autonomy by default; the agent asks only on ambiguous product behavior, scope growth, destructive/external actions, or consequential architecture.
- Review is independent: reviewers never author the change and are given the diff and CI results.
- Hooks are mechanical and fast; they never change permissions. The `.env` guard covers file tools plus `permissions.deny`; Bash commands are not covered. The reviewers and researcher are limited to Read, Glob and Grep; `security-auditor` and `wasm-specialist` keep Bash to run `cargo` and are read-only by prompt only.
- Adapts to your repo layout; the `core`/`platform`/`ui` split is a guideline only.

## Customize
Edit `CLAUDE.md` for policy, add agents/skills under `.claude/`, and tweak hooks in `.claude/settings.json`. Personal overrides go in `.claude/settings.local.json` (gitignored).

## Unattended and overnight runs
- Run headless with a budget, for example `claude -p "<task>" --max-turns 50 --max-budget-usd 10`.
- Protect `main` with branch protection and required CI so a person (or the `land-pr` skill you explicitly invoke) controls merges.
- Opt in to stricter stop checks with `OPEN_FACTORY_STOP_CHECKS="clippy test"` in `.claude/settings.local.json` `env`.
- Deterministic rules live in hooks and `permissions.deny`; judgment lives in `CLAUDE.md`, `.claude/rules/` and skills. Delete a hook that only enforces a preference.
