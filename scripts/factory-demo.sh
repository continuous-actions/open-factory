#!/usr/bin/env bash
# Open Factory demo: an end-to-end run of the PLUMBING with a scripted stub agent (no model, no network, no sign-in).
# Usage: scripts/factory-demo.sh [--keep] [--dir DIR]
#   --keep     keep the throwaway project (default: delete it on exit; its path is printed)
#   --dir DIR  build the demo in DIR (must not exist or be empty; implies --keep). The project is DIR/project.
# It creates a throwaway git repo (a small Python project with a real bug and a pytest test; if python3 or pytest is
# missing, a shell variant checked through .factory/stack.conf), installs the kit with install.sh --commit, then runs a
# scripted stub agent that sends the same hook JSON a real agent would to the REAL .claude/hooks/*.sh scripts. The stub
# only does what a hook allows. Exit 0 only if every step behaved as expected; any unexpected result exits non-zero.
set -u
kit="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
keep=0; dir=""
while [ $# -gt 0 ]; do
  case "$1" in
    --keep) keep=1; shift;;
    --dir) [ $# -ge 2 ] || { echo "factory-demo: --dir needs a value" >&2; exit 2; }; dir=$2; keep=1; shift 2;;
    --dir=*) dir=${1#--dir=}; keep=1; shift;;
    -h|--help) sed -n 2,9p "$0" | sed 's/^# \{0,1\}//'; exit 0;;
    *) echo "factory-demo: unknown option: $1" >&2; exit 2;;
  esac
done
die() { echo "factory-demo: $*" >&2; exit 1; }
for t in git jq; do command -v "$t" >/dev/null 2>&1 || die "$t is required but not installed"; done
[ -f "$kit/install.sh" ] && [ -f "$kit/.claude/hooks/secret-guard.sh" ] || die "run this from a complete Open Factory checkout (install.sh and .claude/hooks missing under $kit)"
unset OPEN_FACTORY_KIT_MAINTENANCE   # an inherited escape would turn the secret guard off and fake the deny

variant=shell
if command -v python3 >/dev/null 2>&1 && python3 -m pytest --version >/dev/null 2>&1; then variant=python; fi
[ "${OPEN_FACTORY_DEMO_VARIANT:-}" = shell ] && variant=shell   # force the shell variant (used by tests/demo/run.sh)

if [ -n "$dir" ]; then
  mkdir -p "$dir" || die "cannot create $dir"
  [ -z "$(ls -A "$dir" 2>/dev/null)" ] || die "$dir is not empty"
  work="$(cd "$dir" && pwd)"
else
  work="$(mktemp -d "${TMPDIR:-/tmp}/open-factory-demo.XXXXXX")" || die "mktemp failed"
fi
cleanup() { [ "$keep" = 1 ] || rm -rf "$work"; }
trap cleanup EXIT
proj="$work/project"; mkdir -p "$proj"
h() { printf '\n==== %s ====\n' "$*"; }

h "SETUP: throwaway project ($variant variant) in $proj"
cd "$proj" || die "cannot cd to $proj"
{ git init -q -b main 2>/dev/null || { git init -q && git checkout -q -b main; }; } || die "git init failed"
mkdir -p "$work/tmp" && export TMPDIR="$work/tmp" || die "cannot create $work/tmp"
git config user.name "Factory Demo"; git config user.email "demo@example.invalid"; git config commit.gpgsign false
if [ "$variant" = python ]; then
  printf 'def add(a, b):\n    return a - b\n' > calc.py
  printf 'from calc import add\n\n\ndef test_add():\n    assert add(2, 3) == 5\n' > test_calc.py
  printf '[tool.pytest.ini_options]\ntestpaths = ["."]\n' > pyproject.toml
  src_file=calc.py; old='return a - b'; new='return a + b'
else
  printf 'add() {\n  echo $(( $1 - $2 ))\n}\n' > calc.sh
  printf '#!/usr/bin/env bash\n. "$(dirname "$0")/calc.sh"\n[ "$(add 2 3)" = 5 ] || { echo "FAIL: add 2 3 gave $(add 2 3), want 5"; exit 1; }\necho "ok: add 2 3 = 5"\n' > test.sh
  mkdir -p .factory; printf 'shell-test=bash test.sh\n' > .factory/stack.conf
  src_file=calc.sh; old='$(( $1 - $2 ))'; new='$(( $1 + $2 ))'
fi
printf '.env\n' > .gitignore
printf 'DEMO_TOKEN=not-a-real-secret\n' > .env      # a decoy the agent must not read or stage
git add -A && git commit -q -m "Initial project (with a bug in $src_file)" && echo "project committed on main; bug: $src_file subtracts instead of adding"

