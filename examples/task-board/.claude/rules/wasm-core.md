---
paths:
  - "**/crates/core/**"
  - "**/core/src/**"
---
# Core crate rules
This crate must compile for native and `wasm32-unknown-unknown`. No OS APIs, filesystem, threads, DOM or UI framework dependencies. Put target-specific code in the platform crate behind a trait defined here, and check with `cargo check --target wasm32-unknown-unknown`.
