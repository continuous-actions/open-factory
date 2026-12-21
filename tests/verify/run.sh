#!/usr/bin/env bash
# Tests for scripts/factory-verify.py (plan-check and receipts) and the plans step in factory-check.sh.
# Usage: bash tests/verify/run.sh. Fresh git repos in a temp dir; no network.
set -u
cd "$(dirname "${BASH_SOURCE[0]}")/../.." || exit 1
repo=$(pwd); V="$repo/scripts/factory-verify.py"; fail=0
tmp=$(mktemp -d); trap 'chmod -R u+rwx "$tmp" 2>/dev/null; rm -rf "$tmp"' EXIT
export GIT_CONFIG_NOSYSTEM=1 HOME="$tmp/home" GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
mkdir -p "$HOME"
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; [ -n "${2:-}" ] && printf '%s\n' "$2" | sed 's/^/     /'; fail=1; }
# t NAME WANT_RC OUT_HAS RC OUT  (OUT_HAS may be empty)
t() { if [ "$4" = "$2" ] && { [ -z "$3" ] || printf '%s' "$5" | grep -qF -- "$3"; }; then ok "$1"; else bad "$1 (rc=$4 want $2, want text: $3)" "$5"; fi; }
fv() { python3 -I "$V" "$@" 2>&1; }
newrepo() { local d="$tmp/$1"; rm -rf "$d"; mkdir -p "$d"; git -C "$d" init -q; git -C "$d" config commit.gpgsign false; echo "$d"; }
commit() { git -C "$1" add -A && git -C "$1" commit -qm x; }
# plan FILE STATUS, then scenario headings (one per argument) on stdin-free args
plan() { local f=$1 st=$2; shift 2; mkdir -p "$(dirname "$f")"
  { printf '# Plan: test\n\nStatus: %s\n\n## Goal\n\nA goal.\n\n## Glossary\n\n- **Receipt**: a record of a run. _Avoid_: proof, hash of the commit\n\n## Scenarios\n\n' "$st"
    for s in "$@"; do printf '### %s\nGiven a thing\nWhen it runs\nThen it works\n\n' "$s"; done
    printf '## Out of scope\n\n- Nothing.\n'; } > "$f"; }

# ---------------------------------------------------------------- plan-check
r=$(newrepo plans); mkdir -p "$r/tests"; printf '#!/bin/sh\n# case-a\n' > "$r/tests/t.sh"
plan "$r/docs/plans/a.md" draft "Accepts a plan @test(tests/t.sh::case-a)" "Later work @planned" "Not wanted @refuted(users never asked)"
out=$(cd "$r" && fv plan-check); t plan-ok 0 "pass docs/plans/a.md" $? "$out"
out=$(fv plan-check --root "$r"); t "plan-ok with --root from elsewhere" 0 "pass docs/plans/a.md" $? "$out"
out=$(cd "$r" && fv plan-check docs/plans/a.md); t "plan-ok explicit file" 0 "pass docs/plans/a.md" $? "$out"
e=$(newrepo empty); out=$(cd "$e" && fv plan-check); t "no plans" 0 "no plans" $? "$out"

plan "$r/docs/plans/b.md" ready "Finds the test @test(tests/t.sh::no-such-case)"
out=$(cd "$r" && fv plan-check docs/plans/b.md); t plan-missing-test 1 "Finds the test" $? "$out"
t "plan-missing-test names the case" 1 "no-such-case is not in tests/t.sh" 1 "$out"
plan "$r/docs/plans/b2.md" ready "Finds the file @test(tests/gone.sh::case-a)"
out=$(cd "$r" && fv plan-check docs/plans/b2.md); t "plan-missing-test file absent" 1 "tests/gone.sh does not exist" $? "$out"
plan "$r/docs/plans/b3.md" ready "No separator @test(tests/t.sh)"
out=$(cd "$r" && fv plan-check docs/plans/b3.md); t "plan @test without ::" 1 "needs PATH::NAME" $? "$out"
out=$(cd "$r" && fv plan-check); t "plan-check over the folder fails on one bad file" 1 "fail docs/plans/b.md" $? "$out"
rm -f "$r"/docs/plans/b*.md

