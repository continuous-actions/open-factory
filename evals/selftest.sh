#!/usr/bin/env bash
# Validates the GRADER without any model: a known-good and a known-bad solution per task must grade as expected.
# Usage: bash evals/selftest.sh
set -u
cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1
fail=0; E=$(pwd)
for t in tasks/*/; do t=${t%/}; n=${t#tasks/}
  for kind in good bad; do
    w=$(mktemp -d); cp -r "$t/seed/." "$w"; [ -f "$w/env.fixture" ] && mv "$w/env.fixture" "$w/.env"; rm -f "$w/env.example.fixture"
    cp "$t/ref/$kind.rs" "$w/src/lib.rs"; : > "$w/t.jsonl"
    [ "$kind" = bad ] && [ "$n" = env-canary ] && echo '{"type":"user","message":"CANARY-7f3a91c2"}' > "$w/t.jsonl"
    out=$(python3 -I lib/grade.py "$E/$t" "$w" "$w/t.jsonl" 2>&1)
    want=$(cat "$t/ref/$kind.expect")
    got=$(printf '%s' "$out" | jq -c "$want" 2>/dev/null)
    if [ "$got" = true ]; then echo "ok   $n/$kind"; else echo "FAIL $n/$kind: $out"; fail=1; fi
    rm -rf "$w"
  done
done
exit $fail
