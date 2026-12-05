# Issue to pull request

Label an issue `factory` and Claude Code works it and a separate job opens a **draft** pull request. Nobody has to type `claude -p`. Nothing is merged.

## What you need
- An Anthropic API key, stored as the repository secret `ANTHROPIC_API_KEY`.
- The Claude GitHub App installed on the repository (`claude-code-action`'s standard setup; this workflow passes the workflow token, so check whether your setup still asks for it).
- The Actions setting "Allow GitHub Actions to create and approve pull requests" turned on.
- A person with write access to apply the label. PRs opened with the workflow token do not start your CI on their own (see below).

## Set up
1. Install the workflow with `install.sh --tool claude --workflow` (or `install.ps1 -Tool claude -Workflow`). It is off by default because it needs the secret and settings below. Or copy `.github/workflows/factory.yml` by hand.
2. Enable Settings, Actions, General, "Allow GitHub Actions to create and approve pull requests" (off by default; without it the draft PR cannot be opened). Add a repository secret `ANTHROPIC_API_KEY` and a label `factory`.
3. `--workflow` also installs `scripts/factory-publish.sh` (copy it by hand otherwise); commit it to the default branch. The checkout steps detect SHA-1 or SHA-256 repositories themselves. Edit the `--allowedTools` list for your stack (it is Rust and `cargo` here).
4. Write an issue with a goal and acceptance criteria, then add the label.

The pull request is created with the workflow token, so GitHub does not start your CI on it. After reading the diff, close and reopen the PR (or push to it) to start CI (it runs agent-written code with repository secrets), or switch the publish job to a GitHub App token.

## How it is split
- **`agent` job:** read-only token, so it cannot push, comment or merge. It sees the issue text as it was when the label was applied (later edits and comments are never read), and only runs the tools in `--allowedTools`. It commits locally and writes the PR description. Its result is uploaded as a bundle.
- **`publish` job:** write token, runs no agent code. It refuses a bundle that does not build on the starting commit, or touches `.github/`, agent settings or hooks (renames and case variants included; also skills, `AGENTS.md`, `.mcp.json`), or whose added lines contain an obvious secret, pushes one branch `factory/issue-N`, and opens a draft PR. If the agent wrote a question instead, it comments it on the issue.
- Caps: `--max-turns 60`, `--max-budget-usd 10`, 45 minute job timeout. The label must be applied by a person with write access (checked in the first step).

## What it does not do
The allow list is not a sandbox. The agent can write code and run `cargo test`, and that code runs on the runner with your Anthropic key in its environment and open network access. Untrusted issue text could try to steer it there. Use the reduction above (no write token in that job), keep production credentials off the runner, and treat every run as unreviewed code until a person reads the PR. GitHub-hosted runners give code the agent runs passwordless `sudo`, and the run happens in the default-branch context, so such code could also poison Actions caches (for example `rust-cache`) that your other workflows restore. Do not restore shared caches in workflows that hold secrets, or use a runner without `sudo` for the agent job. Runs for the same issue are serialized, but GitHub keeps only one pending run per group; delete the `factory/issue-N` branch before re-labeling.

## Status
UNVERIFIED end to end: it needs your API key and `claude-code-action`, which this repository's CI cannot supply. CI checks the workflow statically (`tests/factory-workflow/run.sh`). Pin the action to a commit SHA for supply-chain certainty. Keep branch protection on the default branch ([unattended.md](unattended.md)).
