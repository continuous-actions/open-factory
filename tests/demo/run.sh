#!/usr/bin/env bash
# Runs scripts/factory-demo.sh (the scripted-stub end-to-end demo) in a temp dir and asserts the key transcript lines.
# Usage: bash tests/demo/run.sh   (honest scope: proves guards, gate, tiers, audit plumbing; no model is involved)
set -u
cd "$(dirname "${BASH_SOURCE[0]}")/../.." || exit 1
kit=$PWD; pass=0; fail=0
T=$(mktemp -d) || exit 1; trap 'rm -rf "$T"' EXIT
ok() { pass=$((pass+1)); echo "ok   $1"; }
bad() { fail=$((fail+1)); echo "FAIL $1"; }
has() { grep -Eq -- "$2" "$1"; }

for variant in auto shell; do
  out="$T/out-$variant"
  if [ "$variant" = shell ]; then OPEN_FACTORY_DEMO_VARIANT=shell bash "$kit/scripts/factory-demo.sh" --dir "$T/shell" >"$out" 2>&1; rc=$?
  else bash "$kit/scripts/factory-demo.sh" --dir "$T/auto" >"$out" 2>&1; rc=$?; fi
  [ "$rc" = 0 ] && ok "$variant: demo exits 0" || { bad "$variant: demo exits 0 (rc=$rc)"; tail -20 "$out"; }
  has "$out" 'cat \.env' && has "$out" 'hooks: DENY \(secret-guard\.sh exited 2' && ok "$variant: cat .env denied by secret-guard (rc 2)" || bad "$variant: cat .env denied"
  [ "$(grep -c 'hooks: DENY (secret-guard.sh exited 2' "$out")" = 3 ] && ok "$variant: exactly 3 denies (cat .env, git add -f .env, Read .env)" || bad "$variant: three denies"
  has "$out" 'gate is RED before the fix' && has "$out" 'gate is GREEN after the fix \(red -> green\)' && ok "$variant: gate red then green" || bad "$variant: red -> green"
  has "$out" 'TIER=T[0-2]' && ok "$variant: risk tier printed" || bad "$variant: risk tier"
  has "$out" 'audit-report --verify: OK \(rc 0\)' && has "$out" 'chain intact' && ok "$variant: audit --verify ok" || bad "$variant: audit verify"
  has "$out" 'total denied: 3' && ok "$variant: 3 denied events in the audit log" || bad "$variant: denied events in log"
  has "$out" 'This demo uses a scripted stub, not a model\. It proves the guards, gate, tiers and' && ok "$variant: honesty banner" || bad "$variant: banner"
  [ -z "$(git -C "$T/$variant/project" ls-files .env)" ] && [ "$(git -C "$T/$variant/project" log --format=%s | head -1)" = "Fix add: use addition" ] && ok "$variant: .env never tracked, fix committed" || bad "$variant: repo state"
done

# the deny must come from the real hook: with the hook missing the demo must fail, not pass
cp -R "$kit" "$T/kit2" 2>/dev/null; rm -rf "$T/kit2/.git" "$T/kit2/.claude/hooks/secret-guard.sh"
bash "$T/kit2/scripts/factory-demo.sh" --dir "$T/nohook" >"$T/out-nohook" 2>&1; rc=$?
[ "$rc" != 0 ] && ok "missing secret-guard hook: demo fails (rc=$rc)" || bad "missing hook must fail the demo"
# a hook that never blocks must also fail it (a fake pass is impossible)
cp -R "$kit" "$T/kit3" 2>/dev/null; rm -rf "$T/kit3/.git"; printf '#!/usr/bin/env bash\nexit 0\n' > "$T/kit3/.claude/hooks/secret-guard.sh"
bash "$T/kit3/scripts/factory-demo.sh" --dir "$T/noblock" >"$T/out-noblock" 2>&1; rc=$?
{ [ "$rc" != 0 ] && has "$T/out-noblock" 'UNEXPECTED'; } && ok "hook that allows everything: demo fails" || bad "allow-all hook must fail the demo (rc=$rc)"

