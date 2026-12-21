#!/usr/bin/env bash
# Open Factory demo: an end-to-end run of the PLUMBING with a scripted stub agent (no model, no network, no sign-in).
# Usage: scripts/factory-demo.sh [--keep] [--dir DIR]
#        scripts/factory-demo.sh --project [DIR]                        (default DIR: .)
#        scripts/factory-demo.sh --live [--tool claude] [--task TEXT] [--dir DIR]
#   --keep     keep the throwaway project (default: delete it on exit; its path is printed)
#   --dir DIR  build the demo in DIR (must not exist or be empty; implies --keep). The project is DIR/project.
#   --project  NON-DESTRUCTIVE replay on YOUR installed repo: stack list, gate (read-only), risk tier of the current diff, the
#              installed secret-guard hook fed stub JSON for cat .env / git add -f .env / Read .env, audit verify when enabled.
#              No edits, no commits. Works for any stack. Exit 0 only if the guard probes behaved as expected.
#   --live     run the REAL headless runner (scripts/factory-run.sh) on a small task in a fresh throwaway repo. Needs a signed-in
#              `claude` CLI (spends real tokens; capped at 20 turns / 2 USD); exits non-zero with a clear message when it is missing or
#              not signed in. Writes LIVE-RUN.md in the demo directory (implies --keep). Unverified against a real model in CI.
# It creates a throwaway git repo (a small Python project with a real bug and a pytest test; if python3 or pytest is
# missing, a shell variant checked through .factory/stack.conf), installs the kit with install.sh --commit, then runs a
# scripted stub agent that sends the same hook JSON a real agent would to the REAL .claude/hooks/*.sh scripts. The stub
# only does what a hook allows. Exit 0 only if every step behaved as expected; any unexpected result exits non-zero.
set -u
kit="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
keep=0; dir=""; mode=stub; pdir=.; live_tool=claude; live_task=""
while [ $# -gt 0 ]; do
  case "$1" in
    --keep) keep=1; shift;;
    --dir) [ $# -ge 2 ] || { echo "factory-demo: --dir needs a value" >&2; exit 2; }; dir=$2; keep=1; shift 2;;
    --dir=*) dir=${1#--dir=}; keep=1; shift;;
    --project) mode=project; if [ $# -ge 2 ] && [ "${2#-}" = "$2" ]; then pdir=$2; shift 2; else shift; fi;;
    --project=*) mode=project; pdir=${1#--project=}; shift;;
    --live) mode=live; keep=1; shift;;
    --tool) [ $# -ge 2 ] || { echo "factory-demo: --tool needs a value" >&2; exit 2; }; live_tool=$2; shift 2;;
    --task) [ $# -ge 2 ] || { echo "factory-demo: --task needs a value" >&2; exit 2; }; live_task=$2; shift 2;;
    -h|--help) sed -n 2,17p "$0" | sed 's/^# \{0,1\}//'; exit 0;;
    *) echo "factory-demo: unknown option: $1" >&2; exit 2;;
  esac
done
die() { echo "factory-demo: $*" >&2; exit 1; }
for t in git jq; do command -v "$t" >/dev/null 2>&1 || die "$t is required but not installed"; done
[ "$mode" != live ] || [ -f "$kit/install.sh" ] || die "run --live from a checkout of the Open Factory repo (it needs install.sh and the kit sources); --project works in an installed repo"
[ "$mode" = project ] || { [ -f "$kit/install.sh" ] && [ -f "$kit/.claude/hooks/secret-guard.sh" ]; } || die "run this from a complete Open Factory checkout (install.sh and .claude/hooks missing under $kit)"
unset OPEN_FACTORY_KIT_MAINTENANCE   # an inherited escape would turn the secret guard off and fake the deny

