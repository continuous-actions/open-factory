---
paths:
  - "**/*.rs"
---
# Rust rules
- Production code avoids `unwrap`, `expect`, `panic!`, `todo!` and `unimplemented!`. Return `Result` or `Option`; use `thiserror` in libraries and `anyhow` at application boundaries. Mark a genuine invariant with a trailing `// factory:allow-panic` and a reason.
- Prefer safe Rust. Any `unsafe` block documents why it is needed and which invariants hold.
- Do not block in async paths. Keep `std::thread::spawn` and runtime-specific code out of shared crates.
- Where determinism matters, inject clocks and randomness and define ordering explicitly.
- Use `Path` and `PathBuf`, validate untrusted input, prevent path traversal, and never log secrets.
