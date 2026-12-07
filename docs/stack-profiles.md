# Stack profiles

`AGENTS.md` is language-neutral. A stack profile adds what is specific to one language or kind of work. Use this template to add one.

## Template

1. **Detect.** The files that identify the stack (for example `Cargo.toml`, `package.json`, `go.mod`, `pyproject.toml`). Detection only reads; it never runs project code.
2. **Verify commands.** The format, lint and test commands, in the order to run them, listed by `bash scripts/factory-stack.sh --list` when that script is present. Say which are skipped when a tool is missing.
3. **Rules.** Path-scoped rules in `rules-src/<stack>.md` with a `paths:` glob; `python3 -I adapters/generate.py` copies them to each tool's rules folder. Keep each rule checkable.
4. **Agents.** A specialist role in `agents-src/<stack>-specialist.md` (access, tier, effort, max_turns) for stack-specific implementation or review.
5. **Limits.** What the profile does not check, which guards are not stack-aware, and anything UNVERIFIED. State it plainly.

A profile adds rules; it never weakens the rules in `AGENTS.md`.

## Rust today

1. **Detect.** `Cargo.toml`.
2. **Verify commands.** `cargo fmt --all -- --check`, `cargo clippy --workspace --all-targets -- -D warnings`, `cargo test --workspace`; `cargo check --workspace --target wasm32-unknown-unknown` only for wasm repos. `scripts/factory-check.sh` adds a production-panic scan.
3. **Rules.** `rules-src/rust.md` (no `unwrap`/`panic!` in production code, safe Rust, no blocking in async, injected clocks, path safety) and `rules-src/wasm-core.md` (core crate builds for native and wasm32).
4. **Agents.** `agents-src/rust-specialist.md`, plus the architecture default in the Rust stack profile section of `AGENTS.md` (core, platform, ui crates).
5. **Limits.** The panic and fmt hooks cover Rust files only. Other stacks have no hooks yet; the secret guard is stack-independent.