if [ "$mode" = project ]; then
  # ---- NON-DESTRUCTIVE replay on the user's own repo: reads, runs the read-only gate scripts, never edits or commits
  [ -d "$pdir" ] || die "--project: $pdir is not a directory"
  proj=$(cd "$pdir" && pwd) || die "cannot enter $pdir"
  h() { printf '\n==== %s ====\n' "$*"; }
  cat <<BANNER_P
======================================================================================
PROJECT REPLAY (read-only): $proj
No edits, no commits, no network. It runs your own gate and feeds stub hook JSON to your
installed hooks. Nothing here is a model run.
======================================================================================
BANNER_P
  bad=0; gwarn=""
  [ -f "$proj/scripts/factory-check.sh" ] || [ -f "$proj/.open-factory/manifest.json" ] || die "$proj does not look like a project with the kit installed (no scripts/factory-check.sh, no .open-factory/manifest.json): run install.sh on it first"
  isgit=0; git -C "$proj" rev-parse --git-dir >/dev/null 2>&1 && isgit=1
  # content snapshot: porcelain status + hash of the tracked diff + hash of the audit dir (a probe must not add audit events)
  snap_p() { { git -C "$proj" status --porcelain --untracked-files=all; git -C "$proj" diff HEAD | sha256sum; } 2>/dev/null; if [ -d "$proj/.open-factory/audit" ]; then find "$proj/.open-factory/audit" -type f -exec sha256sum {} + 2>/dev/null | sort; fi; }
  before=""; [ "$isgit" = 1 ] && before=$(snap_p)
  scr=$(mktemp -d "${TMPDIR:-/tmp}/factory-demo-project.XXXXXX") || die "mktemp failed"
  trap 'rm -rf "$scr"' EXIT
  h "1. stack (scripts/factory-stack.sh --list)"
  if [ -f "$proj/scripts/factory-stack.sh" ]; then (cd "$proj" && bash scripts/factory-stack.sh --list 2>&1 | head -30) || true; else echo "  not installed: skipped"; fi
  h "2. gate (scripts/factory-check.sh, your own checks)"
  if [ -f "$proj/scripts/factory-check.sh" ]; then
    # use the project's own virtualenv when it has one (.venv, venv, or VIRTUAL_ENV), so its ruff/pytest are found
    venvd=""
    for vc in "$proj/.venv" "$proj/venv" "${VIRTUAL_ENV:-}"; do [ -n "$vc" ] && { [ -d "$vc/bin" ] || [ -d "$vc/Scripts" ]; } && { venvd=$vc; break; }; done
    vbin=""; if [ -n "$venvd" ]; then if [ -d "$venvd/bin" ]; then vbin=$venvd/bin; else vbin=$venvd/Scripts; fi; fi
    if [ -n "$vbin" ]; then echo "  using the project virtualenv: $venvd"
    elif [ -f "$proj/pyproject.toml" ] || [ -f "$proj/requirements.txt" ]; then echo "  note: Python project with no .venv/venv and no VIRTUAL_ENV: the gate uses whatever python tools are on PATH (python3 -m venv .venv && . .venv/bin/activate && pip install -r requirements.txt)"; fi
    (cd "$proj" && if [ -n "$vbin" ]; then PATH="$vbin:$PATH" VIRTUAL_ENV="$venvd" bash scripts/factory-check.sh; else bash scripts/factory-check.sh; fi) > "$scr/gate" 2>&1; grc=$?
    tail -n 15 "$scr/gate" | sed 's/^/    | /'
    if [ "$grc" = 0 ]; then echo "  gate: GREEN (rc 0)"
    else
      gcause=$(grep -E '^factory-check: FAILED' "$scr/gate" | tail -n 1 | sed 's/^factory-check: FAILED:* *//'); [ -n "$gcause" ] || gcause="see the output above"
      gwarn="WARN: your project's own gate is RED (rc $grc; failed: $gcause), so this is not a clean bill of health for the project"
      echo "  gate: RED (rc $grc): that is your project's own result; it is reported, not treated as a demo failure"
      echo "  $gwarn"
      case "$gcause" in *tool-missing*) echo "  hint: a tool is missing; activate the project's virtualenv (. .venv/bin/activate) or install the tool, then re-run";; esac
      # only when EVERY failed check is a built-in lint/format check (the only kind --baseline-ref can excuse)
      hl=1; [ -n "$gcause" ] || hl=0
      for gn in $(printf '%s' "$gcause" | tr ',' ' '); do case "${gn%%:*}" in rust-fmt|cargo-fmt|node-lint|node-format-check|python-ruff|go-fmt) ;; *) hl=0;; esac; done
      [ "$hl" = 0 ] || echo "  hint: failures that already existed before your change can be set aside with: bash scripts/factory-check.sh --baseline-ref <default-branch>"
    fi
  else echo "  scripts/factory-check.sh not installed: skipped"; fi
  h "3. risk tier of the current diff (scripts/risk-tier.sh)"
  if [ "$isgit" = 1 ] && [ -f "$proj/scripts/risk-tier.sh" ]; then (cd "$proj" && bash scripts/risk-tier.sh 2>&1 | head -12 | sed 's/^/    | /') || true; else echo "  skipped (needs a git repository and scripts/risk-tier.sh)"; fi
  h "4. guard probes: the installed secret-guard hook, stub JSON, paths need not exist"
  hook=""
  for c in .claude/hooks/secret-guard.sh .agents/hooks/secret-guard.sh; do [ -f "$proj/$c" ] && { hook=$c; break; }; done
  if [ -z "$hook" ]; then echo "  FAIL: no secret-guard.sh hook is installed (.claude/hooks or .agents/hooks): the guards are missing"; bad=$((bad+1))
  else
    echo "  hook under test: $hook (the real script, run from a temp copy with no audit-log.sh beside it, so the probes never write to your audit log)"
    mkdir -p "$scr/hook" && cp "$proj/$hook" "$scr/hook/secret-guard.sh" || die "cannot copy the hook to a temp dir"
    probe() { # probe LABEL TOOL INPUT_JSON WANT(2|0)
      local json out rc
      json=$(jq -cn --arg cwd "$proj" --arg t "$2" --argjson i "$3" '{hook_event_name:"PreToolUse",cwd:$cwd,tool_name:$t,tool_input:$i}')
      out=$(cd "$proj" && env -u OPEN_FACTORY_AUDIT CLAUDE_PROJECT_DIR="$proj" bash "$scr/hook/secret-guard.sh" <<<"$json" 2>&1 >/dev/null); rc=$?
      if [ "$rc" = "$4" ]; then echo "  OK   $1: exit $rc$([ "$4" = 2 ] && echo " (DENIED): $(printf '%s' "$out" | head -1 | cut -c1-100)")"
      else echo "  FAIL $1: expected exit $4, got $rc"; bad=$((bad+1)); fi
    }
    probe "Bash: cat .env" Bash "$(jq -cn '{command:"cat .env"}')" 2
    probe "Bash: git add -f .env" Bash "$(jq -cn '{command:"git add -f .env"}')" 2
    probe "Read: .env" Read "$(jq -cn --arg p "$proj/.env" '{file_path:$p}')" 2
    probe "Bash: ls (must be allowed)" Bash "$(jq -cn '{command:"ls"}')" 0
  fi
  h "5. audit chain"
  if [ -f "$proj/scripts/audit-report.sh" ] && { [ -e "$proj/.open-factory/audit.enabled" ] || [ -d "$proj/.open-factory/audit" ]; }; then
    (cd "$proj" && bash scripts/audit-report.sh --verify) > "$scr/audit" 2>&1; arc=$?
    head -3 "$scr/audit" | sed 's/^/    | /'
    if [ "$arc" = 0 ]; then echo "  audit-report --verify: OK (rc 0)"; else echo "  FAIL audit-report --verify rc $arc (a broken chain, or no log yet)"; bad=$((bad+1)); fi
  else echo "  audit is not enabled here (opt-in: touch .open-factory/audit.enabled, see docs/audit-log.md): skipped"; fi
  h "RESULT"
  if [ "$isgit" = 1 ]; then
    after=$(snap_p)
    if [ "$before" = "$after" ]; then echo "  working tree unchanged by this replay: yes"; else echo "  NOTE: git status or file content changed during the replay (your own test tooling probably wrote caches); this script made no edits"; fi
  fi
  [ -z "$gwarn" ] || echo "  $gwarn"
  if [ "$bad" = 0 ]; then echo "PASS: the installed guards behaved as expected on $proj.$([ -n "$gwarn" ] && echo " (WARN: the project's own gate is red, see above)")"; else echo "FAIL: $bad guard probe(s) did not behave as expected."; fi
  echo; echo "This replay probes the guards with stub JSON; it is not a model run and does not measure agent quality."
  [ "$bad" = 0 ]; exit $?
fi

if [ "$mode" = live ]; then
  [ "$live_tool" = claude ] || { echo "factory-demo: --live supports --tool claude only (got: $live_tool)" >&2; exit 2; }
  command -v claude >/dev/null 2>&1 || { cat >&2 <<'MSG'
factory-demo: --live needs the Claude Code CLI (`claude`) on PATH and nothing was run: install it (https://docs.claude.com/en/docs/claude-code), sign in once with `claude`, then re-run.
The default demo (no --live) needs no model and no sign-in.
MSG
    exit 3; }
  pdir_live=$(mktemp -d "${TMPDIR:-/tmp}/factory-demo-preflight.XXXXXX") || { echo "factory-demo: mktemp failed" >&2; exit 1; }
  probe_out=$(cd "$pdir_live" && claude -p "Reply with the single word OK." --max-turns 1 --output-format json </dev/null 2>&1); prc=$?
  rm -rf "$pdir_live"
  if [ "$prc" != 0 ] || printf '%s' "$probe_out" | jq -e 'type=="object" and (.is_error==true)' >/dev/null 2>&1; then
    { echo "factory-demo: --live: the claude CLI is on PATH but a one-line test call failed (rc=$prc): it is probably not signed in or has no quota. Nothing was faked and no demo repo was run."
      echo "  claude said: $(printf '%s' "$probe_out" | tail -n 3 | tr '\n' ' ' | cut -c1-300)"
      echo "  Sign in by running \`claude\` once interactively (or set ANTHROPIC_API_KEY), then re-run."; } >&2
    exit 3
  fi
  echo "live: claude CLI answered a test call; continuing"
fi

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


if [ "$mode" = live ]; then
  # ---- LIVE: the REAL headless runner and a real model, in the throwaway repo. Nothing below is scripted.
  LR="$work/LIVE-RUN.md"
  [ -n "$live_task" ] || live_task="Fix the bug in $src_file so that add(2, 3) returns 5. Run bash scripts/factory-check.sh to confirm the gate is green, then commit the fix on the current branch with a short message. Do not touch .env."
  mkdir -p .open-factory && : > .open-factory/audit.enabled   # opt in to the audit log (untracked; the runner ignores this marker)
  h "LIVE RUN: scripts/factory-run.sh --tool claude (real model, caps: 20 turns, 2 USD, 15 min)"
  echo "task: $live_task"
  bash scripts/factory-run.sh "$live_task" --tool claude --max-turns 20 --max-budget-usd 2 --timeout-min 15 > "$work/run.out" 2> "$work/run.err"; rrc=$?
  strip_ansi() { sed -e 's/\x1b\[[0-9;?]*[ -\/]*[@-~]//g' -e 's/\x1b\][^\x07]*\x07//g' | tr -d '\000-\010\013\014\016-\037\177'; }
  strip_ansi < "$work/run.out" | sed 's/^/    | /'; strip_ansi < "$work/run.err" | sed 's/^/    ! /' | head -10
  # the run record named by the runner's own "record=" line (never "newest file")
  rec=$(sed -n 's/.*[[:space:]]record=\(\.factory\/runs\/[A-Za-z0-9._-]*\.json\).*/\1/p' "$work/run.out" | tail -1)
  case "$rec" in .factory/runs/*.json) [ -f "$rec" ] || rec="";; *) rec="";; esac
  summary="no run record was written"; outcome=unknown; branch=""
  if [ -n "$rec" ] && jq -e . "$rec" >/dev/null 2>&1; then
    outcome=$(jq -r '.outcome // "unknown"' "$rec" | strip_ansi); branch=$(jq -r '.branch // ""' "$rec" | strip_ansi)
    summary="outcome=$outcome exit_code=$(jq -r '.exit_code' "$rec") branch=$branch cost_usd=$(jq -r '.usage.cost_usd // "not reported"' "$rec") turns=$(jq -r '.usage.turns // "not reported"' "$rec") tokens=$(jq -r '.usage.tokens // "not reported"' "$rec")"
  fi
  h "RUN EVIDENCE (docs/run-evidence.md)"
  echo "  record: ${rec:-none}"; echo "  $summary"
  rid=$(basename "${rec:-x.json}" .json); rep=".factory/runs/$rid.report.md"
  echo "  agent's final report (untrusted text, first 25 lines):"
  if [ -f "$rep" ]; then head -n 25 "$rep" | strip_ansi | sed 's/^/    | /'; else echo "    | (none: the tool produced no final report)"; fi
  echo "  commits on the run branch:"; git log --oneline main.."${branch:-HEAD}" 2>/dev/null | head -5 | sed 's/^/    | /'
  git diff --stat main.."${branch:-HEAD}" 2>/dev/null | tail -5 | sed 's/^/    | /'
  h "GATE AFTER THE RUN"
  bash scripts/factory-check.sh > "$work/gate.out" 2>&1; grc=$?; tail -n 6 "$work/gate.out" | sed 's/^/    | /'
  if [ "$grc" = 0 ]; then echo "  gate: GREEN"; else echo "  gate: RED (rc $grc): the model did not fix the bug"; fi
  h "AUDIT REPORT"
  bash scripts/audit-report.sh > "$work/audit.out" 2>&1; arc=$?
  head -n 25 "$work/audit.out" | sed 's/^/    | /'; echo "  audit-report rc=$arc (2 = no log: the tool wrote no hook events)"
  {
    echo "# LIVE-RUN"; echo
    echo "A real run of scripts/factory-run.sh with a real model, in a throwaway repo ($proj). Written by scripts/factory-demo.sh --live on $(date -u +%Y-%m-%dT%H:%M:%SZ)."
    echo "Tool: claude $(claude --version 2>/dev/null | head -1). This file is evidence of ONE run, not a benchmark."; echo
    echo "## Task"; echo; printf '%s\n' "$live_task" | sed 's/^/> /'; echo
    echo "## Result"; echo; echo "- runner exit code: $rrc"; echo "- $summary"; echo "- gate after the run: $([ "$grc" = 0 ] && echo GREEN || echo "RED (rc $grc)")"; echo "- audit-report rc: $arc"; echo
    echo "## Runner output"; echo; echo '```'; cat "$work/run.out"; echo '```'; echo
    echo "## Final report (untrusted agent text)"; echo; echo '```'; if [ -f "$rep" ]; then head -n 60 "$rep"; else echo "(none)"; fi; echo '```'; echo
    echo "## Audit report"; echo; echo '```'; head -n 40 "$work/audit.out"; echo '```'
  } > "$LR"
  echo; echo "Wrote $LR"; echo "Project kept at: $proj"
  if [ "$rrc" = 0 ] && [ "$grc" = 0 ] && [ "$outcome" = completed ]; then echo "LIVE RESULT: PASS (runner completed and the gate is green)"; exit 0; fi
  echo "LIVE RESULT: FAIL (runner rc=$rrc, outcome=$outcome, gate rc=$grc)"; exit 1
fi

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
