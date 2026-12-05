#!/usr/bin/env bash
# PostToolUse (Edit|Write): flag forbidden panics in non-test Rust code.
# Allow a justified invariant with a trailing "// factory:allow-panic" comment.
command -v jq >/dev/null || { echo "open-factory hook: jq is required" >&2; exit 1; }
f=$(jq -r '.tool_input.file_path // empty') || exit 0
case "$f" in *.rs) ;; *) exit 0;; esac
rel="${f#"${CLAUDE_PROJECT_DIR:-}"/}"
case "/$rel" in */tests/*|*/benches/*|*/examples/*|*/tests.rs|*_test.rs|*_tests.rs) exit 0;; esac
[ -f "$f" ] || exit 0
hits=$(awk '
  /^[[:space:]]*#\[cfg\((all\(|any\()?test/ {pend=1; next}
  pend && /^[[:space:]]*(pub[[:space:]]+)?mod[[:space:]]/ {exit}
  {pend=0}
  /^[[:space:]]*\/\// {next}
  /factory:allow-panic/ {next}
  /\.unwrap\(\)|\.expect\(|panic!\(|todo!\(|unimplemented!\(/ {print FILENAME":"NR": "$0}
' "$f")
if [ -n "$hits" ]; then
  echo "Open Factory policy: avoid unwrap/expect/panic!/todo!/unimplemented! in production code (mark real invariants with // factory:allow-panic). Found:" >&2
  echo "$hits" >&2
  exit 2
fi
exit 0
