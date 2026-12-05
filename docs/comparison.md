# Comparison with other tools

Facts checked 2026-12-05 against each project's own README or docs. These tools evolve quickly, so verify before deciding. They are not all competitors: several solve a different problem.

| Tool | What it is | Install | Overlap with Open Factory |
|---|---|---|---|
| **Open Factory** | Tool-neutral kit (`AGENTS.md`, Agent Skills, adapters for Claude Code, Codex, Cursor, Gemini CLI, Copilot): autonomous Rust/WASM workflow, independent reviewers, guard hooks (verified on Claude Code), manual self-merge | `./install.sh --tool auto` (needs `jq`) | n/a |
| [BMAD-METHOD](https://github.com/bmad-code-org/BMAD-METHOD) | AI-driven agile framework (v7 is current; v6.12 is frozen): specialist agents for analysis, product, UX, architecture, dev; an optional BMad Loop module drives unattended epic builds, reviews and commits; many AI tools supported | `npx bmad-method` (Node 22+ with npm, uv, Git) | Larger methodology and process; covers product planning, not tied to a language |
| [GitHub Spec Kit](https://github.com/github/spec-kit) | Spec-driven development toolkit: constitution, specify, plan, tasks, implement, converge; extensions, presets and workflows | `uv tool install specify-cli` (Python 3.11+) | Spec-first workflow across many agents; no review or guard hooks as its core |
| [claude-code-action](https://github.com/anthropics/claude-code-action) | Official GitHub Action that runs Claude Code on PRs and issues (`@claude`, reviews, fixes) | `/install-github-app` or manual workflow | Complementary: a trigger and runtime in GitHub, not a workflow or policy kit. In principle it can run with Open Factory's `.claude/` config committed (untested) |
| [Ruflo (formerly Claude Flow)](https://github.com/ruvnet/claude-flow) | Meta-harness: ~100 agents, swarm coordination, vector memory, MCP server, multi-provider routing | `npx ruflo@latest init` | Much broader and heavier orchestration layer; Open Factory deliberately has a handful of agents and no runtime |
| [Agent Canvas (formerly OpenHands)](https://github.com/OpenHands/OpenHands) | Self-hosted control center for coding agents and automations; runs the OpenHands agent by default and can run Claude Code, Codex, Gemini CLI and others | `npm install -g @openhands/agent-canvas` (Node 24+, uv) or Docker | A different layer: runs and manages agents. Not a repo-resident policy kit |
| [Claude Code Review](https://code.claude.com/docs/en/code-review) | Managed PR review on Anthropic infrastructure: several agents read the diff, a verification step filters false positives, findings are posted inline with a check run. It does not approve or block by itself | Owner turns it on (Team or Enterprise plan, GitHub) | Complementary: a hosted second opinion on the PR. Open Factory's reviewers run inside your session before the PR; it does not replace either |
| [Cline Kanban](https://github.com/cline/kanban) | Local web app that runs CLI agents in parallel, each card in its own git worktree, with diff review and optional auto-commit or auto-PR. Research preview | `npx kanban` in a git repo | A task runner and board. It does not set the policy the agents follow; Open Factory's `AGENTS.md` can be that policy |

## When to pick Open Factory
- You have a Rust (or Rust plus WASM) workspace and want working defaults today.
- You want a small, readable kit that you can read in an afternoon, with no runtime or daemon (`jq` for the hook guards and `factory-check.sh`, plus `cargo` and `git`; `gh` is optional).
- You want independent review and a cautious self-merge path built in.
- You use Claude Code, Codex, Cursor, Gemini CLI or Copilot, or a mix across a team.

## When to pick something else
- You need product discovery, PRDs and UX roles, or spec documents as first-class artifacts: look at BMAD-METHOD or Spec Kit.
- You need runtime multi-provider model routing or a hosted control plane: look at Agent Canvas (self-hosted) or Ruflo.
- You only want PR-comment automation: use claude-code-action. Combining it with Open Factory is reasonable.

## Using Open Factory with other tools
These are suggestions, not tested integrations.
- **BMAD-METHOD or Spec Kit for planning, Open Factory for building.** Let them produce the spec or stories, then (install Open Factory first, or check afterwards that `AGENTS.md` still has the pointer) ask your agent to implement one story or task at a time: "Implement `specs/003/tasks.md` item 2; follow `AGENTS.md`." Keep the planning tool's files; the installer never overwrites an existing `AGENTS.md` and adds a pointer instead.
- **Agent Canvas or Cline Kanban to run agents, Open Factory as their rules.** If the runner launches a supported tool (Claude Code, Codex, Gemini CLI), that tool should pick up the committed `AGENTS.md` and its hook config (untested; the guards are verified on Claude Code only, and Codex needs a one-time `/hooks` trust). Other agents, such as the default OpenHands agent, get no Open Factory guards. Runners that skip permission prompts make the sandbox, not the prompts, your safety net.
- **Claude Code Review or claude-code-action on the PR.** They add a hosted review on top of the one Open Factory already did.

## Honest limits of Open Factory
- Rust and WASM focus. Other languages need edits (see [Customizing](customizing.md)).
- Hook guards are verified for Claude Code only. Codex, Cursor and Gemini CLI have hook configs and Copilot a secret guard, but none has been seen firing in a live session.
- Guards cover Claude's file tools; Bash is only partly covered on Claude Code (scripts and `grep -r` can read `.env`) and shell tools are not guarded at all on Codex, Gemini CLI and Copilot. Use a sandbox for untrusted runs.
- Two audit agents keep Bash and are read-only by prompt only.
