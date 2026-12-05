---
name: implement-verify
description: "Step 2 of the factory (implement, verify). Use to implement a planned change, add tests and run the verification suite."
---
1. Edit files directly; follow repo conventions; no placeholders; no unrelated changes.
2. Test-first (default for bug fixes and logic with clear behavior; skip for scaffolding or UI polish): write (or have `test-engineer` write, for anything bigger than a small function) failing tests from the acceptance criteria and edge cases, run them and confirm they fail for the right reason, then implement until green. Never weaken a test to pass it. Report progress at milestones; pause only per the AGENTS.md ask rules.
3. Parallelize only independent units with distinct file ownership (`rust-specialist`, `test-engineer`); integrate centrally.
4. Run, adapting to the repo: `cargo fmt --all -- --check`, `cargo clippy --workspace --all-targets -- -D warnings`, `cargo test --workspace`, `cargo check --workspace --target wasm32-unknown-unknown` (only for wasm-targeting repos, else N/A per AGENTS.md).
5. Rerun only failing tests while fixing. Fix failures you caused; report unrelated blockers. If a small tweak does not fix it after two tries, restate the problem and retry fresh rather than piling on patches. Mark anything not run UNVERIFIED.
