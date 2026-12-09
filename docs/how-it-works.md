# How it works

## The flow at a glance

![How a request flows from you to the lead agent, builders, checks and reviewers and back](../assets/diagrams/crew.png)

<sub>Source: [`assets/diagrams/crew.mmd`](../assets/diagrams/crew.mmd)</sub>

In plain words: the lead plans and delegates, the helpers do the work, automatic checks keep things tidy, and reviewers who did not write the code look for mistakes before you see anything.

Open Factory splits instructions into the two kinds agent tools support:

- Non-deterministic, where the model decides: `AGENTS.md`, rules, skills, agent prompts.
- Deterministic, where the tool enforces: hooks and `permissions.deny`. These are enforced on Claude Code. Codex, Cursor, Gemini CLI and Copilot get hook configs that run the same guards (unverified in live sessions) and no deny rules.

Almost everything is the first kind. Only rules with no exceptions are enforced mechanically.

## Source and generated files
In the kit repo (or your fork), edit the sources and run `python3 -I adapters/generate.py`; CI there fails if generated files are stale. The installer copies the generated outputs into your project, not the generator or `agents-src/`, so in an installed project you edit the output files directly (see [Customizing](customizing.md)).

| Edit | Generated |
|---|---|
| `AGENTS.md` | `CLAUDE.md` and `GEMINI.md` (one-line `@AGENTS.md` imports) |
| `.agents/skills/<name>/SKILL.md` | `.claude/skills/` |
| `agents-src/*.md` | per-tool agent files (`.claude/agents`, `.cursor/agents`, `.codex/agents`, `.gemini/agents`, `.github/agents`) |
| `rules-src/*.md` | `.claude/rules`, `.cursor/rules`, `.github/instructions` |
| `.agents/skills/` and `AGENTS.md` | `dist/plugin/skills/`: the Claude Code plugin's skills, with agent and skill names namespaced (`open-factory:pr-reviewer`), plus a `contract` skill that carries `AGENTS.md` |

The plugin route: a Claude Code plugin namespaces every skill and subagent under the plugin name, and a plugin cannot ship `CLAUDE.md` (Claude Code does not load it). So `.claude-plugin/plugin.json` points at the generated `dist/plugin/skills/`, whose skills name agents and other skills with the `open-factory:` prefix, and the `open-factory:contract` skill (model-invocable, described as the thing to load for any engineering task) carries the `AGENTS.md` contract. The installer route keeps bare names. `bash tests/run.sh` fails when these copies are stale, and `validate-kit.py` fails on a bare name in a plugin skill. The plugin does not ship `scripts/factory-check.sh`, the path-scoped rules or the `.env` deny rules.

Hand-kept (not generated): `.claude/settings.json`, `.claude/hooks/`, `.claude-plugin/`, `hooks/hooks.json`, `adapters/hooks/<tool>/` (per-tool hook configs) and `.agents/hooks/factory-guard.sh` (the shared wrapper).

## Tool support
| Tool | Instructions | Skills | Agents | Path rules | Hook guards |
|---|---|---|---|---|---|
| Claude Code | yes | yes | yes | yes | enforced (hooks and deny rules) |
| Codex | yes | yes | yes | none from the kit (Codex supports nested `AGENTS.md`) | hooks: secret, panic, fmt (unverified live; trust once with `/hooks`) |
| Cursor | yes | yes | yes | yes | hooks (unverified live) |
| Gemini CLI | yes | yes | yes | no | hooks: secret, panic, fmt (unverified live) |
| Copilot | yes | yes | yes | yes | secret guard only (unverified live) |

The hook, deny-rule and read-only-tool sections below describe Claude Code. The other tools get the same guard scripts (secret, panic, fmt and stack checks) through a wrapper (`.agents/hooks/factory-guard.sh`) and a per-tool config (`.codex/hooks.json`, `.cursor/hooks.json`, `.gemini/settings.json`, `.github/hooks/open-factory.json`); Copilot gets only the secret guard, and Cursor's panic check cannot block (it sends its finding as extra context). These have been checked against docs, binaries and a smoke test but have never fired inside a live session, and Codex reads files through shell commands that no hook sees. A rule with no hook is written instructions only. Read-only agent roles are limited by tool lists on Claude Code and, per the docs but unverified at runtime, on Gemini CLI and Copilot. On Codex (subagents inherit the parent sandbox) they rely on the prompt; Cursor agents get `readonly: true` for read-only roles (docs only). Cursor subagents and some skill locations are unverified at runtime, and Gemini CLI may be superseded by Antigravity CLI.