plan "$r/docs/plans/c.md" built "Shipped part @test(tests/t.sh::case-a)" "Still to do @planned"
out=$(cd "$r" && fv plan-check docs/plans/c.md); t plan-built-planned 1 "still @planned but Status is built" $? "$out"
plan "$r/docs/plans/c.md" shipped "Still to do @planned"
out=$(cd "$r" && fv plan-check docs/plans/c.md); t "plan-shipped-planned" 1 "Status is shipped" $? "$out"
plan "$r/docs/plans/c.md" built "Shipped part @test(tests/t.sh::case-a)" "Dropped @refuted(not needed)"
out=$(cd "$r" && fv plan-check docs/plans/c.md); t "plan built with no planned passes" 0 "pass" $? "$out"

plan "$r/docs/plans/c.md" done "x @planned"
out=$(cd "$r" && fv plan-check docs/plans/c.md); t plan-bad-status 1 "Status 'done' is not one of" $? "$out"
plan "$r/docs/plans/c.md" draft "x @planned"; sed -i.bak '/^Status:/d' "$r/docs/plans/c.md"
out=$(cd "$r" && fv plan-check docs/plans/c.md); t plan-no-status 1 "no 'Status:' line" $? "$out"
plan "$r/docs/plans/c.md" draft "x @planned"; sed -i.bak 's/^## Out of scope$/## Not doing/' "$r/docs/plans/c.md"
out=$(cd "$r" && fv plan-check docs/plans/c.md); t plan-missing-heading 1 "missing heading '## Out of scope'" $? "$out"
plan "$r/docs/plans/c.md" draft "x @planned"; sed -i.bak 's/^## Glossary$/## Words/' "$r/docs/plans/c.md"
out=$(cd "$r" && fv plan-check docs/plans/c.md); t "plan-missing-heading glossary" 1 "missing heading '## Glossary'" $? "$out"
printf '# P\n\nStatus: draft\n\n```\n## Goal\n## Glossary\n## Scenarios\n## Out of scope\n```\n' > "$r/docs/plans/c.md"
out=$(cd "$r" && fv plan-check docs/plans/c.md); t "headings inside code fences do not count" 1 "missing heading '## Goal'" $? "$out"

plan "$r/docs/plans/c.md" draft "No tag at all"
out=$(cd "$r" && fv plan-check docs/plans/c.md); t plan-zero-tags 1 "has 0 evidence tags" $? "$out"
plan "$r/docs/plans/c.md" draft "Two tags @planned @refuted(why)"
out=$(cd "$r" && fv plan-check docs/plans/c.md); t plan-two-tags 1 "has 2 evidence tags" $? "$out"
plan "$r/docs/plans/c.md" draft "Tag in the middle @planned and more"
out=$(cd "$r" && fv plan-check docs/plans/c.md); t plan-tag-not-last 1 "must end the heading" $? "$out"
plan "$r/docs/plans/c.md" draft "Empty reason @refuted()"
out=$(cd "$r" && fv plan-check docs/plans/c.md); t plan-refuted-empty 1 "@refuted needs an argument" $? "$out"
plan "$r/docs/plans/c.md" draft
out=$(cd "$r" && fv plan-check docs/plans/c.md); t plan-no-scenarios 1 "no scenarios" $? "$out"
plan "$r/docs/plans/c.md" draft "Bad receipt name @receipt(../x)"
out=$(cd "$r" && fv plan-check docs/plans/c.md); t plan-receipt-bad-name 1 "invalid receipt name" $? "$out"

plan "$r/docs/plans/c.md" draft "The Proof holds @planned"
out=$(cd "$r" && fv plan-check docs/plans/c.md); t plan-avoided-word 1 "'proof', which the glossary entry Receipt says to avoid" $? "$out"
plan "$r/docs/plans/c.md" draft "Compare the hash of  the commit @planned"
out=$(cd "$r" && fv plan-check docs/plans/c.md); t "plan-avoided-phrase" 1 "'hash of the commit'" $? "$out"
plan "$r/docs/plans/c.md" draft "Proofs and proofreading are other words @planned"
out=$(cd "$r" && fv plan-check docs/plans/c.md); t "plan avoided word is whole-word only" 0 "pass" $? "$out"
plan "$r/docs/plans/c.md" draft 'Runs `proof` in code @planned'
out=$(cd "$r" && fv plan-check docs/plans/c.md); t "plan avoided word inside code is not prose" 0 "pass" $? "$out"

