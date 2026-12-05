---
name: land-pr
description: Merge your own PR autonomously once CI is green and an independent reviewer approves. Use when the user has authorized self-merge for this work.
---
Only self-merge when the user has authorized it for this work. Then:
1. Confirm required CI checks are green on the PR head and there are no merge conflicts.
2. Spawn `pr-reviewer` (never the author) on the PR. Fix every valid high/medium finding, push, and re-review until `VERDICT: APPROVE`.
3. Squash-merge with `gh api -X PUT repos/{owner}/{repo}/pulls/{n}/merge -f merge_method=squash`.
4. Verify post-merge workflows on the base branch and report. Never skip tests or bypass checks to merge.
