---
name: audit-deliver
description: "Step 3 of the factory (audit, deliver). Use before declaring significant work done: independent review, fixes, concise report."
---
1. Spawn read-only reviewers in parallel as relevant: `adversarial-reviewer`, `security-auditor`, `wasm-specialist`. They must not be the author.
2. Validate each finding yourself; fix real ones; reject false positives with a reason; re-verify.
3. Report concisely: outcome, key decisions, files changed, verification results (PASS only with evidence, else UNVERIFIED), review findings accepted/rejected, limitations, anything needing user approval.
