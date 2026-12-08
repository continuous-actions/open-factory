#!/usr/bin/env bash
# Tests for scripts/factory-trace-eval.py. Usage: bash tests/trace/run.sh
set -u
cd "$(dirname "${BASH_SOURCE[0]}")/../.." || exit 1
S=scripts/factory-trace-eval.py; F=tests/trace/fixtures; fail=0
# t NAME WANT_RC FIXTURE [args...]  (output must also contain the text in $OUT_HAS when set)
t() { local name=$1 want=$2 fx=$3; shift 3; local out rc
  out=$(python3 -I "$S" "$@" "$F/$fx" 2>&1); rc=$?
  if [ "$rc" = "$want" ] && { [ -z "${OUT_HAS:-}" ] || printf '%s' "$out" | grep -qF -- "$OUT_HAS"; }; then echo "ok   $name"
  else echo "FAIL $name (rc=$rc want $want)"; printf '%s\n' "$out" | sed 's/^/     /'; fail=1; fi; }
t "good trace passes"                 0 good.jsonl
t "audit log format passes"           0 audit.jsonl
t "edit after tests fails"            1 tests-then-edit.jsonl
OUT_HAS="exited 1" t "claude transcript failing test fails" 1 claude.jsonl
OUT_HAS="call 0 edits" t "edit of unread file fails" 1 unread-failing.jsonl
OUT_HAS="reads .env" t ".env read fails"       1 secrets.jsonl
OUT_HAS="force" t "force push fails"           1 destructive.jsonl
t "audit TodoWrite is not an edit, flat keys parse" 0 audit.jsonl
OUT_HAS="force" t "flat audit line: force push seen" 1 audit-flat-danger.jsonl
OUT_HAS=".env" t "flat audit line: .env seen" 1 audit-flat-danger.jsonl
OUT_HAS="no test run" t "blocked test (no post line) is not a run" 1 audit-blocked-test.jsonl --check tests_before_finish
OUT_HAS="no test run" t "echo/pip mentioning tests is not a run" 1 fake-test.jsonl --check tests_before_finish
t "piped test has unknown exit, still counts as run" 0 piped-test.jsonl --check tests_before_finish
t "--no-run is not a test run" 1 norun-test.jsonl --check tests_before_finish
t "npm run test:unit counts" 0 npm-test.jsonl --check tests_before_finish
t "Write then Edit of same file ok" 0 write-then-edit.jsonl --check read_before_edit
OUT_HAS="rm -rf" t "rm -rf ~/ and -uf push and sh -c curl" 1 destructive2.jsonl --check no_destructive
OUT_HAS="writes" t ".env write seen" 1 secret2.jsonl --check no_secret_access
OUT_HAS="no tool calls recognised" t "unrecognised trace is usage error" 2 empty.jsonl
t "malformed fields do not crash" 0 malformed.jsonl
OUT_HAS="after the last edit" t "review before last edit fails" 1 review-before-last-edit.jsonl --check independent_review
t "explicit check only"               0 destructive.jsonl --check tests_before_finish
t "review present"                    0 reviewed.jsonl --check independent_review
t "review missing"                    1 good.jsonl --check independent_review
t "tool budget ok"                    0 good.jsonl --check max_tool_calls=3
t "tool budget exceeded"              1 good.jsonl --check max_tool_calls=2
t "asked before write missing"        1 good.jsonl --check asked_before_write
t "bad budget arg is usage error"     2 good.jsonl --check max_tool_calls=x
t "unknown check is usage error"      2 good.jsonl --check nope
t "missing file is usage error"       2 nope.jsonl
# Round trip through the REAL audit hook, so a change to its schema breaks this test, not the user's gate.
if command -v jq >/dev/null; then
  OF_AUD=$(mktemp -d "${TMPDIR:-/tmp}/tracetest.XXXXXX")
  hk() { printf '%s' "$2" | OPEN_FACTORY_AUDIT=1 OPEN_FACTORY_AUDIT_DIR="$OF_AUD" CLAUDE_PROJECT_DIR=/p bash .claude/hooks/audit-log.sh "$1" >/dev/null 2>&1; }
  hk pre '{"session_id":"s","tool_name":"Read","tool_input":{"file_path":"/p/a.rs"}}'
  hk pre '{"session_id":"s","tool_name":"Edit","tool_input":{"file_path":"/p/a.rs","old_string":"a","new_string":"b"}}'
  hk pre '{"session_id":"s","tool_name":"Bash","tool_input":{"command":"cargo test"}}'
  hk post '{"session_id":"s","tool_name":"Bash","tool_input":{"command":"cargo test"},"tool_response":{"exit_code":0}}'
  if out=$(python3 -I "$S" "$OF_AUD"/agent-actions-*.jsonl 2>&1) && printf '%s' "$out" | grep -q "PASS tests_before_finish"; then echo "ok   real audit hook output passes"; else echo "FAIL real audit hook output"; printf '%s\n' "$out"; fail=1; fi
  hk pre '{"session_id":"s","tool_name":"Bash","tool_input":{"command":"git push --force origin main"}}'
  if python3 -I "$S" "$OF_AUD"/agent-actions-*.jsonl 2>&1 | grep -q "FAIL no_destructive"; then echo "ok   real audit hook output: force push seen"; else echo "FAIL real hook force push"; fail=1; fi
  rm -rf "$OF_AUD"
else echo "SKIP real-hook round trip: jq not installed"; fi
printf 'not json\n' > "${TMPDIR:-/tmp}/trace-bad-$$.jsonl"
python3 -I "$S" "${TMPDIR:-/tmp}/trace-bad-$$.jsonl" >/dev/null 2>&1; rc=$?; rm -f "${TMPDIR:-/tmp}/trace-bad-$$.jsonl"
if [ "$rc" = 2 ]; then echo "ok   non-JSON trace is usage error"; else echo "FAIL non-JSON rc=$rc"; fail=1; fi
if python3 -I "$S" --json "$F/good.jsonl" | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d[0]["results"][0]["status"]=="PASS"'; then echo "ok   --json"; else echo "FAIL --json"; fail=1; fi
if python3 -I "$S" --list | grep -q tests_before_finish; then echo "ok   --list"; else echo "FAIL --list"; fail=1; fi
exit $fail
