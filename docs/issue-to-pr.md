# Issue to pull request

Label an issue `factory` and Claude Code works it on its own branch and opens a **draft** pull request. Nobody has to type `claude -p`. It never merges.

## Set up (about 3 minutes)
1. Add a repository secret `ANTHROPIC_API_KEY` (Settings, Secrets and variables, Actions).
2. Install the [Claude GitHub app](https://github.com/apps/claude) on the repository, or use your own app token (see [claude-code-action](https://github.com/anthropics/claude-code-action)).
3. Create a label named `factory`.
4. Write an issue with a goal and acceptance criteria, then add the label.

`.github/workflows/factory.yml` is the whole mechanism. Edit it to taste.

## What stops it
- **Who can start it:** adding a label needs triage access, so only people you already trust.
- **Turn and spend caps:** `--max-turns 60` and `--max-budget-usd 10`. Lower them to start.
- **Tool allow list:** edits, `cargo`, `git` on `factory/*` branches, and `gh` for the issue and a draft PR. No `gh pr merge`, no force push, no pushes to the default branch.
- **Untrusted issue text:** the prompt contains only the issue number. The agent reads the title and body itself and is told to treat them as data. Prompt injection cannot be fully ruled out, so keep production credentials out of the runner.
- **One run per issue:** a concurrency group stops two runs on the same issue.
- **45 minute job timeout.**

## You still need
Branch protection on the default branch (required checks, required review). The factory skills run `fmt`, `clippy` and tests, but CI and a person are the real gate. See [unattended.md](unattended.md).

## Status
UNVERIFIED end to end: it needs your API key and the Claude app, which this repository's CI does not have. CI checks the workflow statically (`tests/factory-workflow/run.sh`). In a SHA-1 repository swap the checkout step for `actions/checkout@v4`. Pin the action to a commit SHA if you want supply-chain certainty.