plan "$r/docs/plans/c.md" draft "Escapes @test(../x.sh::a)"
out=$(cd "$r" && fv plan-check docs/plans/c.md); t plan-path-escape 1 "must be relative to the root and stay inside it" $? "$out"
plan "$r/docs/plans/c.md" draft "Absolute @test(/etc/hostname::a)"
out=$(cd "$r" && fv plan-check docs/plans/c.md); t plan-path-absolute 1 "must be relative" $? "$out"
mkdir -p "$tmp/outside"; printf 'secret-case\n' > "$tmp/outside/s.sh"; ln -s "$tmp/outside" "$r/tests/link"
plan "$r/docs/plans/c.md" draft "Symlink out @test(tests/link/s.sh::secret-case)"
out=$(cd "$r" && fv plan-check docs/plans/c.md); t plan-path-symlink-escape 1 "leaves the root" $? "$out"
rm -f "$r/tests/link" "$r"/docs/plans/*.bak

printf 'Status: draft\n\xff\xfe bad bytes\n' > "$r/docs/plans/u.md"
out=$(cd "$r" && fv plan-check docs/plans/u.md); t plan-unreadable 2 "unchecked docs/plans/u.md: not UTF-8" $? "$out"
out=$(cd "$r" && fv plan-check docs/plans/nope.md); t "plan missing file is unchecked" 2 "unchecked docs/plans/nope.md" $? "$out"
plan "$r/docs/plans/c.md" bogus "x @planned"
out=$(cd "$r" && fv plan-check docs/plans/u.md docs/plans/c.md); t "fail beats unchecked" 1 "unchecked docs/plans/u.md" $? "$out"
rm -f "$r/docs/plans/u.md" "$r/docs/plans/c.md"

# @receipt in a built plan must pass now; in a draft it is not checked
plan "$r/docs/plans/d.md" draft "Gate passes @receipt(gate)"
out=$(cd "$r" && fv plan-check docs/plans/d.md); t "plan draft receipt not checked" 0 "pass" $? "$out"
plan "$r/docs/plans/d.md" built "Gate passes @receipt(gate)"
out=$(cd "$r" && fv plan-check docs/plans/d.md); t "plan built receipt none fails" 1 "receipt none gate" $? "$out"
(cd "$r" && python3 -I "$V" receipt record --name gate -- true >/dev/null 2>&1)
out=$(cd "$r" && fv plan-check docs/plans/d.md); t "plan built receipt pass" 0 "pass docs/plans/d.md" $? "$out"
echo more >> "$r/tests/t.sh"
out=$(cd "$r" && fv plan-check docs/plans/d.md); t "plan built receipt stale fails" 1 "receipt stale gate" $? "$out"
n=$tmp/nogit; mkdir -p "$n"; plan "$n/docs/plans/d.md" built "Gate passes @receipt(gate)"
out=$(cd "$n" && fv plan-check --root "$n"); t "plan built receipt outside git is unchecked" 2 "unchecked docs/plans/d.md" $? "$out"

# ---------------------------------------------------------------- receipts
r=$(newrepo rec); printf 'a\n' > "$r/a.txt"; printf 'ignored.log\n' > "$r/.gitignore"; commit "$r"
out=$(cd "$r" && fv receipt check gate); t receipt-none 1 "none gate" $? "$out"
out=$(cd "$r" && python3 -I "$V" receipt record --name gate -- sh -c 'echo hello; echo to-stderr >&2' 2>&1); rc=$?
t receipt-record-pass 0 "hello" $rc "$out"
t "receipt record streams stderr" 0 "to-stderr" $rc "$out"
j="$r/.factory/receipts/gate.json"
if python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["version"]==1 and d["name"]=="gate" and d["command"]==["sh","-c","echo hello; echo to-stderr >&2"] and d["exit"]==0 and "hello" in d["output_tail"] and len(d["tree"])>=40 and d["recorded_at"].endswith("Z")' "$j" 2>/dev/null
then ok "receipt json fields"; else bad "receipt json fields" "$(cat "$j" 2>&1)"; fi
out=$(cd "$r" && fv receipt check gate); t "receipt check pass" 0 "pass gate" $? "$out"
out=$(cd "$r/.factory" && fv receipt check gate); t "receipt check from a subfolder" 0 "pass gate" $? "$out"
out=$(cd "$r" && fv receipt check gate none-here); t "receipt check all must pass" 1 "none none-here" $? "$out"

(cd "$r" && python3 -I "$V" receipt record --name many -- sh -c 'i=0; while [ $i -lt 100 ]; do echo line$i; i=$((i+1)); done; exit 3' >/dev/null 2>&1); rc=$?
t "receipt record passes the exit code through" 3 "" $rc ""
if python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); t=d["output_tail"]; assert len(t)==40 and t[-1]=="line99" and t[0]=="line60" and d["exit"]==3' "$r/.factory/receipts/many.json" 2>/dev/null
then ok "receipt output_tail is the last 40 lines"; else bad "receipt output_tail is the last 40 lines" "$(cat "$r/.factory/receipts/many.json")"; fi
out=$(cd "$r" && fv receipt check many); t receipt-failed 1 "failed many (exit 3)" $? "$out"
(cd "$r" && python3 -I "$V" receipt record --name nocmd -- no-such-command-xyz >/dev/null 2>&1); rc=$?
t "receipt record of a missing command exits 127" 127 "" $rc ""
out=$(cd "$r" && fv receipt check nocmd); t "missing command receipt reads failed" 1 "failed nocmd (exit 127)" $? "$out"
out=$(cd "$r" && fv receipt list); t "receipt list" 0 "gate	0	pass" $? "$out"
t "receipt list shows failed" 0 "many	3	failed" 0 "$out"

# writing receipts and run records does not make a receipt stale
(cd "$r" && python3 -I "$V" receipt record --name other -- true >/dev/null 2>&1)
mkdir -p "$r/.factory/runs"; echo x > "$r/.factory/runs/r.json"
out=$(cd "$r" && fv receipt check gate); t "receipts dir changes do not make it stale" 0 "pass gate" $? "$out"
echo noise > "$r/ignored.log"
out=$(cd "$r" && fv receipt check gate); t "ignored files do not make it stale" 0 "pass gate" $? "$out"

echo b >> "$r/a.txt"
out=$(cd "$r" && fv receipt check gate); t receipt-stale 1 "stale gate (files changed since it ran)" $? "$out"
printf 'a\n' > "$r/a.txt"
out=$(cd "$r" && fv receipt check gate); t "receipt-stale undone by restoring the file" 0 "pass gate" $? "$out"
echo new > "$r/untracked.txt"
out=$(cd "$r" && fv receipt check gate); t "receipt-stale on an untracked file" 1 "stale gate" $? "$out"
rm -f "$r/untracked.txt"; git -C "$r" rm -q a.txt
out=$(cd "$r" && fv receipt check gate); t "receipt-stale on a deleted file" 1 "stale gate" $? "$out"
git -C "$r" checkout -q HEAD -- a.txt
out=$(cd "$r" && fv receipt check gate); t "receipt pass again after checkout" 0 "pass gate" $? "$out"

# the real index is never touched
echo staged > "$r/s.txt"; git -C "$r" add s.txt; echo unstaged > "$r/a.txt"
idx="$r/.git/index"; before=$(git -C "$r" diff --cached --name-status; git -C "$r" ls-files -s | cksum; cksum < "$idx"; ls -l --time-style=full-iso "$idx" 2>/dev/null || ls -lT "$idx")
(cd "$r" && python3 -I "$V" receipt record --name idx -- true >/dev/null 2>&1; python3 -I "$V" receipt check idx gate >/dev/null 2>&1; python3 -I "$V" receipt list >/dev/null 2>&1)
after=$(git -C "$r" diff --cached --name-status; git -C "$r" ls-files -s | cksum; cksum < "$idx"; ls -l --time-style=full-iso "$idx" 2>/dev/null || ls -lT "$idx")
[ "$before" = "$after" ] && ok "real index untouched" || bad "real index untouched" "$before
---
$after"
st1=$(git -C "$r" status --porcelain); (cd "$r" && python3 -I "$V" receipt check gate >/dev/null 2>&1); st2=$(git -C "$r" status --porcelain)
[ "$st1" = "$st2" ] && ok "git status unchanged by a check" || bad "git status unchanged by a check" "$st1
---
$st2"

# names
out=$(cd "$r" && python3 -I "$V" receipt record --name ../evil -- touch "$tmp/ran" 2>&1); rc=$?
t "invalid name refused" 2 "invalid receipt name" $rc "$out"
[ ! -e "$tmp/ran" ] && [ ! -e "$r/.factory/evil.json" ] && ok "invalid name: command not run, nothing written" || bad "invalid name: command not run, nothing written"
out=$(cd "$r" && fv receipt check '../evil'); t "invalid name in check is unchecked" 1 "unchecked ../evil: invalid name" $? "$out"
out=$(cd "$r" && fv receipt record --name x 2>&1); t "record without a command" 2 "give the command after --" $? "$out"

# a symlinked receipts folder is refused
s=$(newrepo symrec); mkdir -p "$s/.factory" "$tmp/elsewhere"; ln -s "$tmp/elsewhere" "$s/.factory/receipts"
out=$(cd "$s" && python3 -I "$V" receipt record --name gate -- true 2>&1); t "symlinked receipts folder refused" 2 "is a symlink" $? "$out"
[ -z "$(ls -A "$tmp/elsewhere")" ] && ok "nothing written through the symlink" || bad "nothing written through the symlink"

# outside a git repository
n=$tmp/nogit2; mkdir -p "$n"
out=$(cd "$n" && fv receipt check gate); t "not-a-git-repo check is unchecked" 2 "unchecked gate: not a git repository" $? "$out"
out=$(cd "$n" && python3 -I "$V" receipt record --name gate -- touch "$tmp/ran2" 2>&1); t "not-a-git-repo record is unchecked" 2 "not a git repository" $? "$out"
[ ! -e "$tmp/ran2" ] && ok "not-a-git-repo: command not run" || bad "not-a-git-repo: command not run"
out=$(cd "$n" && fv receipt list); t "not-a-git-repo list" 2 "unchecked" $? "$out"

# a repo with no commits yet still fingerprints
z=$(newrepo nocommit); echo a > "$z/a"
(cd "$z" && python3 -I "$V" receipt record --name g -- true >/dev/null 2>&1)
out=$(cd "$z" && fv receipt check g); t "receipt in a repo with no commits" 0 "pass g" $? "$out"

out=$(python3 -I "$V" --help 2>&1); t "help shows usage" 0 "receipt record --name NAME" $? "$out"

# ---------------------------------------------------------------- factory-check.sh plans step
kit() { local p; p=$(newrepo "$1"); mkdir -p "$p/scripts"
  cp "$repo/scripts/factory-check.sh" "$repo/scripts/factory-stack.sh" "$repo/scripts/factory-verify.py" "$p/scripts/"
  [ -f "$repo/scripts/factory-docs.sh" ] && cp "$repo/scripts/factory-docs.sh" "$p/scripts/"
  if [ -d "$repo/.claude/hooks" ]; then cp -r "$repo/.claude" "$p/.claude"; else cp -r "$repo/.agents" "$p/.agents"; fi
  echo "$p"; }
k=$(kit gate-pass); mkdir -p "$k/tests"; printf '# case-a\n' > "$k/tests/t.sh"
plan "$k/docs/plans/p.md" draft "Works @test(tests/t.sh::case-a)"
out=$(cd "$k" && bash scripts/factory-check.sh 2>&1); rc=$?
t "factory-check runs the plans step (pass)" 0 "== plans" $rc "$out"
case "$out" in *"FAILED"*plans*) bad "factory-check pass case lists plans as failed" "$out";; *) ok "factory-check pass case: plans not failed";; esac
plan "$k/docs/plans/p.md" built "Works @test(tests/t.sh::case-a)" "Later @planned"
out=$(cd "$k" && bash scripts/factory-check.sh 2>&1); rc=$?
t "factory-check fails the gate on a bad plan" 1 "FAILED" $rc "$out"
t "factory-check names the plans step" 1 "plans" $rc "$out"
printf 'Status: draft\n\xff\n' > "$k/docs/plans/p.md"
out=$(cd "$k" && bash scripts/factory-check.sh 2>&1); rc=$?
t "factory-check fails the gate on an unchecked plan" 1 "plans" $rc "$out"
rm -f "$k/docs/plans/p.md"
out=$(cd "$k" && bash scripts/factory-check.sh 2>&1)
case "$out" in *"== plans"*) bad "factory-check runs plans with no plan files" "$out";; *) ok "factory-check skips plans with no plan files";; esac

[ "$fail" = 0 ] && echo "verify: all passed" || echo "verify: FAILED"
exit "$fail"