## AGENTS.md
The short contract (Claude Code and Gemini CLI import it from `CLAUDE.md` and `GEMINI.md`): when to stop and ask, the workflow, the verification commands, the default architecture, and a few gotchas. The agent acts as principal engineer and asks only when product behavior is materially ambiguous, scope would grow, an action is destructive or external, a permission is missing, or a public-API, architecture or persistent-data choice is not reversible. Otherwise it picks a reversible default and records the assumption.

## Workflow (skills)
| Skill | Purpose |
|---|---|
| `understand-plan` | Read-only orientation of repo docs, manifests and CI; delegate broad exploration; acceptance criteria, edge cases and error states, a pseudocode plan with file ownership |
| `implement-verify` | Implement (test-first where behavior is clear), parallelize only independent units, run fmt, clippy and tests (and the wasm check only if the repo targets WASM); report anything not run as UNVERIFIED |
| `audit-deliver` | Spawn independent read-only reviewers, validate findings, fix real ones, write the report |
| `debug-incident` | Diagnose from a stack trace, log or screenshot: reproduce, fix the root cause, add a regression test |
| `learn` | After a correction, review finding or non-obvious failure: decide whether it becomes a project lesson (candidate in `.factory/memory/`, a human activates it). See [Project memory](memory.md) |
| `address-review` | Triage and fix review comments on your own PR, push and reply. **Manual only** (`disable-model-invocation: true` on Claude Code, `allow_implicit_invocation: false` on Codex); on Cursor, Gemini CLI and Copilot this is a written instruction, not enforced |
| `land-pr` | Merge your own PR after green CI and a `pr-reviewer` approval. **Off by default; opt in** with `Self-merge: on` in the root `AGENTS.md` on the default branch or by invoking it on a named PR; it still hands the PR to you if it touches the skill, `pr-reviewer` or its guard hook, `.claude/`, `.agents/`, `.codex/`, `.cursor/`, `.gemini/`, `.github/hooks/`, `hooks/`, or root `AGENTS.md`/`CLAUDE.md`. **Manual only** (`disable-model-invocation: true` on Claude Code, `allow_implicit_invocation: false` on Codex); on Cursor, Gemini CLI and Copilot this is a written instruction, not enforced |

For small tasks the agent collapses the steps.

## Agents
| Agent | Tools | Role |
|---|---|---|
| `dependency-scout` | Read, Glob, Grep | Cheap fact lookups: crates and versions, where something is defined |
| `architecture-researcher` | Read, Glob, Grep | Map crates, abstractions, CI; options and trade-offs |
| `rust-specialist` | inherited | Implement assigned files only |
| `test-engineer` | inherited | Write tests for assigned test files only |
| `wasm-specialist` | Read, Glob, Grep, Bash | Audit WASM and cross-platform issues; runs `cargo check` for the wasm target |
| `security-auditor` | Read, Glob, Grep, Bash | Input handling, secrets, paths, `unsafe`, dependency risk |
| `adversarial-reviewer` | Read, Glob, Grep | Try to break the change; did not author it |
| `pr-reviewer` | Read, Glob, Grep, plus Bash limited to `gh pr view`, `gh pr diff`, `gh pr checks` (installer install on Claude Code only; the plugin copy has no Bash) | Merge gate; checks CI and head SHA itself; first line is `VERDICT: APPROVE` or `VERDICT: REQUEST_CHANGES` |