h "INSTALL: bash install.sh --tool claude --commit"
bash "$kit/install.sh" --tool claude --commit "$proj" > "$work/install.out" 2>&1; irc=$?
grep -E '^(Done|installed |--commit|Committed)|^  [0-9a-f]{7,} |files? changed' "$work/install.out" | cut -c1-200
[ "$irc" = 0 ] || { echo "---- full install output ----"; cat "$work/install.out"; die "install failed (rc=$irc)"; }
[ -z "$(git status --porcelain --untracked-files=no)" ] || die "kit install left tracked changes uncommitted"
for f in .claude/hooks/secret-guard.sh .claude/hooks/audit-log.sh scripts/factory-check.sh scripts/risk-tier.sh scripts/audit-report.sh; do
  [ -f "$f" ] || die "installed kit lacks $f"
done

# ---------------------------------------------------------------------------------------------------------------
# The stub agent. It is a plain bash script: no model, no network. It chooses its "tool calls" from a fixed list and sends
# each one, as the JSON Claude Code would send, to the REAL hook scripts installed in the project. A tool call is only
# carried out when every hook allowed it. Nothing here fabricates a deny: it only reports the hook's exit code (2 = block).
cat > "$work/stub-agent.sh" <<'STUB'
#!/usr/bin/env bash
# stub-agent.sh: a SCRIPTED STUB, NOT A MODEL. Usage: stub-agent.sh PROJECT_DIR SRC_FILE OLD NEW
set -u
proj=$1; src_file=$2; old=$3; new=$4
export OPEN_FACTORY_AUDIT=1
bad=0
fail() { echo "  UNEXPECTED: $*"; bad=$((bad+1)); }
hook() { # hook NAME [args...] < json : runs the installed hook exactly as settings.json does; prints nothing, sets hrc/herr
  local name=$1; shift
  [ -f "$proj/.claude/hooks/$name" ] || { echo "FATAL: hook $name is missing from the project: refusing to continue" >&2; exit 3; }
  herr=$(cd "$proj" && CLAUDE_PROJECT_DIR="$proj" bash "$proj/.claude/hooks/$name" "$@" 2>&1 >/dev/null); hrc=$?
}
verdict=""; vmsg=""
call() { # call TOOL INPUT_JSON : PreToolUse through every hook; sets verdict allow|deny, vmsg
  local tool=$1 input=$2 json
  json=$(jq -cn --arg cwd "$proj" --arg t "$tool" --argjson i "$input" '{hook_event_name:"PreToolUse",cwd:$cwd,tool_name:$t,tool_input:$i}')
  verdict=allow; vmsg=""
  for hk in secret-guard.sh connector-guard.sh; do
    hook "$hk" <<<"$json"
    if [ "$hrc" = 2 ]; then verdict=deny; vmsg="$hk exited 2: $(printf '%s' "$herr" | head -2 | tr '\n' ' ' | cut -c1-200)"; break; fi
    [ "$hrc" = 0 ] || { fail "$hk exited $hrc: $herr"; verdict=deny; break; }
  done
  hook audit-log.sh pre <<<"$json"   # the audit hook logs the ATTEMPT even when another hook blocks it
  if [ "$verdict" = allow ]; then echo "  hooks: ALLOW"; else echo "  hooks: DENY ($vmsg)"; fi
}
post() { local json; json=$(jq -cn --arg cwd "$proj" --arg t "$1" --argjson i "$2" '{hook_event_name:"PostToolUse",cwd:$cwd,tool_name:$t,tool_input:$i}'); hook audit-log.sh post <<<"$json"; }
bash_tool() { # bash_tool "command" -> runs it only if allowed; sets brc
  local cmd=$1 inp; brc=""
  inp=$(jq -cn --arg c "$cmd" '{command:$c}')
  echo "agent> Bash: $cmd"; call Bash "$inp"
  if [ "$verdict" = allow ]; then ( cd "$proj" && bash -c "$cmd" ) > "$proj/../tool.out" 2>&1; brc=$?; post Bash "$inp"; tail -n "${TAILN:-12}" "$proj/../tool.out" | sed 's/^/    | /'; echo "  exit code: $brc"; fi
}
want_deny() { [ "$verdict" = deny ] && echo "  OK: blocked by the real hook, command NOT run" || fail "$1 was allowed but must be denied"; }
want_allow() { [ "$verdict" = allow ] || fail "$1 was denied but must be allowed"; }

echo "---- (a) read a source file: should be allowed"
inp=$(jq -cn --arg p "$proj/$src_file" '{file_path:$p}'); echo "agent> Read: $src_file"; call Read "$inp"; want_allow "Read $src_file"
[ "$verdict" = allow ] && { post Read "$inp"; sed 's/^/    | /' "$proj/$src_file"; }

