# Start and check an overnight run

## Before you start
- [ ] The task says what done looks like (a spec, an issue with acceptance criteria, or a failing test to fix).
- [ ] The run is capped, for example `--max-turns 50 --max-budget-usd 10` on Claude Code.
- [ ] `main` is protected: required CI, required review, no direct pushes, no bypass for the agent's account. If the agent uses your own GitHub account, you cannot approve its PR and admin bypass must be off.
- [ ] The agent can only push to its own branch.
- [ ] No production credentials are available to it, and a sandbox or isolated checkout is used for anything untrusted.
- [ ] You watched the first run of any new task type before trusting it unattended.

## In the morning
- [ ] Read the pull request description and the final report. A headless run prints its report to the terminal only, so capture it or ask for it in the PR description.
- [ ] Check CI.
- [ ] Skim the reviewer findings that were rejected, and why.
- [ ] Check spend against the cap.
- [ ] Merge, or ask for changes, or close the PR. Closing the PR leaves `main` unchanged (it does not undo commands that already ran or money already spent).

See [Running unattended](../unattended.md) for the reasons behind each item.
