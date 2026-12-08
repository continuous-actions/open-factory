# Adapters

Open Factory is tool-neutral. Edit the sources, then run `python3 -I adapters/generate.py`; CI fails if generated files are stale.

| Source (edit) | Generated (do not edit) |
|---|---|
| `AGENTS.md` (canonical policy, the agents.md standard) | `CLAUDE.md` (`@AGENTS.md`), `dist/gemini/GEMINI.md` (`@AGENTS.md`) |
| `.agents/skills/<name>/SKILL.md` (agentskills.io format) | `.claude/skills/` |
| `agents-src/*.md` (`access`, `tier`, `effort`, `max_turns`) | `.claude/agents/*.md`, `dist/codex/.codex/agents/*.toml`, `dist/gemini/.gemini/agents/*.md`, `dist/cursor/.cursor/agents/*.md`, `dist/copilot/.github/agents/*.agent.md` |
| `rules-src/*.md` (`paths:` globs) | `.claude/rules/`, `dist/cursor/.cursor/rules/*.mdc`, `dist/copilot/.github/instructions/*.instructions.md` |

Frontmatter in `agents-src/` and `rules-src/` is read by a small strict stdlib-only parser (the generator runs as `python3 -I`, no PyYAML). It accepts plain, single- and double-quoted scalars with trailing `# comments`, CRLF, `|` and `>` block scalars (`-` chomping; trailing newlines dropped), plain scalars continued on indented lines, and `- item` lists. Anything else (flow `[a, b]`, nested mappings, anchors, multi-line quoted scalars, duplicate keys, tabs, `: ` in an unquoted value, `|+`, indent digits) stops the generator with `file:line: reason` rather than guessing. Tests: `python3 -I tests/generate_test.py`.

Hand-kept pieces (not generated): `.claude/settings.json`, `.claude/hooks/`, `.claude-plugin/`, `adapters/hooks/<tool>/` (per-tool hook configs, installed by `install.sh` and `install.ps1`) and `.agents/hooks/factory-guard.sh` (shared wrapper).

## Hook guards for other tools
`.agents/hooks/factory-guard.sh <codex|cursor|gemini|copilot> <secret|panic|fmt|stack|audit>` normalizes each tool's payload and block protocol, then runs the same scripts Claude Code uses (`.claude/hooks/secret-guard.sh`, `rust-panic-check.sh`, `fmt-check.sh`, `stack-check.sh`). The `stack` kind runs the fast non-Rust checks (`scripts/factory-stack.sh --run --quick`) at end of turn next to `fmt`, on the same events (Codex Stop, Gemini AfterAgent, Cursor stop); it blocks only on exit 2 and only for failures that name a changed file (see [docs/stacks.md](../docs/stacks.md#end-of-turn-feedback-hooks)). The installer copies those scripts next to the wrapper in `.agents/hooks/` and each tool's config from `adapters/hooks/<tool>/`. Tests: `bash tests/hooks/run.sh` (wrapper section).

| Tool | Config | secret (before read/edit) | panic (after edit) | fmt + scoped tests, stack checks (end of turn) | Block protocol |
|---|---|---|---|---|---|
| Codex | `.codex/hooks.json` | PreToolUse on `apply_patch`, `Edit`, `Write`, `Bash` | PostToolUse, same tools | Stop | exit 2 + stderr |
| Gemini CLI | `.gemini/settings.json` | BeforeTool `write_file`, `replace`, `read_file`, `read_many_files`, `run_shell_command`, `grep_search`, `glob` | AfterTool `write_file`, `replace` | AfterAgent | exit 2 + stderr |
| Cursor | `.cursor/hooks.json` | `preToolUse` and `beforeReadFile`, `failClosed` | `postToolUse` (cannot block; finding sent as `additional_context`) | `stop` (`followup_message`) | JSON `permission: deny` + exit 2 |
| Copilot | `.github/hooks/open-factory.json` | `preToolUse` only | no | no | JSON `permissionDecision: deny` + exit 2 |

Shell commands (Codex `Bash`, Gemini `run_shell_command`, Cursor `Shell`, Copilot `bash`) and glob fields (`include`, `glob`, `paths`) are passed to the same best-effort word scan as Claude Code's Bash check, so `cat .env` and `.env*` are blocked, but variables, scripts and unusual globs such as `.en?` can still reach files: use a sandbox for untrusted runs. Search patterns are not scanned (so searching code for `.env` works), except the pattern of Gemini's `glob` tool, which is a file glob; negated (`!`) globs are skipped. Existing `.codex/hooks.json`, `.cursor/hooks.json` and `.gemini/settings.json` are never overwritten: after upgrading, merge the `.factory-new` file to get the new matchers.

Limits, from the official docs: Codex says hooks are not a complete enforcement boundary and non-managed hooks must be trusted once with `/hooks`; Codex reads files through shell commands, which are covered only by the best-effort word scan described above. Gemini CLI project hooks are fingerprinted and warn on first run; Gemini CLI may be superseded by Antigravity CLI. Cursor's preToolUse tool names and `tool_input` fields for edits, and Copilot's tool names, are not fully specified in the docs; the wrapper accepts `file_path`, `path`, `target_file` and several content field names, and these paths are UNVERIFIED against a live Cursor or Copilot. Codex and Gemini payload and event names were checked against the installed binary and bundle (see Hook configs below); Cursor and Copilot come from docs only. The wrapper commands are run by the smoke test, but no hook has fired inside a live session of any of the four tools. Windows needs bash (Git Bash) on PATH, and `install.ps1` does not install these yet.

