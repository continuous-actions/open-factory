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

# @receipt: not checked by default (a note says so for built plans); --receipts checks it in a built plan
plan "$r/docs/plans/d.md" draft "Gate passes @receipt(gate)"
out=$(cd "$r" && fv plan-check --receipts docs/plans/d.md); t "plan draft receipt not checked" 0 "pass" $? "$out"
plan "$r/docs/plans/d.md" built "Gate passes @receipt(gate)"
out=$(cd "$r" && fv plan-check docs/plans/d.md); t "plan built receipt not checked by default" 0 "note docs/plans/d.md: receipts not checked (use --receipts)" $? "$out"
out=$(cd "$r" && fv plan-check --receipts docs/plans/d.md); t "plan built receipt none fails" 1 "receipt none gate" $? "$out"
(cd "$r" && python3 -I "$V" receipt record --name gate -- true >/dev/null 2>&1)
out=$(cd "$r" && fv plan-check --receipts docs/plans/d.md); t "plan built receipt pass" 0 "pass docs/plans/d.md" $? "$out"
echo more >> "$r/tests/t.sh"
out=$(cd "$r" && fv plan-check --receipts docs/plans/d.md); t "plan built receipt stale fails" 1 "receipt stale gate" $? "$out"
n=$tmp/nogit; mkdir -p "$n"; plan "$n/docs/plans/d.md" built "Gate passes @receipt(gate)"
out=$(cd "$n" && fv plan-check --receipts --root "$n"); t "plan built receipt outside git is unchecked" 2 "unchecked docs/plans/d.md" $? "$out"
out=$(cd "$n" && fv plan-check --root "$n"); t "plan built receipt outside git without --receipts passes" 0 "pass docs/plans/d.md" $? "$out"

# ---------------------------------------------------------------- receipts
r=$(newrepo rec); printf 'a\n' > "$r/a.txt"; printf 'ignored.log\n' > "$r/.gitignore"; commit "$r"
out=$(cd "$r" && fv receipt check gate); t receipt-none 1 "none gate" $? "$out"
out=$(cd "$r" && python3 -I "$V" receipt record --name gate -- sh -c 'echo hello; echo to-stderr >&2' 2>&1); rc=$?
t receipt-record-pass 0 "hello" $rc "$out"
t "receipt record streams stderr" 0 "to-stderr" $rc "$out"
j="$r/.factory/receipts/gate.json"
if python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["version"]==2 and d["name"]=="gate" and d["command"]==["sh","-c","echo hello; echo to-stderr >&2"] and d["exit"]==0 and "hello" in d["output_tail"] and d["fingerprint"].startswith("sha256:") and len(d["fingerprint"])==71 and d["recorded_at"].endswith("Z")' "$j" 2>/dev/null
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

# ---------------------------------------------------------------- review findings (critic H1-L3, attack P1-P13, A-N)
# H1: .factory/receipts/ and .factory/runs/ gitignored (as the installer writes them)
g=$(newrepo ignored); printf 'a\n' > "$g/a.txt"; printf '.factory/receipts/\n.factory/runs/\n' > "$g/.gitignore"; commit "$g"
mkdir -p "$g/.factory/runs"; echo '{}' > "$g/.factory/runs/r1.json"
out=$(cd "$g" && python3 -I "$V" receipt record --name t -- true 2>&1); rc=$?
t "H1 record with receipts and runs gitignored" 0 "receipt t recorded (exit 0)" $rc "$out"
case "$out" in *"files changed while it ran"*) bad "H1 no false 'files changed' note" "$out";; *) ok "H1 no false 'files changed' note";; esac
out=$(cd "$g" && fv receipt check t); t "H1 check with receipts and runs gitignored" 0 "pass t" $? "$out"
out=$(cd "$g" && python3 -I "$V" receipt record --name check -- true 2>&1); t "H1 record named check with runs present" 0 "recorded (exit 0)" $? "$out"

