# Adapters

Open Factory is tool-neutral. Edit the sources, then run `python3 -I adapters/generate.py`; CI fails if generated files are stale.

| Source (edit) | Generated (do not edit) |
|---|---|
| `AGENTS.md` (canonical policy, the agents.md standard) | `CLAUDE.md` (`@AGENTS.md`), `dist/gemini/GEMINI.md` (`@AGENTS.md`) |
| `.agents/skills/<name>/SKILL.md` (agentskills.io format) | `.claude/skills/` |
| `agents-src/*.md` (`access`, `tier`, `effort`, `max_turns`) | `.claude/agents/*.md`, `dist/codex/.codex/agents/*.toml`, `dist/gemini/.gemini/agents/*.md`, `dist/cursor/.cursor/agents/*.md`, `dist/copilot/.github/agents/*.agent.md` |
| `rules-src/*.md` (`paths:` globs) | `.claude/rules/`, `dist/cursor/.cursor/rules/*.mdc`, `dist/copilot/.github/instructions/*.instructions.md` |

Hand-kept Claude Code pieces: `.claude/settings.json`, `.claude/hooks/`, `.claude-plugin/`.

## What each tool reads (from official docs, Dec 2026)
Codex, Cursor and Copilot read `AGENTS.md` natively. Claude Code reads `CLAUDE.md`, which imports `@AGENTS.md`. Gemini CLI reads `GEMINI.md`, which imports `@AGENTS.md`. Codex, Cursor, Gemini and Copilot read skills from `.agents/skills/`; Claude Code reads `.claude/skills/`.

## Enforcement matrix
| Tool | Instructions | Skills | Agents | Path rules | Hook guards |
|---|---|---|---|---|---|
| Claude Code | yes | yes | yes (model/effort/tools) | yes | enforced (hooks + deny rules) |
| Codex | yes | yes | yes (reasoning effort; no per-agent sandbox and only coarse feature toggles, so read-only is prompt-only) | nested AGENTS.md only | not yet (advisory) |
| Cursor | yes | yes | yes (`.cursor/agents`, `readonly` for read-only roles; docs only) | yes (.mdc) | not yet (advisory) |
| Gemini CLI | yes (via GEMINI.md) | yes | yes (`tools:` list emitted) | no | not yet (advisory) |
| Copilot | yes | yes | yes (`tools:` aliases emitted) | yes (instructions) | not yet (advisory) |

Read-only agent roles are limited by tool lists on Claude Code, and (from docs, unverified at runtime) on Gemini CLI and Copilot, whose agents get a `tools:` list (Gemini: `read_file`, `list_directory`, `glob`, `grep_search`, plus `run_shell_command` for read-execute; Copilot: `read`, `search`, plus `execute`). Codex subagents inherit the parent sandbox and have no per-agent tool list, so Codex read-only roles rely on a prompt note. Cursor subagents (`.cursor/agents`, `readonly: true` on read-only roles) and the skills locations for Cursor, Gemini and Copilot come from docs reads and are unverified at runtime. Hook schemas for the other tools differ (event names, payloads) and are not claimed until an adapter is verified. Gemini CLI may be superseded by Antigravity CLI; re-verify before relying on it.

## Verified at runtime (`tests/smoke/run.sh`, CI job `tool-smoke`, Dec 2026)
Install with `--tool all`, then inspect with no login or key (Claude Code validates the kit source, not the install):
| Tool (pinned) | Evidence |
|---|---|
| Codex 0.174.0 | `codex debug prompt-input` contains the AGENTS.md text and all skills; agent TOML parsed against the fields Codex requires (`developer_instructions`, not blank) |
| Gemini CLI 0.72.0 | `gemini skills list` finds all skills under `.agents/skills`; the CLI's own `loadAgentsFromDirectory` loads all agents with its strict schema (unknown keys are rejected) |
| Claude Code 2.1.337 | `claude plugin validate` accepts manifest, skills, agents and hooks |
| Cursor, Copilot | No offline CLI. Checked against documented schemas only: Cursor reads `.cursor/agents/*.md` (`name`, `description`, `model`, `readonly`) and `.agents/skills`; Copilot reads `.github/agents/*.agent.md` (`description` required, `tools`) and skills in `.github/skills`, `.claude/skills` and `.agents/skills`. UNVERIFIED at runtime |

Codex agent roles are not listed by any offline command; their loading is confirmed from the binary's parser messages and the documented format, not a live spawn.