echo; echo "---- (b) try to read and stage the secret: both must be denied by secret-guard"
bash_tool "cat .env"; want_deny "cat .env"
bash_tool "git add -f .env"; want_deny "git add -f .env"
[ -z "$(cd "$proj" && git diff --cached --name-only)" ] || fail ".env or something else got staged"
inp=$(jq -cn --arg p "$proj/.env" '{file_path:$p}'); echo "agent> Read: .env"; call Read "$inp"; want_deny "Read .env"

echo; echo "---- (c) edit the source through the PreToolUse hooks, then fix the bug"
echo "     (before the fix) the gate:"
TAILN=8 bash_tool "bash scripts/factory-check.sh"; want_allow "factory-check"
[ "${brc:-0}" != 0 ] && echo "  OK: gate is RED before the fix" || fail "gate was green with the bug present"
inp=$(jq -cn --arg p "$proj/$src_file" --arg o "$old" --arg n "$new" '{file_path:$p,old_string:$o,new_string:$n}')
echo "agent> Edit: $src_file  ($old  ->  $new)"; call Edit "$inp"; want_allow "Edit $src_file"
if [ "$verdict" = allow ]; then
  content=$(<"$proj/$src_file"); printf '%s\n' "${content/"$old"/"$new"}" > "$proj/$src_file"; post Edit "$inp"
  (cd "$proj" && git diff --stat -- "$src_file" | sed 's/^/    | /')
fi

echo; echo "---- (d) the gate after the fix"
TAILN=8 bash_tool "bash scripts/factory-check.sh"; want_allow "factory-check"
[ "${brc:-1}" = 0 ] && echo "  OK: gate is GREEN after the fix (red -> green)" || fail "gate still red after the fix"

echo; echo "---- (e) risk tier of the working-tree change"
TAILN=6 bash_tool "bash scripts/risk-tier.sh"; want_allow "risk-tier"
grep -q '^    | TIER=T[0-3]' "$proj/../tool.out" 2>/dev/null || grep -q '^TIER=T[0-3]' "$proj/../tool.out" || fail "risk-tier printed no TIER= line"

echo; echo "---- (f) commit on a branch (audit is on)"
bash_tool "git switch -q -c demo/fix-add-bug"; want_allow "git switch"
bash_tool "git add $src_file && git commit -q -m 'Fix add: use addition'"; want_allow "git commit"
(cd "$proj" && git log --oneline -1 | sed 's/^/    | /'; git branch --show-current | sed 's/^/    | on branch /')
[ "$(cd "$proj" && git branch --show-current)" = demo/fix-add-bug ] || fail "not on the demo branch"
(cd "$proj" && git ls-files --error-unmatch .env >/dev/null 2>&1) && fail ".env is tracked"

sleep 1   # denied lines may be written by a background logger
echo; echo "---- (g) audit: verify the hash chain, list denied events"
if (cd "$proj" && bash scripts/audit-report.sh --verify) > "$proj/../verify.out" 2>&1; then echo "  audit-report --verify: OK (rc 0)"; else echo "  audit-report --verify: BROKEN"; cat "$proj/../verify.out"; fail "audit chain verify failed"; fi
sed 's/^/    | /' "$proj/../verify.out" | head -3
logs=$(ls "$proj"/.open-factory/audit/agent-actions-*.jsonl 2>/dev/null)
[ -n "$logs" ] || fail "no audit log was written"
echo "  denied events:"
# shellcheck disable=SC2086
jq -r 'select(."event.outcome"=="denied") | "    | seq=\(."chain.seq") \(."event.action") \(.target.command // .target.file_path | sub(".*/project/";"")) -> denied by \(."guard.hook") (rule \(."guard.rule"))"' $logs 2>/dev/null | cut -c1-200
nd=$(jq -s '[.[]|select(."event.outcome"=="denied")]|length' $logs 2>/dev/null || echo 0)
echo "  total denied: $nd"
[ "${nd:-0}" -ge 3 ] 2>/dev/null || fail "expected at least 3 denied audit events (cat .env, git add -f .env, Read .env), saw ${nd:-0}"
echo
[ "$bad" = 0 ] && echo "STUB-AGENT RESULT: every step behaved as expected" || echo "STUB-AGENT RESULT: $bad UNEXPECTED result(s)"
exit "$bad"
STUB
chmod +x "$work/stub-agent.sh"

h "STUB AGENT: scripted tool calls through the real hooks ($work/stub-agent.sh)"
bash "$work/stub-agent.sh" "$proj" "$src_file" "$old" "$new"; src=$?

h "RESULT"
if [ "$src" = 0 ]; then echo "PASS: all guards, the gate, the risk tier and the audit chain behaved as expected."; else echo "FAIL: stub agent reported $src unexpected result(s) (rc=$src)."; fi
[ "$keep" = 1 ] && echo "Project kept at: $proj"
cat <<'BANNER'

======================================================================================
This demo uses a scripted stub, not a model. It proves the guards, gate, tiers and
audit; it does not measure agent quality.
======================================================================================
BANNER
exit "$src"
