# Fix a blocked or failing run

## A hook stopped or flagged something (Claude Code)
The message says why. Fix the cause; do not switch the hook off. (The panic check runs just after an edit and the format check when the agent tries to finish; the secret guard blocks before the action.)

| Message mentions | Meaning | Do |
|---|---|---|
| `.env` files are off-limits | The agent tried to read or write a `.env` file | The guard blocks `.env` even if you agree. Do that step yourself, or put non-secret settings in a config file the agent may read. Do not ask the agent to work around it |
| content looks like a secret | A write contained something shaped like a key or token | Use an environment variable or secret store instead of pasting it. For a fake key in a test, use an obviously fake, shorter value or build it at runtime |
| avoid unwrap/expect/panic!/todo!/unimplemented! in production code | A production Rust file contains a panic path | Return a `Result` or `Option`; implement `todo!`/`unimplemented!` code. For a true invariant, add `// factory:allow-panic <reason>` on that line |
| `cargo fmt --check ... failed` | Formatting differs | Run `cargo fmt --all` |
| `cargo clippy failed` / `cargo test failed` | You turned on the optional stricter stop checks | Fix what clippy or the tests report |
| requires `jq` / `jq is required` | The hooks need `jq` | Install `jq` and retry |

Hook guards run on Claude Code only. On other tools the same rules are written instructions.

## CI is red
1. Open the failing job and read the first error, not the last.
2. Reproduce it locally with the command shown in the failing step's log. For a Rust project that is usually one of `cargo fmt --all -- --check`, `cargo clippy --workspace --all-targets -- -D warnings`, `cargo test --workspace` or `cargo check --workspace --target wasm32-unknown-unknown` (run `rustup target add wasm32-unknown-unknown` first).
3. Fix the cause. Never delete or skip a test to get green.
4. Re-run only the failing test while you work, then the whole suite once.

## The installer left `*.factory-new` files
The installer never overwrites. A `*.factory-new` file is the kit's version of a file you already had. Compare them (`diff -u settings.json settings.json.factory-new`), merge by hand, delete the `.factory-new` file, and do not commit it. If `.claude/settings.json.factory-new` exists, the kit's hooks and `.env` deny rules are not active until you merge it.

## The agent seems stuck or off track
Stop it, note what went wrong in one sentence, and start a fresh run with a sharper prompt (see [prompting](prompting.md)).
