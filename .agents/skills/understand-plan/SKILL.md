---
name: understand-plan
description: "Step 1 of the factory (understand, plan). Use at the start of any feature, bug fix or refactor to inspect the repo, set acceptance criteria and plan."
---
1. Orient read-only first; edit nothing yet. Read AGENTS.md, then whichever of README, manifests/lockfile and CI config exist. Ask `architecture-researcher` (parallel, read-only) which files and dependencies matter and how data flows through them. Reuse existing code.
2. Write acceptance criteria, then list edge cases and error states: empty or malformed input, failure paths, concurrency, platform differences, existing behavior that must not change. Each one becomes a test or an explicit non-goal.
3. Plan checkpoint, for non-trivial work: pseudocode of the core logic plus scope, files, deps, risks, parallel workstreams with file ownership, and the verification commands. Challenge it once (what is the simplest alternative, what breaks first) before coding.
4. Resolve technical choices yourself. Ask the user only per the AGENTS.md autonomy rules.
5. Substantial new product features: write a brief spec (goal, scope, non-goals, requirements, architecture, risks, tests); request approval only if scope or behavior is ambiguous or consequential.
