---
name: audit-deliver
description: "Step 3 of the factory (audit, deliver). Use before declaring significant work done: independent review, fixes, concise report."
---
1. Spawn read-only reviewers in parallel. Give each the goal, acceptance criteria, changed files and the diff; assume they cannot run git. Use `adversarial-reviewer` for any production-logic, data-format or dependency change, `security-auditor` for input, filesystem, dependency, `unsafe`, CI, permission, hook, secret or build-script changes, `wasm-specialist` for core, platform or dependency changes. When unsure use `adversarial-reviewer`; skip review only for docs or formatting-only changes. Never use an agent that wrote the code.
2. Validate each finding yourself; fix real ones; reject false positives with a reason; re-verify.
3. Report concisely. Start with, when any exist: blocked questions (what you could not decide or do without a human, and what you need); high-severity review findings you rejected, each with the reason. Then: outcome, key decisions, files changed, verification results (PASS only with evidence, else UNVERIFIED), other review findings accepted/rejected, limitations, anything needing user approval.
4. If the user asked for a PR: commit on a new branch (never the base branch), push, and open the PR with the goal, acceptance criteria and this report as its description. Otherwise report in chat.
5. Unattended (no human can answer): if anything stayed blocked, deliver what is safe and finished (a draft PR is pre-authorized), put the blocked questions at the top of the PR description and report, and end as blocked, not as done. Never merge or take an external action to get past a blocker.
