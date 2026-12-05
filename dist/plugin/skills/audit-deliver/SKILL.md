---
name: audit-deliver
description: "Step 3 of the factory (audit, deliver). Use before declaring significant work done: independent review, fixes, concise report."
---
1. Spawn read-only reviewers in parallel. Give each the goal, acceptance criteria, changed files and the diff; assume they cannot run git. Use `open-factory:adversarial-reviewer` for any production-logic, data-format or dependency change, `open-factory:security-auditor` for input, filesystem, dependency, `unsafe`, CI, permission, hook, secret or build-script changes, `open-factory:wasm-specialist` for core, platform or dependency changes. When unsure use `open-factory:adversarial-reviewer`; skip review only for docs or formatting-only changes. Never use an agent that wrote the code.
2. Validate each finding yourself; fix real ones; reject false positives with a reason; re-verify.
3. Report concisely: outcome, key decisions, files changed, verification results (PASS only with evidence, else UNVERIFIED), review findings accepted/rejected, limitations, anything needing user approval.
4. If the user asked for a PR: commit on a new branch (never the base branch), push, and open the PR with the goal, acceptance criteria and this report as its description. Otherwise report in chat.