# fingerprint: raw bytes on disk, no git filters or config
fp() { local d=$1; shift; (cd "$d" && python3 -I "$V" receipt record --name t -- true >/dev/null 2>&1); "$@"; (cd "$d" && fv receipt check t); }
g=$(newrepo crlf); printf '#!/bin/bash\nexit 0\n' > "$g/run.sh"; printf '* text=auto eol=lf\n' > "$g/.gitattributes"; commit "$g"
out=$(fp "$g" sed -i 's/$/\r/' "$g/run.sh"); t "G CRLF with eol=lf attributes is stale" 1 "stale t" $? "$out"
g=$(newrepo autocrlf); printf '#!/bin/bash\nexit 0\n' > "$g/run.sh"; commit "$g"; git -C "$g" config core.autocrlf true
out=$(fp "$g" sed -i 's/$/\r/' "$g/run.sh"); t "J CRLF with core.autocrlf is stale" 1 "stale t" $? "$out"
g=$(newrepo mode); printf '#!/bin/sh\nexit 0\n' > "$g/run.sh"; chmod +x "$g/run.sh"; commit "$g"; git -C "$g" config core.fileMode false
out=$(fp "$g" chmod -x "$g/run.sh"); t "K chmod -x with core.fileMode=false is stale" 1 "stale t" $? "$out"
g=$(newrepo forced); printf 'secret.cfg\n' > "$g/.gitignore"; echo v1 > "$g/secret.cfg"; commit "$g"; git -C "$g" add -f secret.cfg
out=$(fp "$g" sh -c "echo v2 > '$g/secret.cfg'"); t "B staged ignored file (add -f) edit is stale" 1 "stale t" $? "$out"
g=$(newrepo ident); printf '*.py ident\n' > "$g/.gitattributes"; printf '# $Id$\nx = 1\n' > "$g/a.py"; commit "$g"
out=$(fp "$g" sh -c "printf '# \$Id: evil \$\nx = 1\n' > '$g/a.py'"); t "H ident attribute edit is stale" 1 "stale t" $? "$out"
g=$(newrepo filt); echo 'def f(): return 1' > "$g/a.py"; commit "$g"; mkdir -p "$g/.git/info"; echo '*.py filter=freeze' > "$g/.git/info/attributes"
git -C "$g" config filter.freeze.clean "touch '$tmp/filter-ran'; git show HEAD:%f"
out=$(fp "$g" sh -c "echo 'def f(): return 999' > '$g/a.py'"); t "I clean filter does not freeze the fingerprint" 1 "stale t" $? "$out"
[ ! -e "$tmp/filter-ran" ] && ok "I clean filter code is never run" || bad "I clean filter code is never run"
g=$(newrepo excl); mkdir -p "$g/.factory/receipts-old"; echo v1 > "$g/.factory/runs.sh"; echo v1 > "$g/.factory/receipts-old/x"; commit "$g"
out=$(fp "$g" sh -c "echo v2 > '$g/.factory/runs.sh'"); t "L .factory/runs.sh is not excluded" 1 "stale t" $? "$out"
git -C "$g" checkout -q .factory/runs.sh
out=$(fp "$g" sh -c "echo v2 > '$g/.factory/receipts-old/x'"); t "L .factory/receipts-old is not excluded" 1 "stale t" $? "$out"
g=$(newrepo symlink); echo a > "$g/one"; echo b > "$g/two"; ln -s one "$g/cur"; commit "$g"
out=$(fp "$g" sh -c "rm '$g/cur' && ln -s two '$g/cur'"); t "symlink retarget is stale" 1 "stale t" $? "$out"
g=$(newrepo nested); echo a > "$g/top"; commit "$g"; mkdir -p "$g/n"; git -C "$g/n" init -q; echo v1 > "$g/n/f"
out=$(fp "$g" sh -c "echo v2 > '$g/n/f'"); t "E untracked nested repo edit is stale" 1 "stale t" $? "$out"
sm=$(newrepo subsrc); echo v1 > "$sm/lib.txt"; commit "$sm"
g=$(newrepo super); echo a > "$g/top"; commit "$g"
if git -C "$g" -c protocol.file.allow=always submodule add -q "$sm" vendor/lib >/dev/null 2>&1 && commit "$g"; then
  out=$(fp "$g" sh -c "echo v2 > '$g/vendor/lib/lib.txt'"); t "D dirty submodule edit is stale" 1 "stale t" $? "$out"
  git -C "$g/vendor/lib" checkout -q lib.txt
  out=$(cd "$g" && fv receipt check t); t "D submodule restored passes again" 0 "pass t" $? "$out"
  c=$tmp/superclone; rm -rf "$c"; git clone -q "$g" "$c" 2>/dev/null
  out=$(cd "$c" && python3 -I "$V" receipt record --name u -- true 2>&1; fv receipt check u); t "D submodule not checked out (empty folder) still fingerprints" 0 "pass u" $? "$out"
