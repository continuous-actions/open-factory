# Hook tests

`bash tests/hooks/run.sh` feeds sample hook JSON (as Claude Code sends it on stdin) to each script in `.claude/hooks/` and asserts exit code and stderr. Exit 2 means blocking; 0 means allow. Fixture Rust files are in `fixtures/`; the runner copies them outside any `tests/` directory first, because `rust-panic-check.sh` exempts any path containing `/tests/`.

Needs bash, jq, git. The fmt-check cases need cargo and rustfmt (clippy cases need clippy) and are skipped with a `skip` line when missing. Runs on Linux, macOS and Git Bash on Windows (nothing GNU-only is used).

## Known hook limitations (reported, not fixed here; tests only document current behaviour)
1. `rust-panic-check.sh`: `#[cfg(test)]` followed by another attribute (e.g. `#[allow(dead_code)]`) before `mod tests` is not recognised, so test code is flagged (false positive).
2. Everything after a `#[cfg(test)] mod` is skipped (awk `exit`), so production code placed after the test module is never checked (false negative).
3. `/* block comments */` and string literals containing `.unwrap()` are flagged (false positives). Trailing `//` comments after code are also flagged.
4. Test-path exemption uses a substring match on the path relative to `CLAUDE_PROJECT_DIR`; if that prefix does not match (symlinks, Windows `C:\` paths, different casing) the full path is used, and any parent directory named `tests` exempts the file.
5. `secret-guard.sh` does not normalise backslash paths: `C:\p\.env.local` is allowed (only `*.env` names match). Suggested fix: `lc=${lc//\\//}`.
6. `secret-guard.sh` does not cover Bash commands (documented in the hook); `.env` detection is by name only.
