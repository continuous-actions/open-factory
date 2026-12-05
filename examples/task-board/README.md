# task-board: example workspace

A small, real Cargo workspace showing the Open Factory kit installed and the default architecture in practice.

| Crate | Role |
|---|---|
| `crates/core` | Domain (`Board`, validation, `Store` trait). Pure; builds for native and `wasm32-unknown-unknown`. |
| `crates/platform` | `Store` adapters: `MemoryStore` everywhere, `FileStore` native-only via `cfg`. |
| `crates/app` | Wiring and CLI. No business logic. |

The kit was installed with `../../install.sh --tool claude .`, giving `AGENTS.md` (with `CLAUDE.md` importing it), `.agents/skills`, `rules-src/` and `.claude/` (agents, skills, hooks, rules). Production code has no `unwrap`/`expect`/`panic!`; this is enforced by workspace clippy lints and the kit's panic hook when Claude Code is started in this directory.

```sh
cargo fmt --all -- --check
cargo clippy --workspace --all-targets -- -D warnings
cargo test --workspace
cargo check --workspace --target wasm32-unknown-unknown
cargo run -p task-board -- add "try the factory"
```
