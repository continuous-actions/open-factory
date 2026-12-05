---
name: implement-verify
description: "Step 2 of the factory (implement, verify). Use to implement a planned change, add tests and run the verification suite."
---
1. Follow repo conventions; no unrelated changes.
2. Test-first (default for bug fixes and logic with clear behavior; skip for scaffolding or UI polish): write failing tests from the acceptance criteria and edge cases (delegate to `open-factory:test-engineer` only for a sizeable separate unit), run them and confirm they fail for the right reason, then implement until green. Never weaken a test to pass it. Report progress at milestones; pause only per the ask rules in the open-factory:contract skill.
3. Parallelize only independent units with distinct file ownership (`open-factory:rust-specialist`, `open-factory:test-engineer`). Inline `#[cfg(test)]` modules share a file with the code: give the whole file to one agent, or put new tests under `tests/`. Integrate centrally.
4. Run the verification commands in the open-factory:contract skill, adapted to the repo (the wasm32 check only for wasm-targeting repos, else N/A). If `scripts/factory-check.sh` exists, run it too: it adds the production-panic scan and works in any tool.
5. While fixing, rerun only the failing check; before reporting PASS, rerun the full suite once on the final code. Fix failures you caused; report unrelated blockers. If two small tweaks do not fix it, restate the problem and retry fresh rather than piling on patches. Mark anything not run UNVERIFIED.
