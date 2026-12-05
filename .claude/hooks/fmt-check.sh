#!/usr/bin/env bash
# Stop: if Rust files changed, require cargo fmt --check to pass. Fast; skips when cargo/rustfmt/jq are absent.
command -v jq >/dev/null || exit 0
in=$(cat)
[ "$(printf '%s' "$in" | jq -r '.stop_hook_active // false')" = "true" ] && exit 0
command -v cargo >/dev/null && cargo fmt --version >/dev/null 2>&1 || exit 0
cd "${CLAUDE_PROJECT_DIR:-.}" || exit 0
[ -f Cargo.toml ] || exit 0
{ git diff --name-only HEAD 2>/dev/null; git ls-files --others --exclude-standard 2>/dev/null; } | grep -q '\.rs$' || exit 0
out=$(cargo fmt --all -- --check 2>&1) || { echo "cargo fmt --check failed; run cargo fmt --all:" >&2; echo "$out" | head -20 >&2; exit 2; }
exit 0
