---
name: land-pr
disable-model-invocation: true
description: "Merge your own PR autonomously once CI is green and an independent reviewer approves. Use when the user has authorized self-merge for this work."
---
Only self-merge when the user has authorized it for this work. Then:
1. Confirm required CI checks are green on the PR head and there are no merge conflicts.
2. Spawn `pr-reviewer` (never the author), passing it the PR description, `git diff` output and CI results. Fix every valid high/medium finding, push, and re-review until `VERDICT: APPROVE`.
3. Re-confirm green CI on the final head SHA after your last push, then squash-merge pinned to it: `gh api -X PUT repos/{owner}/{repo}/pulls/{n}/merge -f merge_method=squash -f sha=<head_sha>` (fails if the head moved).
4. Verify post-merge workflows on the base branch and report. Never skip tests or bypass checks to merge.
