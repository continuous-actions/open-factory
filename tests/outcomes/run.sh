#!/usr/bin/env bash
# Tests scripts/factory-outcomes.sh with a stub lookup command. No network.
# shellcheck disable=SC2015,SC2016,SC2319
set -u
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
T=$(mktemp -d) || exit 1; readonly T; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/runs"
cat > "$T/stub" <<'STUB'
#!/usr/bin/env bash
case "$1" in
  feat/merged) echo '[{"number":7,"state":"closed","created_at":"2026-01-02T00:00:00Z","merged_at":"2026-01-03T00:00:00Z"}]';;
  feat/stale) echo '[{"number":3,"state":"closed","created_at":"2025-01-02T00:00:00Z","merged_at":"2025-01-03T00:00:00Z"}]';;
  feat/closed) echo '[{"number":8,"state":"closed","merged_at":null}]';;
  feat/open) echo '[{"number":9,"state":"open","merged_at":null}]';;
  feat/boom) exit 1;;
  *) echo '[]';;
esac
STUB
chmod +x "$T/stub"
fail=0; check() { if [ "$1" = 0 ]; then echo "ok    outcomes: $2"; else echo "FAIL  outcomes: $2"; fail=1; fi; }
rec() { echo "{\"id\":\"$1\",\"started\":\"2026-01-01T00:00:00Z\",\"tool\":\"claude\",\"outcome\":\"$3\",\"branch\":\"$2\"}" > "$T/runs/$1.json"; }
rec r1 feat/merged completed; rec r2 feat/closed completed; rec r3 feat/open completed; rec r4 feat/none completed
rec r8 feat/stale completed; rec r5 feat/merged failed; rec r6 'x;touch$IFS/tmp/pwn' completed; rec r7 feat/boom completed
out=$(OPEN_FACTORY_RUN_TEST=1 OPEN_FACTORY_OUTCOMES_CMD="$T/stub" bash "$ROOT/scripts/factory-outcomes.sh" --runs "$T/runs" 2>"$T/err"); rc=$?
[ $rc = 1 ] && echo "$out" | grep -q 'claude *merged=1 closed=1 open=1 none=2'; check $? "counts per tool"
[ "$(jq -r .state "$T/runs/r1.outcome.json")" = merged ] && [ "$(jq -r .pr "$T/runs/r1.outcome.json")" = 7 ] && [ "$(jq -r .pr "$T/runs/r4.outcome.json")" = null ]; check $? "outcome files written"
[ "$(jq -r .state "$T/runs/r8.outcome.json")" = none ]; check $? "a PR older than the run is not matched"
ln -s /nonexistent-target "$T/runs/r1.outcome.json.keep"; rm -f "$T/runs/r1.outcome.json"; ln -s "$T/victim" "$T/runs/r1.outcome.json"
OPEN_FACTORY_RUN_TEST=1 OPEN_FACTORY_OUTCOMES_CMD="$T/stub" bash "$ROOT/scripts/factory-outcomes.sh" --runs "$T/runs" >/dev/null 2>&1
[ ! -e "$T/victim" ]; check $? "a symlinked outcome file is not written through"
rm -f "$T/runs/r1.outcome.json" "$T/runs/r1.outcome.json.keep"
OPEN_FACTORY_RUN_TEST=1 OPEN_FACTORY_OUTCOMES_CMD="$T/stub" bash "$ROOT/scripts/factory-outcomes.sh" --runs "$T/runs" >/dev/null 2>&1
[ ! -e "$T/runs/r5.outcome.json" ] && [ ! -e "$T/runs/r6.outcome.json" ]; check $? "non-completed runs and odd branch names are skipped"
grep -q 'could not look up r7' "$T/err" && [ ! -e "$T/runs/r7.outcome.json" ]; check $? "failed lookup is reported, nothing written"
rm -f "$T"/runs/*.outcome.json; OPEN_FACTORY_RUN_TEST=1 OPEN_FACTORY_OUTCOMES_CMD="$T/stub" bash "$ROOT/scripts/factory-outcomes.sh" --runs "$T/runs" --no-write >/dev/null 2>&1
ls "$T"/runs/*.outcome.json >/dev/null 2>&1 && check 1 "--no-write writes nothing" || check 0 "--no-write writes nothing"
bash "$ROOT/scripts/factory-outcomes.sh" --runs "$T/none" | grep -q "no run records"; check $? "missing directory is fine"
echo '{"id":"r9","started":"2026-01-01T00:00:00Z","tool":"claude","outcome":"completed","branch":""}' > "$T/runs/r9.json"
OPEN_FACTORY_RUN_TEST=1 OPEN_FACTORY_OUTCOMES_CMD="$T/stub" bash "$ROOT/scripts/factory-outcomes.sh" --runs "$T/runs" >/dev/null 2>&1; [ ! -e "$T/runs/r9.outcome.json" ]; check $? "empty branch is skipped, fields do not shift"
OPEN_FACTORY_RUN_TEST=1 OPEN_FACTORY_OUTCOMES_CMD="$T/stub" bash "$ROOT/scripts/factory-outcomes.sh" --runs "$T/runs" >/dev/null 2>&1; rc=$?; [ $rc = 1 ]; check $? "partial lookup failure exits 1"
[ "$fail" = 0 ] && echo "outcomes tests passed" || echo "outcomes tests FAILED"; exit "$fail"
