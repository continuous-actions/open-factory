# Hook tests

`bash tests/hooks/run.sh` feeds sample hook JSON (as Claude Code sends it on stdin) to each script in `.claude/hooks/` and asserts exit code and stderr. Exit 2 means blocking; 0 means allow. Fixture Rust files are in `fixtures/`; the runner copies them outside any `tests/` directory first, because `rust-panic-check.sh` exempts any path containing `/tests/`.

Needs bash, jq, git. The fmt-check cases need cargo and rustfmt (clippy cases need clippy) and are skipped with a `skip` line when missing. Runs on Linux, macOS and Git Bash on Windows (nothing GNU-only is used).

## Diff-aware checks
`rust-panic-check.sh` flags only lines added or changed since `HEAD` (via `git diff -U0`) in tracked files; untracked files, files outside git and repos without a commit are scanned whole. `fmt-check.sh` runs `cargo fmt --all -- --check` and blocks only on hunks that touch lines changed since `HEAD` (all lines of untracked files) (all lines of untracked files). `OPEN_FACTORY_FULL_SCAN=1` turns both back into whole-file checks. The stdin JSON contract of every hook is unchanged.

## Remaining hook limitations
- `rust-panic-check.sh` is a line-based lexer, not a parser: it handles `//` and nested `/* */` comments, string/raw-string/char literals and `#[cfg(test)] mod` bodies (including `mod tests;`), but not macro-generated code. Files outside `CLAUDE_PROJECT_DIR` are judged by their nearest `Cargo.toml` ancestor, else by file name only.
- `secret-guard.sh` has an opt-in strict shell mode (`OPEN_FACTORY_STRICT_SHELL=1` or `.open-factory/strict-shell`; see docs/security.md). `secret-guard.sh` checks Bash commands only by their words (`cat .env`, `> .env`, `git show HEAD:.env`, `curl -F @.env`, `cat .env*`), not variables, globs or scripts, and ignores `prod.env`-style names in Bash (the file tools block them); detection is by name (`.env*`, `id_*` private keys, key containers and kit safety files by `tool_name` for Claude Code's file tools only (not Bash), `.aws/credentials`, `.netrc`) plus the resolved target of symlinks, and a regex list of common key formats in written content. Backslash paths are normalised.
- `fmt-check.sh` (uses `cargo fmt`, so editions and workspace members match CI; renamed files count as new) re-checks formatting when `stop_hook_active` is set (so it cannot be skipped on retry) but skips the slow opt-in checks on that retry. A file that `cargo fmt` cannot parse will keep blocking until fixed.
- Not covered by secret-guard: `.npmrc`, `.aws/config`, gcloud ADC json, `.docker/config.json`; symlink resolution needs `readlink -f` or `realpath` (absent on macOS < 12.3, where it is skipped).