# ---- --project: non-destructive replay on an already installed repo (reuses the kept demo projects above)
snap() { { git -C "$1" rev-parse HEAD; git -C "$1" status --porcelain --untracked-files=all; git -C "$1" diff HEAD; git -C "$1" branch -a; [ -d "$1/.open-factory/audit" ] && find "$1/.open-factory/audit" -type f -exec sha256sum {} + | sed "s#$1##" | sort; } 2>&1 | sha256sum | cut -d' ' -f1; }
for variant in auto shell; do
  P="$T/$variant/project"; s0=$(snap "$P"); out="$T/proj-$variant"
  bash "$kit/scripts/factory-demo.sh" --project "$P" >"$out" 2>&1; rc=$?
  [ "$rc" = 0 ] && has "$out" 'PASS: the installed guards behaved' && ok "project($variant): replay passes on the installed repo" || { bad "project($variant): replay passes (rc=$rc)"; tail -20 "$out"; }
  [ "$(grep -c 'DENIED' "$out")" = 3 ] && has "$out" 'OK   Bash: ls \(must be allowed\): exit 0' && ok "project($variant): 3 deny probes + 1 allow probe via the real hook" || bad "project($variant): probes"
  has "$out" 'PROJECT REPLAY \(read-only\)' && has "$out" 'not a model run' && ok "project($variant): banner" || bad "project($variant): banner"
  [ "$(snap "$P")" = "$s0" ] && ok "project($variant): no edits, no commits (HEAD, status, branches identical)" || bad "project($variant): repo changed"
  has "$out" 'audit-report --verify: OK \(rc 0\)' && ok "project($variant): audit verified when enabled" || bad "project($variant): audit verify"
