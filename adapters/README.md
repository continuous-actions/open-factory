# Adapters

Open Factory is tool-neutral. Edit the sources, then run `python3 -I adapters/generate.py`; CI fails if generated files are stale.

| Source (edit) | Generated (do not edit) |
|---|---|
| `AGENTS.md` (canonical policy, the agents.md standard) | `CLAUDE.md` (`@AGENTS.md`), `dist/gemini/GEMINI.md` (`@AGENTS.md`) |
| `.agents/skills/<name>/SKILL.md` (agentskills.io format) | `.claude/skills/` |
| `agents-src/*.md` (`access`, `tier`, `effort`, `max_turns`) | `.claude/agents/*.md`, `dist/codex/.codex/agents/*.toml`, `dist/gemini/.gemini/agents/*.md`, `dist/copilot/.github/agents/*.agent.md` |
| `rules-src/*.md` (`paths:` globs) | `.claude/rules/`, `dist/cursor/.cursor/rules/*.mdc`, `dist/copilot/.github/instructions/*.instructions.md` |

Hand-kept pieces (not generated): `.claude/settings.json`, `.claude/hooks/`, `.claude-plugin/`, `adapters/hooks/<tool>/` (per-tool hook configs, installed by `install.sh`) and `.agents/hooks/factory-guard.sh` (shared wrapper).

## Hook guards for other tools
`.agents/hooks/factory-guard.sh <codex|cursor|gemini|copilot> <secret|panic|fmt>` normalizes each tool's payload and block protocol, then runs the same scripts Claude Code uses (`.claude/hooks/secret-guard.sh`, `rust-panic-check.sh`, `fmt-check.sh`). The installer copies those scripts next to the wrapper in `.agents/hooks/` and each tool's config from `adapters/hooks/<tool>/`. Tests: `bash tests/hooks/run.sh` (wrapper section).

| Tool | Config | secret (before read/edit) | panic (after edit) | fmt (end of turn) | Block protocol |
|---|---|---|---|---|---|
| Codex | `.codex/hooks.json` | PreToolUse on `apply_patch`, `Edit`, `Write` | PostToolUse, same tools | Stop | exit 2 + stderr |
| Gemini CLI | `.gemini/settings.json` | BeforeTool `write_file`, `replace`, `read_file`, `read_many_files` | AfterTool `write_file`, `replace` | AfterAgent | exit 2 + stderr |
| Cursor | `.cursor/hooks.json` | `preToolUse` and `beforeReadFile`, `failClosed` | `postToolUse` (cannot block; finding sent as `additional_context`) | `stop` (`followup_message`) | JSON `permission: deny` + exit 2 |
| Copilot | `.github/hooks/open-factory.json` | `preToolUse` only | no | no | JSON `permissionDecision: deny` + exit 2 |

Limits, from the official docs: Codex says hooks are not a complete enforcement boundary and non-managed hooks must be trusted once with `/hooks`; Codex reads files through shell commands, so reads and Bash are not guarded (same as Claude Code, where Bash is not covered by the hook). Gemini CLI project hooks are fingerprinted and warn on first run; Gemini CLI may be superseded by Antigravity CLI. Cursor's preToolUse tool names and `tool_input` fields for edits, and Copilot's tool names, are not fully specified in the docs; the wrapper accepts `file_path`, `path`, `target_file` and several content field names, and these paths are UNVERIFIED against a live Cursor or Copilot. All four tools' payloads and exit-code behaviour come from their docs only; none of the four tools was run here. Windows needs bash (Git Bash) on PATH, and `install.ps1` does not install these yet.

## What each tool reads (from official docs, Dec 2026)
Codex, Cursor and Copilot read `AGENTS.md` natively. Claude Code reads `CLAUDE.md`, which imports `@AGENTS.md`. Gemini CLI reads `GEMINI.md`, which imports `@AGENTS.md`. Codex, Cursor, Gemini and Copilot read skills from `.agents/skills/`; Claude Code reads `.claude/skills/`.

## Enforcement matrix
| Tool | Instructions | Skills | Agents | Path rules | Hook guards |
|---|---|---|---|---|---|
| Claude Code | yes | yes | yes (model/effort/tools) | yes | enforced (hooks + deny rules) |
| Codex | yes | yes | yes (reasoning effort; adapter emits no tool limits) | nested AGENTS.md only | enforced via hooks (secret, panic, fmt), UNVERIFIED at runtime; trust once with /hooks |
| Cursor | yes | yes | no | yes (.mdc) | enforced via hooks, UNVERIFIED at runtime |
| Gemini CLI | yes (via GEMINI.md) | yes | yes (adapter emits no tool limits) | no | enforced via hooks (secret, panic, fmt), UNVERIFIED at runtime |
| Copilot | yes | yes | yes (adapter emits no tool limits) | yes (instructions) | secret guard only, UNVERIFIED at runtime |

Read-only agent roles are enforced by tool lists only on Claude Code; for the other tools the adapter does not yet emit tool or sandbox limits (their formats support some), so they rely on the prompt. Cursor subagent support and the skills locations for Cursor, Gemini and Copilot come from docs reads and are unverified at runtime. Gemini CLI may be superseded by Antigravity CLI; re-verify before relying on it.
