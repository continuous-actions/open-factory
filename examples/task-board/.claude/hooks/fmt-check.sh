#!/usr/bin/env bash
# Stop: when Rust files changed, require `cargo fmt --check` to pass (exit 2 returns stderr to Claude).
# Opt in to slower checks: OPEN_FACTORY_STOP_CHECKS="clippy test" (space separated).
command -v jq >/dev/null || { echo "open-factory hook: jq is missing, so the Stop-time fmt check did not run" >&2; exit 0; }
in=$(cat)
# On a retry (stop_hook_active) keep enforcing the cheap, auto-fixable fmt check so Claude cannot
# finish with unformatted code. To bound the loop, a retry only blocks on a real formatting diff
# (not on rustfmt parse/config errors) and skips the slow opt-in checks.
active=$(printf '%s' "$in" | jq -r '.stop_hook_active // false')
command -v cargo >/dev/null && cargo fmt --version >/dev/null 2>&1 || exit 0
cd "${CLAUDE_PROJECT_DIR:-.}" || exit 0
[ -f Cargo.toml ] || exit 0
{ git diff --name-only HEAD 2>/dev/null; git ls-files --others --exclude-standard 2>/dev/null; } | grep -q '\.rs$' || exit 0
fail() { echo "$1 failed:" >&2; printf '%s\n' "$2" | head -30 >&2; exit 2; }
out=$(cargo fmt --all -- --check 2>&1) || { [ "$active" = "true" ] && ! printf '%s' "$out" | grep -q "^Diff in" && exit 0; fail "cargo fmt --check (run cargo fmt --all)" "$out"; }
[ "$active" = "true" ] && exit 0
for c in ${OPEN_FACTORY_STOP_CHECKS:-}; do
  case "$c" in
    clippy) out=$(cargo clippy --workspace --all-targets -- -D warnings 2>&1) || fail "cargo clippy" "$out";;
    test) out=$(cargo test --workspace 2>&1) || fail "cargo test" "$out";;
  esac
done
exit 0