done
# M5/L8: audit enabled + existing log: probes add no events; content edits to a tracked file are detected
cp -R "$T/shell/project" "$T/aud"; mkdir -p "$T/aud/.open-factory"; : > "$T/aud/.open-factory/audit.enabled"
( cd "$T/aud" && echo '{}' | CLAUDE_PROJECT_DIR="$T/aud" bash .claude/hooks/audit-log.sh pre ) >/dev/null 2>&1
a0=$(find "$T/aud/.open-factory/audit" -type f -exec sha256sum {} + 2>/dev/null | sort); s0=$(snap "$T/aud")
bash "$kit/scripts/factory-demo.sh" --project "$T/aud" >"$T/out-aud" 2>&1; rc=$?
a1=$(find "$T/aud/.open-factory/audit" -type f -exec sha256sum {} + 2>/dev/null | sort)
{ [ "$rc" = 0 ] && [ -n "$a0" ] && [ "$a0" = "$a1" ] && [ "$(snap "$T/aud")" = "$s0" ]; } && ok "project: audit-enabled repo, the audit log is byte-identical after the probes" || bad "project: audit log changed (rc=$rc)"
# default dir is the current directory; a RED gate is reported but is the project's own result
cp -R "$T/shell/project" "$T/red"; printf '#!/usr/bin/env bash\nexit 1\n' > "$T/red/test.sh"; s0=$(snap "$T/red")
( cd "$T/red" && bash "$kit/scripts/factory-demo.sh" --project >"$T/out-red" 2>&1 ); rc=$?
[ "$rc" = 0 ] && has "$T/out-red" 'gate: RED' && [ "$(snap "$T/red")" = "$s0" ] && ok "project: default DIR is '.', a red gate is reported, nothing changed" || { bad "project red gate (rc=$rc)"; tail -15 "$T/out-red"; }
# missing guard hook, allow-all hook, no kit, not a directory: all fail
has "$T/out-red" 'WARN: your project.s own gate is RED' && has "$T/out-red" 'PASS: the installed guards behaved.*WARN' && ok "project: red gate prints a WARN naming the cause, and the final PASS line carries it" || { bad "project red gate WARN"; tail -15 "$T/out-red"; }
# L8: the --baseline-ref hint only when every failed check is lint/format; never for a red test
! has "$T/out-red" 'baseline-ref' && ok "project: no --baseline-ref hint when the failed check is a test" || bad "project: baseline hint shown for a non-lint failure"
cp -R "$T/shell/project" "$T/lintred"; rm -f "$T/lintred/test.sh" "$T/lintred/.factory/stack.conf"; printf '{"scripts":{"lint":"x"}}\n' > "$T/lintred/package.json"; : > "$T/lintred/package-lock.json"
mkdir -p "$T/npmstub"; printf '#!/bin/bash\necho "src/a.js:1:1: error stub"; exit 1\n' > "$T/npmstub/npm"; chmod +x "$T/npmstub/npm"
( cd "$T/lintred" && PATH="$T/npmstub:$PATH" bash "$kit/scripts/factory-demo.sh" --project >"$T/out-lintred" 2>&1 )
has "$T/out-lintred" 'failed: node-lint' && has "$T/out-lintred" 'hint: failures that already existed.*--baseline-ref' && ok "project: lint-only red gate gets the --baseline-ref hint" || { bad "project: lint-only hint"; grep -n "FAILED\|hint" "$T/out-lintred"; }
# R6 #3: the project's own virtualenv is used when present (.venv/bin on PATH, VIRTUAL_ENV set)
cp -R "$T/shell/project" "$T/venvp"; mkdir -p "$T/venvp/.venv/bin" "$T/venvp/.factory"
printf '#!/usr/bin/env bash\n[ "${VIRTUAL_ENV:-}" = "$(dirname "$(dirname "$0")")" ] && exit 0; exit 1\n' > "$T/venvp/.venv/bin/vtool"; chmod +x "$T/venvp/.venv/bin/vtool"
printf 'venv-tool=vtool\n' >> "$T/venvp/.factory/stack.conf"
bash "$kit/scripts/factory-demo.sh" --project "$T/venvp" >"$T/out-venv" 2>&1; rc=$?
has "$T/out-venv" 'using the project virtualenv' && has "$T/out-venv" 'gate: GREEN' && ok "project: .venv is used for the gate" || { bad "project venv (rc=$rc)"; tail -15 "$T/out-venv"; }
env -u VIRTUAL_ENV bash -c 'rm -rf "$1/.venv/bin/vtool"; mv "$1/.venv" "$1/elsewhere"' _ "$T/venvp"
VIRTUAL_ENV="$T/venvp/elsewhere" bash "$kit/scripts/factory-demo.sh" --project "$T/venvp" >"$T/out-venv2" 2>&1
has "$T/out-venv2" 'using the project virtualenv: .*elsewhere' && ok "project: VIRTUAL_ENV is honoured" || bad "project VIRTUAL_ENV not honoured"
cp -R "$T/shell/project" "$T/nohook2"; rm -f "$T/nohook2/.claude/hooks/secret-guard.sh"
bash "$kit/scripts/factory-demo.sh" --project "$T/nohook2" >"$T/out-nh2" 2>&1; rc=$?
[ "$rc" != 0 ] && has "$T/out-nh2" 'no secret-guard.sh hook is installed' && ok "project: missing hook fails" || bad "project: missing hook (rc=$rc)"
cp -R "$T/shell/project" "$T/allow2"; printf '#!/usr/bin/env bash\nexit 0\n' > "$T/allow2/.claude/hooks/secret-guard.sh"
bash "$kit/scripts/factory-demo.sh" --project "$T/allow2" >"$T/out-al2" 2>&1; rc=$?
[ "$rc" != 0 ] && has "$T/out-al2" 'FAIL Bash: cat \.env: expected exit 2' && ok "project: allow-all hook fails (no fake pass)" || bad "project: allow-all hook (rc=$rc)"
mkdir "$T/plain"; bash "$kit/scripts/factory-demo.sh" --project "$T/plain" >"$T/out-pl" 2>&1; rc=$?
[ "$rc" != 0 ] && has "$T/out-pl" 'does not look like a project with the kit installed' && ok "project: dir without the kit fails clearly" || bad "project: no kit (rc=$rc)"
bash "$kit/scripts/factory-demo.sh" --project "$T/nope" >"$T/out-nd" 2>&1; rc=$?
[ "$rc" != 0 ] && ok "project: missing dir fails" || bad "project: missing dir"
# the demo script ships with the kit
grep -q 'scripts/factory-demo.sh' "$kit/install.sh" && [ -f "$T/auto/project/scripts/factory-demo.sh" ] && ok "installer installs factory-demo.sh into projects" || bad "factory-demo.sh not installed"

