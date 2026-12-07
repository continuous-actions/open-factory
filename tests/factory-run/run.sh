#!/usr/bin/env bash
# Tests scripts/factory-run.sh with stub tool binaries on PATH. No model calls, no network.
set -u
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
T=$(mktemp -d) || exit 1; readonly T; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/repo"
for tool in claude codex gemini; do
cat > "$T/bin/$tool" <<'STUB'
#!/usr/bin/env bash
# stub: record argv (one per line) and stdin, then behave as STUB_MODE says
name=${0##*/}
{ for a in "$@"; do printf '%s\n' "$a"; done; } > "$STUB_DIR/$name.argv"
cat > "$STUB_DIR/$name.stdin"
case "${STUB_MODE:-ok}" in
  sleep) exec sleep 30;;
  fail) echo "boom" >&2; exit 7;;
esac
if [ "$name" = claude ]; then
  printf '%s' '{"type":"result","result":"PLAN: touch a.txt","total_cost_usd":0.25,"num_turns":4,"usage":{"input_tokens":100,"output_tokens":50}}'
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

newrepo() { rm -rf "$T/repo"; mkdir -p "$T/repo"; ( cd "$T/repo" && git init -q -b main && git config user.email t@t && git config user.name t && echo a > f && git add f && git commit -qm init ); rm -f "$T"/*.calls "$T"/*.argv "$T"/*.stdin; }
run() { ( cd "$T/repo" && bash "$SCRIPT" "$@" ); }

newrepo
# --- dry run per tool: prints the command, runs nothing, creates nothing
for tool in claude codex gemini; do
  out=$(run "do the thing" --tool $tool --dry-run 2>&1); rc=$?
  [ $rc = 0 ] && echo "$out" | grep -q "command:  $tool" && [ ! -e "$T/$tool.argv" ] && [ ! -d "$T/repo/.factory" ] && [ "$(git -C "$T/repo" branch --show-current)" = main ]
  check $? "dry-run $tool"
done
out=$(run "x" --tool claude --dry-run 2>&1)
for want in "--max-turns 40" "--max-budget-usd 10" "--permission-mode dontAsk" "--allowedTools" "refs/heads/factory/" "--output-format json"; do
  echo "$out" | grep -qF -- "$want"; check $? "claude command has $want"
done
echo "$out" | grep -q 'pr merge' && bad "claude allowlist has no merge" || ok "claude allowlist has no merge"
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
newrepo
run "x" --tool codex >/dev/null 2>&1; jq -e '.usage.cost_usd==null and (.usage.note|length>0) and .tool=="codex"' "$T"/repo/.factory/runs/*.json >/dev/null; check $? "codex usage null with note"
grep -qx 'exec' "$T/codex.argv" && grep -qx 'workspace-write' "$T/codex.argv"; check $? "codex argv"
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
STUB_MODE=sleep OPEN_FACTORY_RUN_TIMEOUT_SECS=2 run "x" --tool claude >/dev/null 2>&1; rc=$?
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
[ $rc = 0 ] && [ ! -e /tmp/pwn ] && grep -qF '$(touch /tmp/pwn)' "$T/claude.stdin" && ! grep -qF 'touch' "$T/claude.argv"; check $? "hostile task stays data (stdin only)"
grep -qx 5 "$T/claude.argv" && ! grep -q 9999 "$T/claude.argv"; check $? "hostile task cannot change caps"
printf '%s\n' "$hostile" > "$T/task.md"; newrepo
run "$T/task.md" --tool codex >/dev/null 2>&1; [ ! -e /tmp/pwn ] && grep -qF '$(touch /tmp/pwn)' "$T/codex.stdin"; check $? "hostile task file stays data"
newrepo; echo "from stdin \$(touch /tmp/pwn)" | run - --tool gemini >/dev/null 2>&1; [ ! -e /tmp/pwn ] && grep -q "from stdin" "$T/gemini.stdin"; check $? "task from stdin"
rm -f /tmp/pwn

# --- audit log reuse (hook present in the repo; copy it into the temp repo)
newrepo; mkdir -p "$T/repo/.claude/hooks" "$T/audit"; cp "$ROOT/.claude/hooks/audit-log.sh" "$T/repo/.claude/hooks/"
git -C "$T/repo" add -A; git -C "$T/repo" commit -qm hook
OPEN_FACTORY_AUDIT=1 OPEN_FACTORY_AUDIT_DIR="$T/audit" run "x" --tool claude >/dev/null 2>&1
cat "$T"/audit/agent-actions-*.jsonl 2>/dev/null | jq -e -s 'length==2 and .[0]["event.phase"]=="pre" and .[1]["event.phase"]=="post" and .[0].schema=="open-factory.audit/1" and (.[1]["chain.prev"]|length==64) and .[0]["agent.tool"]=="claude-code"' >/dev/null; check $? "audit log gets chained pre/post lines when enabled"
newrepo; mkdir -p "$T/repo/.claude/hooks"; cp "$ROOT/.claude/hooks/audit-log.sh" "$T/repo/.claude/hooks/"; git -C "$T/repo" add -A; git -C "$T/repo" commit -qm hook; rm -rf "$T/audit"
run "x" --tool claude >/dev/null 2>&1; [ ! -d "$T/audit" ]; check $? "no audit lines when disabled"

[ "$fail" = 0 ] && echo "factory-run tests passed" || echo "factory-run tests FAILED"
exit "$fail"
