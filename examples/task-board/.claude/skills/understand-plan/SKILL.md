---
name: understand-plan
description: Step 1 of the factory (understand, plan). Use at the start of any feature, bug fix or refactor to inspect the repo, set acceptance criteria and plan.
---
1. Read AGENTS.md, AGENTS.md, README, workspace manifests/lockfile, CI config; locate affected crates and reusable code.
2. For broad exploration delegate to `architecture-researcher` (parallel, read-only).
3. Write acceptance criteria and a short internal plan: scope, files, deps, risks, parallel workstreams with file ownership, verification.
4. Resolve technical choices yourself. Ask the user only per the AGENTS.md autonomy rules.
5. Substantial new product features: write a brief spec (goal, scope, non-goals, requirements, architecture, risks, tests); request approval only if scope/behavior is ambiguous or consequential.