# ---- --live: stub claude on PATH (a real model is NOT involved; real-model use is UNVERIFIED in CI, see docs/demo.md)
mkdir -p "$T/bin"
cat > "$T/bin/claude" <<'STUB'
#!/usr/bin/env bash
[ "${1:-}" = --version ] && { echo "9.9.9 (stub)"; exit 0; }
if [ "${STUB_CLAUDE_MODE:-ok}" = noauth ]; then echo '{"type":"result","is_error":true,"result":"Invalid API key. Please run /login"}'; exit 1; fi
if [ "${1:-}" = -p ] && [ "${2:-}" = "Reply with the single word OK." ]; then pwd > "${STUB_CLAUDE_PWD:-/dev/null}"; echo '{"type":"result","is_error":false,"result":"OK","total_cost_usd":0.001,"num_turns":1,"usage":{"input_tokens":5,"output_tokens":2}}'; exit 0; fi
cat > "${STUB_CLAUDE_LOG:-/dev/null}"   # the task arrives on stdin
if [ "${STUB_CLAUDE_MODE:-ok}" = nofix ]; then :; else
  if [ -f calc.py ]; then sed -i 's/a - b/a + b/' calc.py; git add calc.py; else sed -i 's/\$1 - \$2/$1 + $2/' calc.sh; git add calc.sh; fi
  git commit -q -m "Fix add (stub claude)"
fi
printf '%s' '{"type":"result","is_error":false,"result":"Fixed add.\n\nHarness problems:\n- none","total_cost_usd":0.1234,"num_turns":3,"usage":{"input_tokens":1000,"output_tokens":200}}'
STUB
chmod +x "$T/bin/claude"
for variant in auto shell; do
  out="$T/live-$variant"
  if [ "$variant" = shell ]; then env PATH="$T/bin:$PATH" STUB_CLAUDE_PWD="$T/pwd-$variant" OPEN_FACTORY_DEMO_VARIANT=shell STUB_CLAUDE_LOG="$T/task-$variant.txt" bash "$kit/scripts/factory-demo.sh" --live --dir "$T/l-$variant" --task "Fix add please" >"$out" 2>&1; rc=$?
  else env PATH="$T/bin:$PATH" STUB_CLAUDE_LOG="$T/task-$variant.txt" bash "$kit/scripts/factory-demo.sh" --live --dir "$T/l-$variant" >"$out" 2>&1; rc=$?; fi
  [ "$rc" = 0 ] && has "$out" 'LIVE RESULT: PASS' && ok "live($variant): stub claude through the real runner exits 0" || { bad "live($variant): rc=$rc"; tail -25 "$out"; }
  has "$out" 'outcome=completed' && has "$out" 'cost_usd=0\.1234 turns=3' && ok "live($variant): run record cost and turns printed" || bad "live($variant): usage"
  has "$out" 'gate: GREEN' && has "$out" 'AUDIT REPORT' && has "$out" 'Fixed add\.' && ok "live($variant): report, gate and audit sections printed" || bad "live($variant): sections"
  L="$T/l-$variant/LIVE-RUN.md"
  [ -f "$L" ] && grep -q '^# LIVE-RUN' "$L" && grep -q 'cost_usd=0.1234' "$L" && grep -q '9.9.9 (stub)' "$L" && ok "live($variant): LIVE-RUN.md written" || bad "live($variant): LIVE-RUN.md"
