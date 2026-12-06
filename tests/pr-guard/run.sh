#!/usr/bin/env bash
# Tests scripts/pr-guard-check.sh against a stub `gh`. No network.
set -u
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
T=$(mktemp -d) || exit 1; readonly T; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"
cat > "$T/bin/gh" <<'STUB'
#!/usr/bin/env bash
args="$*"
case "$args" in
  *"/compare/"*) echo "${FAKE_BEHIND:-0}";;
  *"/files?"*"&page=1") printf '%s' "$FAKE_FILES";;
  *"/files?"*) printf '%s' "${FAKE_FILES2:-[]}";;
  *"/pulls/"*) printf '{"head":{"sha":"abc123"},"base":{"ref":"main"}}';;
esac
STUB
chmod +x "$T/bin/gh"; export PATH="$T/bin:$PATH"
files() { jq -nc --args '$ARGS.positional | map({filename:.})' "$@"; }
fail=0
run() { # name want [env...]
  name=$1; want=$2; shift 2
  env "$@" bash "$ROOT/scripts/pr-guard-check.sh" --repo o/r 7 >/dev/null 2>&1; got=$?
  if [ "$got" = "$want" ]; then echo "ok    pr-guard: $name"; else echo "FAIL  pr-guard: $name (exit $got, want $want)"; fail=1; fi
}
run "plain source change is clean" 0 FAKE_FILES="$(files src/lib.rs docs/a.md)"
run "reviewer guard hook is protected" 8 FAKE_FILES="$(files .claude/hooks/pr-reviewer-gh-guard.sh)"
run "reviewer agent file is protected" 8 FAKE_FILES="$(files src/a.rs .claude/agents/pr-reviewer.md)"
run "settings are protected" 8 FAKE_FILES="$(files .claude/settings.json)"
run "upper-case path is protected" 8 FAKE_FILES="$(files .Claude/Hooks/x.sh)"
run "AGENTS.md is protected" 8 FAKE_FILES="$(files AGENTS.md)"
run "nested AGENTS.md is not the root contract" 0 FAKE_FILES="$(files docs/AGENTS.md)"
run "workflow is protected" 8 FAKE_FILES="$(files .github/workflows/ci.yml)"
run "plugin manifest is protected" 8 FAKE_FILES="$(files .claude-plugin/plugin.json)"
run "plugin hooks are protected" 8 FAKE_FILES="$(files hooks/hooks.json)"
run "factory script is protected" 8 FAKE_FILES="$(files scripts/safe-merge.sh)"
run "other script is allowed" 0 FAKE_FILES="$(files scripts/build.sh)"
run "path traversal is refused" 8 FAKE_FILES="$(files ../x)"
run "rename away from a protected path is caught" 8 FAKE_FILES='[{"filename":"notes/old.sh","previous_filename":".claude/hooks/secret-guard.sh"}]'
# a full 100-file page with a protected file on page 2
P1=$(jq -nc '[range(0;100)|{filename:("src/f\(.).rs")}]')
run "protected file on page 2 is caught" 8 FAKE_FILES="$P1" FAKE_FILES2="$(files .claude/settings.json)"
run "multi-page clean list passes" 0 FAKE_FILES="$P1" FAKE_FILES2="$(files src/z.rs)"
run "head behind base is refused" 4 FAKE_FILES="$(files src/a.rs)" FAKE_BEHIND=3
run "API failure is an error" 1 FAKE_FILES="not json"
exit $fail
