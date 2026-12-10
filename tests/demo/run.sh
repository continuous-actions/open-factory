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
echo "demo tests: $pass passed, $fail failed"
[ "$fail" = 0 ]
