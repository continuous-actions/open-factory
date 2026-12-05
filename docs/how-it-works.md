# How it works

Open Factory splits instructions into the two kinds Claude Code supports:

- Non-deterministic, where Claude decides: `CLAUDE.md`, rules, skills, agent prompts.
- Deterministic, where Claude Code enforces: hooks and `permissions.deny`.

Almost everything is the first kind. Only rules with no exceptions are enforced mechanically.

## CLAUDE.md
A short contract: when to stop and ask, the workflow, the verification commands, the default architecture, and a few gotchas. The agent acts as principal engineer and asks only when product behavior is materially ambiguous, scope would grow, an action is destructive or external, a permission is missing, or a public-API, architecture or persistent-data choice is not reversible. Otherwise it picks a reversible default and records the assumption.

## Workflow (skills)
| Skill | Purpose |
|---|---|
| `understand-plan` | Read repo docs, manifests and CI; delegate broad exploration; write acceptance criteria and a plan with file ownership |
| `implement-verify` | Implement, parallelize only independent units, run fmt, clippy, tests and the wasm check; report anything not run as UNVERIFIED |
| `audit-deliver` | Spawn independent read-only reviewers, validate findings, fix real ones, write the report |
| `land-pr` | Merge your own PR after green CI and a `pr-reviewer` approval. **Manual only** (`disable-model-invocation: true`): it runs only when you invoke it |

For small tasks Claude collapses the steps.

## Agents
| Agent | Tools | Role |
|---|---|---|
| `architecture-researcher` | Read, Glob, Grep | Map crates, abstractions, CI; options and trade-offs |
| `rust-specialist` | inherited | Implement assigned files only |
| `test-engineer` | inherited | Write tests for assigned test files only |
| `wasm-specialist` | Read, Glob, Grep, Bash | Audit WASM and cross-platform issues; runs `cargo check` for the wasm target |
| `security-auditor` | Read, Glob, Grep, Bash | Input handling, secrets, paths, `unsafe`, dependency risk |
| `adversarial-reviewer` | Read, Glob, Grep | Try to break the change; did not author it |
| `pr-reviewer` | Read, Glob, Grep | Merge gate; first line is `VERDICT: APPROVE` or `VERDICT: REQUEST_CHANGES` |

Pure reviewers cannot run commands or edit anything because their tool list excludes it. `security-auditor` and `wasm-specialist` keep Bash to run `cargo`, so they are read-only by instruction only, not enforced. Subagent output is treated as unverified until the orchestrator checks it.

## Hooks
Registered in `.claude/settings.json`; scripts live in `.claude/hooks/`. They never change permissions.

| Hook | Event | Behavior |
|---|---|---|
| `secret-guard.sh` | PreToolUse on Read, Edit, Write, MultiEdit, NotebookEdit | Blocks `.env`/`.envrc` paths (`*.example`, `*.sample`, `*.template` allowed) and blocks writes whose content looks like a secret (AWS keys, private keys, GitHub and Slack tokens, `sk-` style keys). Fails closed without `jq` |
| `rust-panic-check.sh` | PostToolUse on Edit, Write, MultiEdit | After editing a non-test `.rs` file, rejects `unwrap()`, `expect(`, `panic!(`, `todo!(`, `unimplemented!(`. Skips tests, benches, examples and `#[cfg(test)]` modules. Comment lines are ignored. A line ending with `// factory:allow-panic` is allowed |
| `fmt-check.sh` | Stop | If Rust files changed, requires `cargo fmt --all -- --check` to pass before Claude can finish. Opt in to more with `OPEN_FACTORY_STOP_CHECKS` |

A blocking hook exits with code 2 and its message goes back to Claude, which fixes the cause.

## Deny rules
`permissions.deny` blocks Read, Edit and Write of `.env` and `.env.*`. Together with the hook this covers Claude's file tools. **Bash is not covered**: a shell command such as `cat .env` is outside these rules. If that matters, add Bash deny rules or run in a sandbox (see [Running unattended](unattended.md)).

## Rules
`.claude/rules/rust.md` and `.claude/rules/wasm-core.md` load only when Claude touches matching files (`**/*.rs`, and `crates/core` or `core/src`). They hold the Rust conventions (no production panics, safe Rust, injected clocks, path validation) and the rule that the core crate must build for native and `wasm32-unknown-unknown`.

## Default architecture
`crates/core` (platform-independent logic), `crates/platform` (OS, filesystem, browser adapters behind `cfg`), and a UI or app crate with no business logic. This is a guideline: on an established repo the factory adapts to your layout and does not restructure it.