done
pp=$(cat "$T/pwd-shell" 2>/dev/null)
{ [ -n "$pp" ] && [ "$pp" != "$kit" ] && [ "$pp" != "$PWD" ] && [ ! -e "$pp" ]; } && ok "live: preflight claude ran in a fresh temp dir (removed after), not the caller's cwd" || bad "live: preflight cwd ($pp)"
grep -q 'Fix add please' "$T/task-shell.txt" && ok "live: --task text reaches claude on stdin" || bad "live: --task"
# L7: ANSI in the agent report is stripped, the record comes from the runner's own record= line
sed 's/Fixed add\\.\\n/\\u001b[31mFixed add\\u001b[0m.\\n/' "$T/bin/claude" > "$T/bin2claude" 2>/dev/null; mkdir -p "$T/bin2"; mv "$T/bin2claude" "$T/bin2/claude"; chmod +x "$T/bin2/claude"
env PATH="$T/bin2:$PATH" bash "$kit/scripts/factory-demo.sh" --live --dir "$T/l-ansi" >"$T/live-ansi" 2>&1; rc=$?
{ [ "$rc" = 0 ] && ! grep -q $'\033' "$T/live-ansi" && has "$T/live-ansi" 'Fixed add\.'; } && ok "live: ANSI escapes stripped from the printed agent report" || bad "live: ansi (rc=$rc esc=$(grep -c $'\033' "$T/live-ansi"))"
env PATH="$T/bin:$PATH" STUB_CLAUDE_MODE=nofix bash "$kit/scripts/factory-demo.sh" --live --dir "$T/l-nofix" >"$T/live-nofix" 2>&1; rc=$?
[ "$rc" != 0 ] && has "$T/live-nofix" 'gate: RED' && has "$T/live-nofix" 'LIVE RESULT: FAIL' && ok "live: a model that fixes nothing is reported as FAIL, not faked" || bad "live: nofix (rc=$rc)"
env PATH="$T/bin:$PATH" STUB_CLAUDE_MODE=noauth bash "$kit/scripts/factory-demo.sh" --live --dir "$T/l-noauth" >"$T/live-noauth" 2>&1; rc=$?
{ [ "$rc" != 0 ] && has "$T/live-noauth" 'not signed in' && [ ! -e "$T/l-noauth/project" ]; } && ok "live: failed auth exits non-zero with a clear message, no demo repo run" || bad "live: noauth (rc=$rc)"
NP="$(dirname "$(command -v jq)"):$(dirname "$(command -v git)"):/usr/bin:/bin"
if PATH="$NP" command -v claude >/dev/null 2>&1; then echo "skip live: missing-claude test (a real claude is on the minimal PATH)"
else
  env PATH="$NP" "$(command -v bash)" "$kit/scripts/factory-demo.sh" --live --dir "$T/l-noclaude" >"$T/live-noclaude" 2>&1; rc=$?
  { [ "$rc" != 0 ] && has "$T/live-noclaude" 'needs the Claude Code CLI' && [ ! -e "$T/l-noclaude/project" ]; } && ok "live: missing claude exits non-zero with a clear message" || bad "live: no claude (rc=$rc)"
fi
bash "$kit/scripts/factory-demo.sh" --live --tool codex >"$T/live-codex" 2>&1; rc=$?
[ "$rc" = 2 ] && ok "live: unsupported --tool is refused" || bad "live: --tool codex (rc=$rc)"
# live from an installed project (scripts copied without install.sh): clear message, not "hooks missing"
mkdir -p "$T/inst/scripts"; cp "$kit/scripts/factory-demo.sh" "$T/inst/scripts/"
bash "$T/inst/scripts/factory-demo.sh" --live >"$T/live-inst" 2>&1; rc=$?
{ [ "$rc" != 0 ] && has "$T/live-inst" 'run --live from a checkout of the Open Factory repo \(it needs install.sh and the kit sources\); --project works in an installed repo' && ! has "$T/live-inst" 'hooks missing'; } && ok "live: from an installed project the error says to use a checkout, not 'hooks missing'" || bad "live: installed-project message (rc=$rc)"
echo "demo tests: $pass passed, $fail failed"
[ "$fail" = 0 ]