## What each tool reads (from official docs, Dec 2026)
Codex, Cursor and Copilot read `AGENTS.md` natively. Claude Code reads `CLAUDE.md`, which imports `@AGENTS.md`. Gemini CLI reads `GEMINI.md`, which imports `@AGENTS.md`. Codex, Cursor, Gemini and Copilot read skills from `.agents/skills/`; Claude Code reads `.claude/skills/`.

## Enforcement matrix
| Tool | Instructions | Skills | Agents | Path rules | Hook guards |
|---|---|---|---|---|---|
| Claude Code | yes | yes | yes (model/effort/tools) | yes | enforced (hooks + deny rules) |
| Codex | yes | yes | yes (reasoning effort; no per-agent sandbox and only coarse feature toggles, so read-only is prompt-only and the prompt says so) | nested AGENTS.md only | enforced via hooks (secret, panic, fmt), UNVERIFIED at runtime; trust once with /hooks |
| Cursor | yes | yes | yes (`.cursor/agents`, `readonly` for read-only roles; docs only) | yes (.mdc) | enforced via hooks, UNVERIFIED at runtime |
| Gemini CLI | yes (via GEMINI.md) | yes | yes (`tools:` list emitted) | no | enforced via hooks (secret, panic, fmt), UNVERIFIED at runtime |
| Copilot | yes | yes | yes (`tools:` aliases emitted) | yes (instructions) | secret guard only, UNVERIFIED at runtime |

Read-only agent roles are limited by tool lists on Claude Code, and (from docs, unverified at runtime) on Gemini CLI and Copilot, whose agents get a `tools:` list (Gemini: `read_file`, `list_directory`, `glob`, `grep_search`, plus `run_shell_command` for read-execute; Copilot: `read`, `search`, plus `execute`). Codex subagents inherit the parent sandbox and have no per-agent tool list, so Codex read-only roles rely on a prompt note.

The generator ends each non-Claude agent prompt with a `Tool limits.` paragraph that says what that tool enforces, so no prompt claims a limit the adapter did not emit: Gemini and Copilot read-only roles state their tool list; Codex (all limited roles), Cursor read-only (`readonly` is documented as a write restriction, shell not documented) and every read-execute role (a shell can write files) say the rule is an instruction, not enforced, and that any "cannot run commands or edit files" wording in the role text means that rule. Full-access roles get no note. Claude Code agents are unchanged. Wording lives in `TOOL_NOTE` in `adapters/generate.py`. Cursor subagents (`.cursor/agents`, `readonly: true` on read-only roles) and the skills locations for Cursor, Gemini and Copilot come from docs reads and are unverified at runtime. Gemini CLI may be superseded by Antigravity CLI; re-verify before relying on it.

## Verified at runtime (`tests/smoke/run.sh`, CI job `tool-smoke`, Dec 2026)
Install with `--tool all`, then inspect with no login or key (Claude Code validates the kit source, not the install):
| Tool (pinned) | Evidence |
|---|---|
| Codex 0.174.0 | `codex debug prompt-input` contains the AGENTS.md text and every skill except the manual-only ones (`land-pr`, `address-review`), which must be absent; agent TOML parsed against the fields Codex requires (`developer_instructions`, not blank) |
| Gemini CLI 0.72.0 | `gemini skills list` finds all skills under `.agents/skills`; the CLI's own `loadAgentsFromDirectory` loads all agents (its schema is strict; a bogus key was seen to fail it once by hand, not in CI) |
| Claude Code 2.1.337 | `claude plugin validate` accepts manifest, skills, agents and hooks |
| Cursor, Copilot | No offline CLI. Checked against documented schemas only: Cursor reads `.cursor/agents/*.md` (`name`, `description`, `model`, `readonly`) and `.agents/skills`; Copilot reads `.github/agents/*.agent.md` (`description` required, `tools`) and skills in `.github/skills`, `.claude/skills` and `.agents/skills`. UNVERIFIED at runtime |

Codex agent roles are not listed by any offline command; their loading is confirmed from the binary's parser messages and the documented format, not a live spawn.

### Hook configs (checked Dec 2026)
| Tool | Evidence | Result |
|---|---|---|
| Codex | JSON schemas embedded in the 0.174.0 binary: `PreToolUse`/`PostToolUse`/`Stop` inputs carry `cwd`, `tool_name`, `tool_input`, `stop_hook_active`; PreToolUse output has `permissionDecision` | Config and wrapper match. Not run inside a live Codex session |
| Gemini CLI | 0.72.0 bundle defines `BeforeTool`, `AfterTool`, `AfterAgent`, `GEMINI_PROJECT_DIR`, tools `write_file`, `replace`, `read_file`, `read_many_files`, `stop_hook_active`; hook timeouts are in ms | Matches. `tests/smoke/run.sh` asserts each configured event exists in the bundle |
| Cursor | Official hooks reference (cursor.com/docs/hooks): matcher types `Shell`, `Read`, `Write`, `Grep`, `Delete`, `Task`, `MCP:<name>`; `afterFileEdit` matches `Write`; `beforeReadFile` payload is `file_path` and `content`; stop payload has `loop_count`; outputs `permission`, `user_message`, `agent_message`, `additional_context`, `followup_message` | Output fields match. `Edit` and `StrReplace` in our matcher are not documented names (harmless extras; `Write` is the documented edit tool). `tool_input` keys for `Write` are undocumented, so the guard accepts several spellings. UNVERIFIED at runtime |
| Copilot | Docs only | UNVERIFIED |
The smoke test runs every configured hook command (all events) with a harmless payload and requires exit 0, and runs the secret-guard command of each tool on `.env` and on a normal file (exit 2 and exit 0). No hook has fired inside a live session of any of these tools.
