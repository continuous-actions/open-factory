# Fix a blocked or failing run

## A hook blocked an action (Claude Code)
The message says why. Fix the cause; do not switch the hook off.

| Message mentions | Meaning | Do |
|---|---|---|
| `.env` files are off-limits | The agent tried to read or write a `.env` file | Put the setting in config the agent may read, or authorize it explicitly if you really mean it |
| content looks like a secret | A write contained something shaped like a key or token | Use an environment variable or secret store instead of pasting it |
| unwrap/expect/panic in production code | A production Rust file contains a panic path | Return a `Result` or `Option`. For a true invariant, add `// factory:allow-panic <reason>` on that line |
| `cargo fmt --check` failed | Formatting differs | Run `cargo fmt --all` |
| `jq` is required | The hooks need `jq` | Install `jq` and retry |

Hook guards run on Claude Code only. On other tools the same rules are written instructions.

## CI is red
1. Open the failing job and read the first error, not the last.
2. Reproduce it locally with the same command (`cargo fmt --all -- --check`, `cargo clippy --workspace --all-targets -- -D warnings`, `cargo test --workspace`, `cargo check --workspace --target wasm32-unknown-unknown`).
3. Fix the cause. Never delete or skip a test to get green.
4. Re-run only the failing test while you work, then the whole suite once.

## The installer left `*.factory-new` files
The installer never overwrites. A `*.factory-new` file is the kit's version of a file you already had. Diff the two, merge by hand, delete the `.factory-new` file.

## The agent seems stuck or off track
Stop it, note what went wrong in one sentence, and start a fresh run with a sharper prompt (see [prompting](prompting.md)).
