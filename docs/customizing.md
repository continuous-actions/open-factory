# Customizing

Principle from Anthropic's best practices: write down only what Claude cannot learn from the repo, and enforce with hooks only what can never have exceptions. If you keep adding emphasis to a `CLAUDE.md` line and Claude still misses it, move it to a hook. If a hook enforces only a preference, delete it.

## CLAUDE.md
Keep it short. Edit the verification commands to match your repo (workspace flags, features, a `just` or `xtask` entry point), add the facts Claude cannot find by reading code (a required env var for integration tests, a deploy process, a decision made in a meeting), and change the "when to ask" policy to match your risk tolerance. Personal preferences go in `CLAUDE.local.md` or `.claude/settings.local.json`, not in the shared file.

## Rules
Add files to `.claude/rules/` with `paths:` front matter so they load only when matching files are touched:
```markdown
---
paths:
  - "crates/db/**"
---
Migrations are append-only. Never edit an applied migration.
```

## Agents
Add `.claude/agents/<name>.md` with front matter `name`, `description`, `tools` and `model`.
- Reviewers and researchers: list only `Read, Glob, Grep` so they cannot edit or run commands.
- Implementers: omit `tools` to inherit, and tell them which files they own.
- Write a description that says when to use the agent; Claude uses it to decide when to delegate.

## Skills
Add `.claude/skills/<name>/SKILL.md` with a `description` that states when it applies. For anything with side effects (merging, deploying, publishing) set `disable-model-invocation: true` so only you can run it, as `land-pr` does.

## Hooks
Edit `.claude/settings.json`. Keep hooks fast and mechanical.
- Silence a single panic finding with `// factory:allow-panic <reason>` on that line.
- Remove the `rust-panic-check` entry if you do not want the policy; the rule in `.claude/rules/rust.md` remains advisory.
- Add a hook only for something that must always or never happen, such as "never edit `src/gen/`".

## Permissions
`permissions.deny` is enforced by Claude Code. Add entries for paths or commands that must never run, for example `Bash(rm -rf *)` or `Read(./secrets/**)`. Check the current syntax in the [permissions docs](https://code.claude.com/docs/en/permissions).

## Non-Rust projects
The workflow, agents and `land-pr` are language-neutral. Replace the Rust commands in `CLAUDE.md` and the skills, delete `rust-panic-check.sh` and `fmt-check.sh` and their entries in `.claude/settings.json` (or rewrite them for your toolchain; a missing script fails on every edit) and drop the Rust rules.

## Updating the kit
Pull the kit repo and re-run `install.sh` on your project. The installer never overwrites, so every file that differs from the new kit version is kept (whether or not you edited it) and the kit's version appears as `*.factory-new` for you to diff and merge.
