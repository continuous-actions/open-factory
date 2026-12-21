# Customizing

Principle from Anthropic's best practices: write down only what the agent cannot learn from the repo, and enforce with hooks only what can never have exceptions. If you keep adding emphasis to an `AGENTS.md` line and the agent still misses it, move it to a hook. If a hook enforces only a preference, delete it.

## Two places you can customize

- **In your own project (after `install.sh`).** The installer copies the finished files, not the generator. Edit the installed files directly. Where a thing exists once per tool, change every copy for the tools you use.
- **In a fork of the kit.** Edit the sources, run `python3 -I adapters/generate.py`, and re-run `install.sh` on your projects. CI in the kit fails if generated files are stale. Use this if you maintain the factory for a team.

| What | In your project, edit | In a kit fork, edit |
|---|---|---|
| Contract | `AGENTS.md` (not the generated `CLAUDE.md` / `GEMINI.md` imports) | `AGENTS.md` |
| Skills | Claude Code: `.claude/skills/<name>/SKILL.md`. Other tools: `.agents/skills/<name>/SKILL.md`. (A Claude-only install has no `.agents/skills/` folder; install both and edit both copies if you use both.) | `.agents/skills/` |
| Agents | the per-tool file: `.claude/agents/`, `.cursor/agents/`, `.codex/agents/`, `.gemini/agents/`, `.github/agents/` | `agents-src/` |
| Path rules | `.claude/rules/<x>.md`, `.cursor/rules/<x>.mdc` (`globs:`), `.github/instructions/<x>.instructions.md` (`applyTo:`) | `rules-src/` |
| Hooks and deny rules | `.claude/settings.json`, `.claude/hooks/` for Claude Code; `.agents/hooks/` and the tool's hook config for the others | `.claude/`, `.agents/hooks/` and `adapters/hooks/<tool>/`, hand-kept |

## AGENTS.md
Keep it short. Edit the verification commands to match your repo (workspace flags, features, a `just` or `xtask` entry point), add the facts the agent cannot find by reading code (a required env var for integration tests, a deploy process, a decision made in a meeting), and change the "when to ask" policy to match your risk tolerance. On Claude Code, personal preferences go in `CLAUDE.local.md` or `.claude/settings.local.json`, not in the shared file.

## Rules
Add a rule file with `paths:` (or the tool's equivalent) so it loads only when matching files are touched. In a kit fork, write it once in `rules-src/`:
```markdown
---
paths:
  - "crates/db/**"
---
Migrations are append-only. Never edit an applied migration.
```
Rules only reach a tool if its folder gets a copy (see the table above). Codex gets no path rules from the kit and Gemini CLI none either, so keep must-know rules in `AGENTS.md`.

## Agents
In a kit fork, add `agents-src/<name>.md` with this front matter, then regenerate:
- `name` and `description` (say when to use the agent; it decides when the lead delegates)
- `access`: `read-only` (Read, Glob, Grep), `read-execute` (adds Bash, e.g. to run `cargo`) or `full`
- `claude_tools` (optional): extra Claude Code tools appended to the `access` list, tool names only (Claude Code does not scope Bash arguments in `tools`). `claude_bash_guard` (optional) names a script in `.claude/hooks/` wired as the agent's frontmatter PreToolUse hook on Bash. Other tools ignore both and stay on `access`, so say in the agent's prompt what to do without them
- `tier`: `fast`, `balanced` or `deep`
- `effort`: `low`, `medium`, `high`, `xhigh` or `max`
- `max_turns`

Claude Code enforces `access` with a tool list; Gemini CLI and Copilot get a `tools:` list and Cursor gets `readonly: true` (all unverified at runtime). Codex has no per-agent tool list, so read-only roles there rely on the prompt. Mark reviewers and researchers `read-only`; implementers `full`, and tell them which files they own.

## Skills
Add `<name>/SKILL.md` with a `description` that states when it applies. For anything with side effects (merging, deploying, publishing) set `disable-model-invocation: true`, and for Codex add `agents/openai.yaml` with `allow_implicit_invocation: false` (as `land-pr` does). That is honored on Claude Code, so only you can start it; on other tools treat it as a written instruction, not a guarantee.
To stop a load-bearing sentence being edited away, add a rule for it to `.factory/skill-rules.json` and run `python3 -I scripts/factory-skills.py rules` in CI ([Skills lifecycle](skills-lifecycle.md#rule-presence-check)).

## Hooks
Hooks are verified on Claude Code only (the other tools' hook configs are listed in [How it works](how-it-works.md#tool-support)). Edit `.claude/settings.json`. Keep hooks fast and mechanical.
- Silence a single panic finding with `// factory:allow-panic <reason>` on that line.
- Remove the `rust-panic-check` entry if you do not want the policy; the Rust rule file remains advisory.
- Add a hook only for something that must always or never happen, such as "never edit `src/gen/`".

## Permissions
`permissions.deny` is enforced by Claude Code. Add entries for paths or commands that must never run, for example `Bash(rm -rf *)` or `Read(./secrets/**)`. Check the current syntax in the [permissions docs](https://code.claude.com/docs/en/permissions).

## Non-Rust projects
The workflow, agents and `land-pr` are language-neutral. Replace the Rust commands in `AGENTS.md` and the skills, delete `rust-panic-check.sh` and `fmt-check.sh` (and `scripts/factory-check.sh`, which needs the panic scanner), their entries in `.claude/settings.json`, and for the other tools their entries in `.codex/hooks.json`, `.cursor/hooks.json` and `.gemini/settings.json` plus the copies in `.agents/hooks/` (or rewrite them for your toolchain; a missing script blocks every edit and stop) and drop the Rust rules.

## Updating the kit
Pull the kit repo and re-run `install.sh` on your project. The installer never overwrites, so every file that differs from the new kit version is kept (whether or not you edited it) and the kit's version appears as `*.factory-new` for you to diff and merge. Exceptions: contract files get a pointer to `.agents/open-factory.md` instead, and `.claude/settings.json` is merged (backup `.factory-backup`).