else bad "D could not set up a submodule"; fi
g=$(newrepo old); echo a > "$g/a"; commit "$g"; mkdir -p "$g/.factory/receipts"
printf '{"version":1,"name":"check","command":["true"],"exit":0,"output_tail":[],"tree":"%s","recorded_at":"x"}\n' "$(git -C "$g" rev-parse HEAD^{tree})" > "$g/.factory/receipts/check.json"
out=$(cd "$g" && fv receipt check check); t "version-1 receipt reads stale" 1 "stale check (recorded by an older factory-verify" $? "$out"

# M3: the command, the root and --expect-cmd
g=$(newrepo cmd); echo a > "$g/a"; commit "$g"; (cd "$g" && python3 -I "$V" receipt record --name check -- true >/dev/null 2>&1)
(cd "$g" && python3 -I "$V" receipt record --name full -- bash scripts/factory-check.sh "a b" >/dev/null 2>&1)
out=$(cd "$g" && fv receipt check check); t "M3 check prints the command" 0 "pass check  cmd: true" $? "$out"
t "M3 check prints the root" 0 "root: $g" 0 "$out"
out=$(cd "$g" && fv receipt check --expect-cmd "bash scripts/factory-check.sh" check); t "M3 --expect-cmd mismatch fails" 1 "fail check (recorded command was: true)" $? "$out"
out=$(cd "$g" && fv receipt check --expect-cmd "bash scripts/factory-check.sh 'a b'" full); t "M3 --expect-cmd match" 1 "failed full" $? "$out"
case "$out" in *"recorded command was"*) bad "M3 --expect-cmd quoted match" "$out";; *) ok "M3 --expect-cmd quoted match";; esac
out=$(cd "$g" && fv receipt check --expect-cmd "true" check); t "M3 --expect-cmd equal passes" 0 "pass check" $? "$out"
out=$(cd "$g" && fv receipt list); t "M3 list prints the command" 0 "check	0	pass	true" $? "$out"
t "M3 list quotes arguments" 0 "bash scripts/factory-check.sh 'a b'" 0 "$out"
(cd "$g" && python3 -I "$V" receipt record --name esc -- printf 'x\033[2Ky' >/dev/null 2>&1)
out=$(cd "$g" && fv receipt check esc; fv receipt list); case "$out" in *$'\033'*) bad "M3 control characters in the command are escaped" "$(printf '%s' "$out" | cat -v)";; *) ok "M3 control characters in the command are escaped";; esac
o=$(newrepo other); echo z > "$o/z"; commit "$o"
out=$(cd "$o" && fv receipt check --root "$g" check); t "N --root names the repo it read" 0 "root: $g" $? "$out"

