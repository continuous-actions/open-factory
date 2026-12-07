# Parallel lanes

`scripts/factory-lanes.sh` lets one orchestrator run several subagents at once without them editing the same files. It is tool-neutral shell plus git worktrees; the `fan-out` skill tells the agent when and how to use it. It is the Open Factory answer to tools that run many worktree subagents natively.

```
factory-lanes.sh plan FILE      validate a manifest
factory-lanes.sh start FILE     one worktree + branch per lane
factory-lanes.sh check          FAIL if a lane touched files outside its globs
factory-lanes.sh merge          refuses unless check passes; --no-ff in manifest order
factory-lanes.sh clean [--force] remove merged lanes (unmerged only with --force)
```

Manifest: one `lane-name: glob glob ...` per line; `#` comments and blank lines allowed.

```
api:  crates/api/ docs/api.md
web:  web/src/*.ts
```

## Rules the script enforces
- Protected paths are never lane-ownable: `.git/`, `.factory/`, `.claude/`, `.agents/`, `.github/`, `AGENTS.md`, `CLAUDE.md`, `scripts/pr-guard-paths.sh`, `scripts/risk-tier.sh` (case-insensitive). `plan` rejects literal globs naming them; `check` fails any changed path under them even when a wildcard such as `*` or `*.md` matches.
- `check` inspects the lane branch (`base..refs/heads/<branch>`, what `merge` takes) plus uncommitted and untracked files in the worktree. The worktree HEAD must be the lane branch (detached fails), the base must be a commit and an ancestor of the branch, and any git error fails the check.
- Run state (base, owned globs, main HEAD) is stored in `<git-common-dir>/factory-lanes/`, not in the lane-writable `.factory/lanes/`. Every git call runs with `core.hooksPath=/dev/null` and `core.fsmonitor=` so hooks or fsmonitor planted in the shared `.git` do not run. This is hardening, not a sandbox: a lane that can write `.git` can still tamper.
- `check` also fails if the main checkout gets new commits or uncommitted changes after `start` (merges made by the script are tracked). Edit shared files after the merge.
- `start` writes state before creating worktrees and rolls everything back if one fails. Keep the manifest outside the repo.
- `merge` prints why it refused. `clean` removes a lane only when its branch tip and its worktree HEAD are merged into HEAD, so commits on a detached lane HEAD are never lost; `--force` discards and needs the user's consent.
- 1 to 8 lanes; names `[a-z0-9-]+`; no duplicates; no empty lane.
- Globs are repo-relative: no absolute paths, no `..` or `.` components, no protected paths. A trailing `/` means everything below. Globs are bash patterns where `*` also crosses `/`. Globs cannot contain spaces (they separate globs); use `?` or `*` for a space in a name.
- Overlap detection is conservative: two globs overlap when one literal prefix (the text before the first wildcard) starts the other. It can reject lanes that do not truly overlap (`src/*.rs` vs `src/x/*.py`); split the manifest more finely.
- `start` needs a clean main worktree and one active run at a time. Worktrees live in `.factory/lanes/`, which the script adds to `.git/info/exclude`. Branches are `factory/<run-id>/<lane>` from HEAD.
- `merge` also refuses if a lane has uncommitted or untracked files, and aborts the merge on the first conflict (earlier lanes stay merged). It never forces. `clean` removes a lane only when its branch is merged into the current HEAD.
- Manifest text is never evaluated or run; glob expansion is off.

## Honest limits
- A worktree is not a sandbox. An agent in a lane can still read or write any path it can reach, run commands, and use the network. `check` finds edits outside the lane afterward; it does not prevent them, and it cannot see side effects outside the repository. Use a real sandbox for untrusted work (`docs/security.md`).
- `check` compares file paths only. It does not catch a lane that breaks another lane's behavior; the merged result still needs the full test suite and independent review.
- Lanes do not share build caches or untracked local files (`.env` is deliberately not copied); a lane may need its own dependency install.
- Both a lane and the base may change the same lines; that surfaces as a merge conflict and is left to you.
- Tested with temp git repos on one platform (`tests/lanes/run.sh`). UNVERIFIED: Windows (needs Git Bash), git older than 2.20, repos with submodules, and any live multi-agent run in Claude Code, Codex, Cursor, Gemini CLI or Copilot.
