# Open Factory

A drop-in Claude Code kit that turns Claude into a ~99%-autonomous engineering team for Rust/WASM workspaces. You give direction; it investigates, delegates, implements, verifies, reviews and reports.

## Install (30 seconds)
```
git clone https://github.com/continuous-actions/open-factory
./open-factory/install.sh /path/to/your/rust-project
```
Needs `jq` (the installer checks). Existing files are never overwritten; conflicts land beside them as `*.factory-new`.
Then run `claude` in your project and ask for something.

## What you get
| Path | Purpose |
|---|---|
| `CLAUDE.md` | Short contract: when to ask, workflow, commands, gotchas |
| `.claude/rules/` | Path-scoped Rust and core-crate rules, loaded only when matching files are touched |
| `.claude/agents/` | architecture-researcher, rust-specialist, wasm-specialist, security-auditor, test-engineer, adversarial-reviewer, pr-reviewer (merge gate) |
| `.claude/skills/` | `understand-plan`, `implement-verify`, `audit-deliver`, `land-pr` (self-merge after CI + independent review) |
| `.claude/settings.json` + `hooks/` | Light guards: block `.env`/secret writes, flag production `unwrap`/`panic!` (opt out per line with `// factory:allow-panic`), `cargo fmt --check` on stop |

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
