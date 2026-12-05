# Start and check an overnight run

## Before you start
- [ ] The task says what done looks like (a spec, an issue with acceptance criteria, or a failing test to fix).
- [ ] The run is capped, for example `--max-turns 50 --max-budget-usd 10` on Claude Code.
- [ ] `main` is protected: required CI, required review, no direct pushes, no bypass for the agent's account.
- [ ] The agent can only push to its own branch.
- [ ] No production credentials are available to it, and a sandbox or isolated checkout is used for anything untrusted.
- [ ] You watched the first run of any new task type before trusting it unattended.

## In the morning
- [ ] Read the pull request description and the final report.
- [ ] Check CI.
- [ ] Skim the reviewer findings that were rejected, and why.
- [ ] Check spend against the cap.
- [ ] Merge, or ask for changes, or close the PR. Closing is always safe.

See [Running unattended](../unattended.md) for the reasons behind each item.
