---
name: implement-verify
description: "Step 2 of the factory (implement, verify). Use to implement a planned change, add tests and run the verification suite."
---
1. Edit files directly; follow repo conventions; no placeholders; no unrelated changes.
2. Parallelize only independent units with distinct file ownership (`rust-specialist`, `test-engineer`); integrate centrally.
3. Run, adapting to the repo: `cargo fmt --all -- --check`, `cargo clippy --workspace --all-targets -- -D warnings`, `cargo test --workspace`, `cargo check --workspace --target wasm32-unknown-unknown`.
4. Rerun only failing tests while fixing. Fix failures you caused; report unrelated blockers. Mark anything not run UNVERIFIED.
