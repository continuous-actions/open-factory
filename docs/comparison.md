# Comparison with other tools

Facts checked 2026-12-05 against each project's own README. These tools evolve quickly, so verify before deciding. They are not all competitors: several solve a different problem.

| Tool | What it is | Install | Overlap with Open Factory |
|---|---|---|---|
| **Open Factory** | Tool-neutral kit (`AGENTS.md`, Agent Skills, adapters for Claude Code, Codex, Cursor, Gemini CLI, Copilot): autonomous Rust/WASM workflow, independent reviewers, guard hooks (verified on Claude Code), manual self-merge | `./install.sh --tool auto` (`jq` for Claude Code) | n/a |
| [BMAD-METHOD](https://github.com/bmad-code-org/BMAD-METHOD) | AI-driven agile framework: specialist agents for analysis, product, UX, architecture, dev; modules for testing and unattended epic builds; many AI tools supported | `npx bmad-method` (Node 22+, uv, Git) | Larger methodology and process; covers product planning, not tied to a language |
| [GitHub Spec Kit](https://github.com/github/spec-kit) | Spec-driven development toolkit: constitution, specify, plan, tasks, implement; extensions and presets | `uv tool install specify-cli` (Python 3.11+) | Spec-first workflow across many agents; no review or guard hooks as its core |
| [claude-code-action](https://github.com/anthropics/claude-code-action) | Official GitHub Action that runs Claude Code on PRs and issues (`@claude`, reviews, fixes) | `/install-github-app` or manual workflow | Complementary: a trigger and runtime in GitHub, not a workflow or policy kit. You can run Open Factory's `.claude/` config inside it |
| [Ruflo (formerly Claude Flow)](https://github.com/ruvnet/claude-flow) | Meta-harness: ~100 agents, swarm coordination, vector memory, MCP server, multi-provider routing | `npx ruflo@latest init` | Much broader and heavier orchestration layer; Open Factory deliberately has a handful of agents and no runtime |
| [OpenHands](https://github.com/OpenHands/OpenHands) | Self-hosted control center for coding agents, sandboxes, automations, runs several agents including Claude Code | npm or Docker | A different layer: runs and manages agents. Not a repo-resident policy kit |

## When to pick Open Factory
- You have a Rust (or Rust plus WASM) workspace and want working defaults today.
- You want a small, readable kit that you can audit in ten minutes, with no runtime or daemon (`jq` for the Claude Code hooks, plus `cargo` and `git`; `gh` is optional).
- You want independent review and a cautious self-merge path built in.
- You use Claude Code, Codex, Cursor, Gemini CLI or Copilot, or a mix across a team.

## When to pick something else
- You need product discovery, PRDs and UX roles, or spec documents as first-class artifacts: look at BMAD-METHOD or Spec Kit.
- You need runtime multi-provider model routing or a hosted control plane: look at OpenHands or Ruflo.
- You only want PR-comment automation: use claude-code-action. Combining it with Open Factory is reasonable.

## Honest limits of Open Factory
- Rust and WASM focus. Other languages need edits (see [Customizing](customizing.md)).
- Hook guards are verified for Claude Code only. Codex, Cursor and Gemini CLI have hook configs and Copilot a secret guard, but none has been seen firing in a live session.
- Guards cover Claude's file tools; Bash is only partly covered on Claude Code (scripts and `grep -r` can read `.env`) and shell tools are not guarded at all on Codex, Gemini CLI and Copilot. Use a sandbox for untrusted runs.
- Two audit agents keep Bash and are read-only by prompt only.