Pure reviewers cannot run commands or edit anything because their tool list excludes it; `pr-reviewer` is the one exception, with an allow-list of three read-only `gh` commands (the scoped form is UNVERIFIED at runtime; if Claude Code does not run the hook, the agent's shell is unrestricted, so do not rely on it as a security boundary. A plugin install cannot carry the hook at all, so its `pr-reviewer` has no shell and reports CI as UNVERIFIED). `security-auditor` and `wasm-specialist` keep Bash to run `cargo`, so they are read-only by instruction only, not enforced. Subagent output is treated as unverified until the orchestrator checks it.

## Hooks
Registered in `.claude/settings.json`; scripts live in `.claude/hooks/` (other tools get copies in `.agents/hooks/`, see above). They never change permissions.

| Hook | Event | Behavior |
|---|---|---|
| `secret-guard.sh` | PreToolUse on Read, Edit, Write, MultiEdit, NotebookEdit, Grep, Bash | Blocks `.env`/`.envrc` paths (the hook allows `*.example`, `*.sample`, `*.template`; the deny rules name the real secret files so `.env.example` stays readable) and blocks private keys and credential stores (`~/.ssh`, `~/.aws/credentials`, `~/.kube/config`, `~/.docker/config.json`, gcloud application-default credentials and token databases, `~/.gradle/gradle.properties`, the user-level `~/.npmrc`, `.pypirc`, `/proc/*/environ`, and the whole `~/.aws`, `~/.kube`, `~/.docker` and `~/.config/gcloud` directories, also as a Grep path or a Grep path plus glob such as `~` with `**/.npmrc`; paths are normalised for `//`, `/./` and `..`, and in Bash `"$HOME"`/`${HOME}` count as `~`), blocks Bash commands that print the whole environment (`env`, `printenv`, `export -p`, `declare -x`, bare `declare`/`typeset`/`set`, `npm run env`) or a secret-named variable (`printenv GITHUB_TOKEN`) or a credential (`gh auth token`, `gcloud auth print-access-token`, `kubectl config view --raw`), blocks `git push` that rewrites or deletes remote history (`--force`, `-f` or any short cluster with `f` or `d`, `--force-with-lease`, `--mirror`, `--prune`, `--delete`, `+ref`, `:ref`, also after `git -C dir`), and blocks writes whose content looks like a secret (AWS keys, private keys, GitHub and Slack tokens, `sk-` style keys). Bash checks are best-effort by command words. Fails closed without `jq` |
| `rust-panic-check.sh` | PostToolUse on Edit, Write, MultiEdit | After an edit to a non-test `.rs` file, flags `unwrap()`, `expect(`, `panic!(`, `todo!(`, `unimplemented!(`. It runs after the edit lands and feeds the finding back to Claude to fix. It skips tests, benches and examples, and ignores `#[cfg(test)]` module bodies, comments and string literals; production code after a test module is still scanned. Comment lines are ignored, and a line with `// factory:allow-panic <reason>` is allowed. Only lines changed since `HEAD` are flagged, so old code never blocks (`OPEN_FACTORY_FULL_SCAN=1` scans the whole file; `OPEN_FACTORY_DIFF_BASE=<commit>` diffs against that commit instead of `HEAD`) |
| `fmt-check.sh` | Stop | If Rust files changed, blocks the stop while `cargo fmt --all -- --check` reports a formatting difference on a line you changed (old unformatted code elsewhere is ignored; `OPEN_FACTORY_FULL_SCAN=1` checks whole changed files) and sends the failure to Claude. It then runs `cargo test` scoped to the crates whose files changed and the workspace crates that depend on them (300 s cap by `OPEN_FACTORY_STOP_TIMEOUT`; a timeout blocks once with guidance to scope down or raise the cap, and the retry is let through) and blocks on failure; the retry stop re-runs the tests, and after 3 blocks it lets the agent stop. Clippy is opt in. `OPEN_FACTORY_STOP_CHECKS` is a space separated list shared with `stack-check.sh`; unset it means `test stack`. Set it to `none` (or empty) to turn the test run and the stack check off, or to `test stack clippy` to add clippy (a list without `test` drops the tests, one without `stack` drops the stack check). It passes silently if `cargo` or `git` is missing or `Cargo.toml` is not at the project root, and warns if `jq` is missing. CI is still the real gate |
| `stack-check.sh` | Stop | Fast feedback for non-Rust code. If files changed on the branch (the working tree against the merge-base with the default branch, so committed work counts; plus untracked files) include TypeScript/JavaScript, Python, Go or Java/Kotlin source or manifests for a stack that `scripts/factory-stack.sh` detects, it runs `factory-stack.sh --run --quick --no-rust` (lint, typecheck, format checks only: no tests, no installs). It blocks only when the failure output names a file you changed (an old error elsewhere or a missing tool is reported and does not block, unless its diagnostic lines differ from the last such failure or follow a clean pass: new lines block and are shown), sending the `FAIL:` lines and the last 20 lines of output. It runs the copy of `factory-stack.sh` from the merge-base with the default branch (`origin/HEAD`, `origin/main` or `origin/master`; with no origin, a local branch named `main` or `master` that is not the current branch), never the working copy, and passes that base's `.factory/stack.conf` with `--config`, so a working-tree or branch-committed `stack.conf` is never read. With no origin the base is a local branch an agent could move (`git branch -f main HEAD`), so with a local `main`/`master` base, and when working directly on a local-only `main`/`master` (the copy committed at `HEAD` runs, against uncommitted changes only; a stop after committing stack source is reported, not silent), it says in a `systemMessage`, once per project, that this is weaker tamper protection. With a local `main`/`master` base on another branch it passes an empty `--config` (custom `stack.conf` rows ignored, built-in detection only); on a local-only `main`/`master` the HEAD commit's `.factory/stack.conf` is used. A passing run is silent. For strong protection add an origin, or deny writes to `.git/refs` and `.factory` in the sandbox (`denyWrite`). It refuses only when the repository has no commit. Refusals, timeouts and unrelated failures reach the user as a `systemMessage`. A run longer than `OPEN_FACTORY_STOP_TIMEOUT` (300 s) is killed by a bash watchdog (no GNU `timeout` needed) and reported, never blocks. Same retry bound as `fmt-check.sh`. Drop `stack` from `OPEN_FACTORY_STOP_CHECKS` to turn it off. Details: [stacks.md](stacks.md#end-of-turn-feedback-hooks). Codex (Stop), Gemini CLI (AfterAgent) and Cursor (stop) run it through `factory-guard.sh <tool> stack` |

A blocking hook exits with code 2 and its message goes back to Claude, which fixes the cause.

## Deny rules
`permissions.deny` blocks Read and Edit of `.env`, `.envrc` and the usual `.env.local`/`.env.production`-style names (not `.env.example`). Together with the hook this covers Claude's file tools. **Bash is only partly covered**: Claude Code recognizes simple file commands like `cat` and applies the deny rules, but scripts, subprocesses that open files themselves and commands like `grep -r` that read without naming the file are not covered, and the hook only checks Bash commands by their words (`cat .env`, `> .env`, `source .env`, `~/.ssh/id_rsa`), so variables and globs can still get around it. If that matters, add Bash deny rules or run in a sandbox (see [Running unattended](unattended.md)).

## Rules
The rule sources are `rules-src/rust.md` and `rules-src/wasm-core.md`. They are generated into `.claude/rules/`, `.cursor/rules/` and `.github/instructions/`, where they load only when the agent touches matching files (`**/*.rs`, and `crates/core` or `core/src`). They hold the Rust conventions (no production panics, safe Rust, injected clocks, path validation) and the rule that the core crate must build for native and `wasm32-unknown-unknown`.

## Default architecture
`crates/core` (platform-independent logic), `crates/platform` (OS, filesystem, browser adapters behind `cfg`), and a UI or app crate with no business logic. This is a guideline: on an established repo the factory adapts to your layout and does not restructure it.

## Tool-neutral gate
Hooks are fast feedback inside one agent tool. The gate that works with any tool, in CI and in git, is `scripts/factory-check.sh`, a stack-aware gate: for each stack `scripts/factory-stack.sh` detects it runs that stack's checks, and for Rust it runs the same production-panic scan as the hooks (its lines print only when Rust files are in scope), `cargo fmt --check` and `cargo clippy -D warnings`. After a failure it prints one plain-English line saying what to do next. Run it with `--all` (default, every line), `--staged`, or `--changed [BASE]` (only lines changed since the merge-base with BASE, default `origin/main`, `main` or `master`: for a repo that still has old `unwrap()` calls), add `--quick` to skip clippy and `--max-allow N` to cap `// factory:allow-panic <reason>` markers (a marker without a reason does not exempt its line; the count includes every marker line). `scripts/factory-check.sh --install-hook` writes a git pre-commit hook that runs `--staged --quick` and never overwrites an existing hook. For clippy to be the real gate, put `[workspace.lints.clippy]` with `unwrap_used`, `expect_used` and `panic` set to `deny` in your workspace `Cargo.toml`, as `examples/task-board` does, with `[lints] workspace = true` in each member crate. `--changed` and `--staged` scope only the panic scan; fmt and clippy cover the whole workspace, so in a repo with old `unwrap()` calls use `--quick` and hold off on the clippy `deny` lints until the old code is clean. In CI, `--changed` needs history back to the base (`fetch-depth: 0`); on pushes to main use `--changed HEAD^`. It needs `jq`, and `--staged` reads working-tree files. In CI, `--all` (the default) scans every line, so it fails on old `unwrap()` calls; for a repo that still has some, use `--changed` instead.

## Failing closed
A guard that cannot run must not silently allow the action. The `secret-guard.sh` registration sets `"onFailure": "block"` (Claude Code v2.1.295 or later; older versions ignore the field). Codex and Gemini CLI only block on exit code 2, so their secret hooks end in `|| exit 2`, which turns a missing wrapper or a non-zero exit into a block (a timeout is handled by the tool and may still fail open); Cursor uses `failClosed: true`; Copilot already denies a `preToolUse` hook that exits non-zero. `Stop` hooks cannot fail closed (Claude Code ignores `onFailure` there) and the panic check after an edit is feedback, not a gate. `rust-panic-check.sh` exempts `examples/` only when it is a crate's own examples directory (the nearest `Cargo.toml` above the file has a `[package]` and the file lies under that crate's `examples/`), so a repo-root `examples/` folder of whole projects is checked. If a missing guard script ever blocks every tool call (for example after checking out a branch that predates the kit), restore it from a terminal with `git checkout <kit-branch> -- .claude/hooks`, or set `disableAllHooks` in `.claude/settings.local.json` while you repair it.
