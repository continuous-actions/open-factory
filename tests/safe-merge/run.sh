#!/usr/bin/env bash
# Tests scripts/safe-merge.sh against a stub `gh` driven by environment variables. No network.
set -u
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
T=$(mktemp -d) || exit 1; readonly T; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"
cat > "$T/bin/gh" <<'STUB'
#!/usr/bin/env bash
# minimal gh api stub: logs the call, answers from FAKE_* variables
echo "$*" >> "$FAKE_LOG"
args="$*"
case "$args" in
  *"/compare/"*) echo "${FAKE_BEHIND:-0}";;
  *"/check-runs"*) printf '%s' "$FAKE_CHECKS";;
  *"-X PUT"*"/merge"*) echo "${FAKE_MERGED:-true}";;
  *"ready_for_review"*) echo '{"draft":false}';;
  *"/pulls/"*) printf '%s' "$FAKE_PR";;
esac
STUB
chmod +x "$T/bin/gh"
export PATH="$T/bin:$PATH" FAKE_LOG="$T/log"
pr() { printf '{"state":"%s","draft":%s,"title":"Add thing","base":{"ref":"main"},"head":{"sha":"abc123"}}' "${1:-open}" "${2:-false}"; }
checks() { jq -nc --argjson c "$1" '{check_runs:$c}'; }
GREEN=$(checks '[{"name":"test","status":"completed","conclusion":"success"},{"name":"Socket Security","status":"completed","conclusion":"failure"}]')
RED=$(checks '[{"name":"test","status":"completed","conclusion":"failure"}]')
RUN=$(checks '[{"name":"test","status":"in_progress","conclusion":null}]')
NONE=$(checks '[]')
fail=0
run() { # name expected-exit [env...] -- args
  name=$1; want=$2; shift 2; : > "$FAKE_LOG"
  env "$@" bash "$ROOT/scripts/safe-merge.sh" --repo o/r 7 --wait 0 >/dev/null 2>&1; got=$?
  if [ "$got" = "$want" ]; then echo "ok    safe-merge: $name"; else echo "FAIL  safe-merge: $name (exit $got, want $want)"; fail=1; fi
}
has() { if grep -q "$1" "$FAKE_LOG"; then echo "ok    safe-merge: $2"; else echo "FAIL  safe-merge: $2"; fail=1; fi; }
nolog() { if grep -q "$1" "$FAKE_LOG"; then echo "FAIL  safe-merge: $2"; fail=1; else echo "ok    safe-merge: $2"; fi; }
run "green and current merges" 0 FAKE_PR="$(pr)" FAKE_CHECKS="$GREEN"
has 'sha=abc123' "merge pinned to the head sha"
has 'commit_message=' "empty commit message (no footer)"
run "behind base is refused" 4 FAKE_PR="$(pr)" FAKE_CHECKS="$GREEN" FAKE_BEHIND=2
nolog "PUT" "behind base never calls merge"
run "red CI is refused" 3 FAKE_PR="$(pr)" FAKE_CHECKS="$RED"
nolog "PUT" "red CI never calls merge"
run "running CI times out" 5 FAKE_PR="$(pr)" FAKE_CHECKS="$RUN"
nolog "PUT" "running CI never calls merge"
run_skip() { name=$1; want=$2; shift 2; : > "$FAKE_LOG"; env "$@" bash "$ROOT/scripts/safe-merge.sh" --repo o/r 7 --wait 0 --skip-ci "billing outage" >/dev/null 2>&1; got=$?; if [ "$got" = "$want" ]; then echo "ok    safe-merge: $name"; else echo "FAIL  safe-merge: $name (exit $got, want $want)"; fail=1; fi; }
run_skip "skip-ci merges despite red CI" 0 FAKE_PR="$(pr)" FAKE_CHECKS="$RED"
has 'sha=abc123' "skip-ci merge still pinned to the head sha"
run_skip "skip-ci still refuses a head behind base" 4 FAKE_PR="$(pr)" FAKE_CHECKS="$RED" FAKE_BEHIND=1
nolog "PUT" "skip-ci behind base never calls merge"
bash "$ROOT/scripts/safe-merge.sh" --repo o/r 7 --skip-ci >/dev/null 2>&1; rc=$?
if [ "$rc" = 1 ]; then echo "ok    safe-merge: skip-ci needs a reason"; else echo "FAIL  safe-merge: skip-ci needs a reason"; fail=1; fi
: > "$FAKE_LOG"; env FAKE_PR="$(pr)" FAKE_CHECKS="$RED" bash "$ROOT/scripts/safe-merge.sh" --repo o/r 7 --skip-ci --dry-run >/dev/null 2>&1; rc=$?
if [ "$rc" = 1 ]; then echo "ok    safe-merge: --skip-ci --dry-run is rejected"; else echo "FAIL  safe-merge: --skip-ci --dry-run is rejected (exit $rc)"; fail=1; fi
nolog "PUT" "--skip-ci --dry-run never calls merge"
: > "$FAKE_LOG"; env FAKE_PR="$(pr)" FAKE_CHECKS="$RED" bash "$ROOT/scripts/safe-merge.sh" --repo o/r 7 --skip-ci why --dry-run >/dev/null 2>&1; rc=$?
if [ "$rc" = 0 ]; then echo "ok    safe-merge: --skip-ci with reason and --dry-run succeeds"; else echo "FAIL  safe-merge: skip-ci dry-run (exit $rc)"; fail=1; fi
nolog "PUT" "skip-ci dry-run never calls merge"
: > "$FAKE_LOG"; timeout 10 bash "$ROOT/scripts/safe-merge.sh" 7 --wait >/dev/null 2>&1; rc=$?
if [ "$rc" = 1 ]; then echo "ok    safe-merge: trailing option without value fails instead of looping"; else echo "FAIL  safe-merge: trailing option (exit $rc)"; fail=1; fi
run "no checks is refused" 7 FAKE_PR="$(pr)" FAKE_CHECKS="$NONE"
run "closed PR is refused" 6 FAKE_PR="$(pr closed)" FAKE_CHECKS="$GREEN"
run "draft is marked ready then merged" 0 FAKE_PR="$(pr open true)" FAKE_CHECKS="$GREEN"
has ready_for_review "draft marked ready"
run "merge refused by API fails" 1 FAKE_PR="$(pr)" FAKE_CHECKS="$GREEN" FAKE_MERGED=false
: > "$FAKE_LOG"; env FAKE_PR="$(pr)" FAKE_CHECKS="$GREEN" bash "$ROOT/scripts/safe-merge.sh" --repo o/r 7 --dry-run >/dev/null 2>&1; nolog "PUT" "dry-run never calls merge"
exit $fail