# plan parser hardening (attack P1-P13, critic L1/L3)
r=$(newrepo hard); mkdir -p "$r/tests" "$r/docs/plans"; printf 'run_case plan-ok\n# TODO: write plan-missing-test someday\nrun_case case-ab\nrun_case it\n' > "$r/tests/run.sh"; commit "$r"
hdr() { printf '# Plan: x\n\n%s\n\n## Goal\ng\n\n## Glossary\n- **Receipt**: r. _Avoid_: log\n\n' "$1"; }
tail_() { printf '\n## Out of scope\nn\n'; }
pc() { local want=$1 text=$2 f; f=$3; out=$(cd "$r" && fv plan-check "docs/plans/$f.md"); t "$4" "$want" "$text" $? "$out"; }
{ printf '<!--\nStatus: draft\n-->\n'; hdr "Status: built"; printf '## Scenarios\n### Works @planned\nGiven a\n'; tail_; } > "$r/docs/plans/p1.md"
pc 1 "still @planned but Status is built" p1 "P1 Status hidden in an HTML comment does not win"
pc 1 "reads like another 'Status:' line" p1 "P1 a Status line inside a comment fails"
{ hdr "Status: built"; printf '## Scenarios\n### Ok @test(tests/run.sh::plan-ok)\nG\n\n## Scenarios\n### Not done @planned\nG\n'; tail_; } > "$r/docs/plans/p2.md"
pc 1 "heading '## Scenarios' appears 2 times" p2 "P2 a second Scenarios section fails"
{ hdr "Status: built"; printf '## Scenarios\n### Ok @test(tests/run.sh::plan-ok)\nSee ```x``` here\n\n### Not done @planned\nG\n'; tail_; } > "$r/docs/plans/p3.md"
pc 1 "still @planned" p3 "P3 inline code is not a fence"
{ hdr "Status: built"; printf '## Scenarios\n### Ok @test(tests/run.sh::plan-ok)\nG\n\n```x```\n\n### Not done @planned\nG\n\n```y```\n'; tail_; } > "$r/docs/plans/p3b.md"
pc 1 "still @planned" p3b "P3 a backtick fence info string may not hold a backtick"
{ hdr "Status: built"; printf '## Scenarios\n### Ok @test(tests/run.sh::plan-ok)\nG\n\n\t```\n\n### Not done @planned\nG\n\n\t```\n'; tail_; } > "$r/docs/plans/p4.md"
pc 1 "still @planned" p4 "P4 a tab-indented fence is not a fence"
{ hdr "Status: built"; printf '## Scenarios\n### Unbuilt feature @test(docs/plans/p5.md::Unbuilt)\nG\n'; tail_; } > "$r/docs/plans/p5.md"
pc 1 "cite a test file" p5 "P5 a plan may not cite itself as a test"
echo 'plan-ok' > "$r/tests/notes.md"; { hdr "Status: built"; printf '## Scenarios\n### Thing @test(tests/notes.md::plan-ok)\nG\n'; tail_; } > "$r/docs/plans/p5b.md"
pc 1 "cite a test file" p5b "P5 a .md file is not a test file"
{ hdr "Status: built"; printf '## Scenarios\n### Thing @test(tests/run.sh::plan-missing-test)\nG\n'; tail_; } > "$r/docs/plans/p6.md"
pc 0 "pass" p6 "P6 a name in a comment still counts (documented)"
{ hdr "Status: built"; printf '## Scenarios\n### Thing @test(tests/run.sh::_)\nG\n'; tail_; } > "$r/docs/plans/p6b.md"
pc 1 "too short" p6b "L3 a one-character test name fails"
{ hdr "Status: built"; printf '## Scenarios\n### Thing @test(tests/run.sh::it)\nG\n'; tail_; } > "$r/docs/plans/p6c.md"
pc 1 "too short" p6c "L3 a two-character test name fails"
{ hdr "Status: built"; printf '## Scenarios\n### Thing @test(tests/run.sh::case-a)\nG\n'; tail_; } > "$r/docs/plans/p6d.md"
pc 1 "not in tests/run.sh as a whole name" p6d "L3 a test name must match a whole name (case-a is not case-ab)"
{ hdr "Status: built"; printf '## Scenarios\n### Thing @test(tests/run.sh::run_cas)\nG\n'; tail_; } > "$r/docs/plans/p6e.md"
pc 1 "as a whole name" p6e "L3 an identifier prefix does not match"
{ hdr "Status: draft"; printf '## Scenarios\n### Writes a l\xd0\xbeg @planned\nG writes things\n'; tail_; } > "$r/docs/plans/p7.md"
pc 1 "mixes Latin and Cyrillic letters" p7 "P7 a word mixing scripts fails"
pc 1 "'log', which the glossary entry Receipt says to avoid" p7 "P7 a look-alike letter does not dodge _Avoid_"
{ hdr "Status: draft"; printf '## Scenarios\n### Writes a \xef\xbd\x8c\xef\xbd\x8f\xef\xbd\x87 @planned\nG\n'; tail_; } > "$r/docs/plans/p7b.md"
pc 1 "says to avoid" p7b "P7 fullwidth letters do not dodge _Avoid_ (NFKC)"
{ hdr "Status: draft"; printf '## Scenarios\n### Writes a LOG @planned\nG\n'; tail_; } > "$r/docs/plans/p8.md"
pc 1 "says to avoid" p8 "P8 avoided word in capitals"
{ hdr "Status: built"; printf '## Scenarios\n### X\033[2K\r\033[32mpass docs/plans/p9.md\033[8m @planned\nG\n'; tail_; } > "$r/docs/plans/p9.md"
out=$(cd "$r" && fv plan-check docs/plans/p9.md); rc=$?
case "$out" in *$'\033'*|*$'\r'*) bad "P9 control characters are escaped" "$(printf '%s' "$out" | cat -v)";; *) t "P9 control characters are escaped" 1 "fail docs/plans/p9.md" $rc "$out";; esac
{ hdr "Status: built"; printf '## Scenarios\n### Ok @test(tests/run.sh::plan-ok)\nG\n````md\n```\n### Not done @planned\n````\n'; tail_; } > "$r/docs/plans/p10.md"
pc 1 "a heading with an evidence tag in a code block" p10 "P10 a tagged heading inside a fence fails"
{ hdr "Status: built"; printf '## Scenarios\n### Ok @test(tests/run.sh::plan-ok)\nG\n###\tNot done @planned\nG\n'; tail_; } > "$r/docs/plans/p11.md"
pc 1 "still @planned" p11 "P11 a tab after ### is a heading"
{ hdr "Status: draft"; printf 'Status: built\n## Scenarios\n### Thing @planned\nG\n'; tail_; } > "$r/docs/plans/p13.md"
pc 1 "2 'Status:' lines" p13 "P13 two Status lines fail"
{ hdr "Status: built"; printf '## Scenarios\n### Ok @test(tests/run.sh::plan-ok)\nG\n<!--\n### Not done @planned\n-->\n'; tail_; } > "$r/docs/plans/pc.md"
pc 1 "in an HTML comment" pc "a tagged heading inside an HTML comment fails"
{ hdr "Status: built"; printf '## Scenarios\n### Ok @test(tests/run.sh::plan-ok)\nG\n<!-- never closed\n'; tail_; } > "$r/docs/plans/pu.md"
pc 1 "never closes" pu "an unclosed HTML comment fails"
{ hdr "Status: built"; printf '## Scenarios\n### Ok @test(tests/run.sh::plan-ok)\nG\n> ### Not done @planned\n- ### Also @planned\n'; tail_; } > "$r/docs/plans/pq.md"
pc 1 "line 14: a heading with an evidence tag" pq "a tagged heading in a quote fails"
t "a tagged heading in a list item fails" 1 "line 15: a heading with an evidence tag" 1 "$out"
{ hdr "Status: built"; printf '## Scenarios\n### Ok @test(tests/run.sh::plan-ok)\nG\n'; tail_; printf '\n### Later @planned\n#### Deeper @planned\n'; } > "$r/docs/plans/po.md"
pc 1 "is not a '### ' heading under '## Scenarios'" po "a tagged heading outside Scenarios fails"
{ hdr "Status: built"; printf '## Scenarios\n### Ok @test(tests/run.sh::plan-ok)\nG\n'; tail_; printf '\n## Goal\nagain\n'; } > "$r/docs/plans/pd.md"
pc 1 "heading '## Goal' appears 2 times" pd "a repeated required heading fails"
{ printf '# Plan: x\n\nStatus: draft\n\n## Goal\ng\n\n## Glossary\n- **Receipt:** r. _Avoid_: log\n\n## Scenarios\n### The log is written @planned\nG\n'; tail_; } > "$r/docs/plans/l1.md"
pc 1 "'log', which the glossary entry Receipt says to avoid" l1 "L1 '- **Term:** ...' glossary entries are read"
{ printf '# Plan: x\n\nStatus: draft\n\n## Goal\ng\n\n## Glossary\n- Receipt: r. _Avoid_: log\n\n## Scenarios\n### The thing @planned\nG\n'; tail_; } > "$r/docs/plans/l1b.md"
pc 1 "has _Avoid_ but no '- **Term**:' entry" l1b "L1 an _Avoid_ line with no readable term fails"
{ hdr "Status: draft"; printf '## Scenarios\n### Mail ops@test.example on failure @planned\nG\n'; tail_; } > "$r/docs/plans/l3.md"
pc 0 "pass docs/plans/l3.md" l3 "L3 an email address is not an evidence tag"
{ hdr "Status: built"; printf '## Scenarios\n### Ok @test(tests/run.sh::plan-ok)\nGiven a\n'; tail_; } | sed 's/$/\r/' > "$r/docs/plans/crlf.md"
pc 0 "pass docs/plans/crlf.md" crlf "a CRLF plan passes"
{ hdr "Status: built"; printf '## Scenarios\n### Ok @test(tests/run.sh::plan-ok)\nGiven a\n\n```\n### example heading\nStatus is shown\n```\n'; tail_; } > "$r/docs/plans/ok.md"
pc 0 "pass docs/plans/ok.md" ok "untagged headings in a fence are fine"
rm -f "$r"/docs/plans/*.md

# H2: the gate does not read receipts, so recording the gate as `check` with a built plan citing @receipt(check) never deadlocks
k=$(kit h2); mkdir -p "$k/tests"; printf '# case-a\n' > "$k/tests/t.sh"
plan "$k/docs/plans/p.md" built "Works @test(tests/t.sh::case-a)" "Gate is green @receipt(check)"; commit "$k"
out=$(cd "$k" && python3 -I scripts/factory-verify.py receipt record --name check -- bash scripts/factory-check.sh 2>&1); t "H2 record the gate as check (1st)" 0 "receipt check recorded (exit 0)" $? "$out"
out=$(cd "$k" && python3 -I scripts/factory-verify.py receipt record --name check -- bash scripts/factory-check.sh 2>&1); t "H2 record the gate as check (2nd)" 0 "receipt check recorded (exit 0)" $? "$out"
out=$(cd "$k" && fv receipt check --expect-cmd "bash scripts/factory-check.sh" check); t "H2 check receipt passes with the gate command" 0 "pass check" $? "$out"
out=$(cd "$k" && fv plan-check --receipts); t "H2 plan-check --receipts passes after recording" 0 "pass docs/plans/p.md" $? "$out"

# M1, M2 and the plans step
k=$(kit m1); echo 'print(1)' > "$k/app.py"; plan "$k/docs/plans/p.md" draft "Later @planned"
out=$(cd "$k" && bash scripts/factory-check.sh --require-checks 2>&1); t "M1 a plan alone does not satisfy --require-checks" 1 "NOTHING CHECKED" $? "$out"
k=$(kit m2); mkdir -p "$k/docs/plans"; printf '# Notes\n\nFree-form ideas.\n' > "$k/docs/plans/notes.md"
out=$(cd "$k" && fv plan-check); t "M2 a free-form file in docs/plans is skipped" 0 "skip docs/plans/notes.md: not a factory plan" $? "$out"
out=$(cd "$k" && bash scripts/factory-check.sh 2>&1); t "M2 the gate passes with a free-form file in docs/plans" 0 "== plans" $? "$out"
out=$(cd "$k" && fv plan-check docs/plans/notes.md); t "M2 a file named explicitly is checked" 1 "fail docs/plans/notes.md" $? "$out"
mkdir -p "$k/docs/plans/sub"; plan "$k/docs/plans/sub/deep.md" built "Later @planned"
out=$(cd "$k" && bash scripts/factory-check.sh 2>&1); t "gate checks plans in sub-folders" 1 "fail docs/plans/sub/deep.md" $? "$out"
rm -rf "$k/docs/plans/sub"; plan "$k/docs/plans/.hidden.md" built "Later @planned"
out=$(cd "$k" && bash scripts/factory-check.sh 2>&1); t "gate checks hidden plan files" 1 "fail docs/plans/.hidden.md" $? "$out"
rm -f "$k/scripts/factory-verify.py"
out=$(cd "$k" && bash scripts/factory-check.sh 2>&1); t "gate: plans without factory-verify.py is UNVERIFIED and fails" 1 "plans: UNVERIFIED (scripts/factory-verify.py missing)" $? "$out"
out=$(bash "$repo/scripts/factory-check.sh" --help); t "factory-check --help names the plans step" 0 "Plans step" $? "$out"

[ "$fail" = 0 ] && echo "verify: all passed" || echo "verify: FAILED"
exit "$fail"
