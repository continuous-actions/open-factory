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
plan "$r/docs/plans/c.md" draft "Proofreading and waterproof are other words @planned"
out=$(cd "$r" && fv plan-check docs/plans/c.md); t "plan avoided word is whole-word only" 0 "pass" $? "$out"
plan "$r/docs/plans/c.md" draft "Proofs are written @planned"
out=$(cd "$r" && fv plan-check docs/plans/c.md); t "F2 plan avoided word matches its plural" 1 "'proof', which the glossary entry Receipt says to avoid" $? "$out"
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
if python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["version"]==3 and d["name"]=="gate" and d["command"]==["sh","-c","echo hello; echo to-stderr >&2"] and d["exit"]==0 and "hello" in d["output_tail"] and d["fingerprint"].startswith("sha256:") and len(d["fingerprint"])==71 and d["recorded_at"].endswith("Z")' "$j" 2>/dev/null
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
out=$(cd "$r" && fv receipt check '../evil'); t "N5 invalid name in check is unchecked (exit 2)" 2 "unchecked ../evil: invalid name" $? "$out"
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
out=$(fp "$g" sh -c "echo v2 > '$g/secret.cfg'"); t "B staged ignored file (add -f) edited after staging is never a pass" 2 "the staged copy of secret.cfg differs" $? "$out"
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
pc 1 "reads like another Status line" p1 "P1 a Status line inside a comment fails"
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
{ hdr "Status: built"; printf '## Scenarios\n### Ok @test(tests/run.sh::plan-ok)\nGiven a\n'; tail_; printf '\n```\n### example heading\n```\n'; } > "$r/docs/plans/ok.md"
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


# ---------------------------------------------------------------- round 2 (critic N1-N5, attack Q1-Q5, F1, DoS, gate)
# plan grammar whitelist: constructs a plan has no need for, where a renderer and the checker can disagree, fail
r=$(newrepo gram); mkdir -p "$r/tests" "$r/docs/plans"; printf 'run_case plan-ok\n' > "$r/tests/run.sh"; commit "$r"
okscen() { printf '## Scenarios\n### Ok @test(tests/run.sh::plan-ok)\nGiven a\n'; }
{ hdr "Status: built"; okscen; printf '\n<h3>Not done @planned</h3>\n\nG\n'; tail_; } > "$r/docs/plans/q1.md"
pc 1 "raw HTML '<h3>" q1 "Q1 an HTML heading in Scenarios fails"
{ hdr "Status: built"; printf '## Scenarios\n### Ok @test(tests/run.sh::plan-ok)\nGiven the [setup](x<!--).\n\n### Not done &#64;planned\nG\n\n### Refunds work\nNo evidence.\n\nSee [notes](-->).\n'; tail_; } > "$r/docs/plans/q2.md"
pc 1 "not part of a whole-line HTML comment" q2 "Q2 a comment opened inside a link destination fails"
pc 1 "look-alike for '@'" q2 "Q2 &#64; fails"
{ hdr "Status: built"; okscen; printf '\nNot done @planned\n-----------------\n\nG\n'; tail_; } > "$r/docs/plans/q3.md"
pc 1 "turns that text into a heading" q3 "Q3 a setext underline fails"
{ printf '# Plan: x\n\n<!-- -->Status: built\n\n<style>\nStatus: draft\n</style>\n\n## Goal\ng\n\n## Glossary\n- **Receipt**: r\n\n## Scenarios\n### Not done @planned\nG\n'; tail_; } > "$r/docs/plans/q4.md"
pc 1 "text after an HTML comment" q4 "Q4 text after a comment on its line fails"
pc 1 "raw HTML '<style>'" q4 "Q4 a style block fails"
{ printf '# Plan: x\n\n**Status:** built\n\n[status]: # "\nStatus: draft\n"\n\n## Goal\ng\n\n## Glossary\n- **Receipt**: r\n\n## Scenarios\n### Not done @planned\nG\n'; tail_; } > "$r/docs/plans/q5.md"
pc 1 "a link reference definition" q5 "Q5 a link reference definition fails"
pc 1 "line 3 reads like another Status line" q5 "Q5 a bold Status label fails"
for v in '**Status:** draft' 'Status : draft' '_Status_: draft' '# Status' 'STATUS: draft' '- [Status]: draft' '> Status: draft'; do
  { hdr "Status: draft"; printf '%s\n\n' "$v"; printf '## Scenarios\n### Later @planned\nG\n'; tail_; } > "$r/docs/plans/st.md"
  pc 1 "reads like another Status line" st "Status label in another form fails: $v"
done
for v in '&#x40;' '&commat;' $'\xef\xbc\xa0' $'\xef\xb9\xab'; do
  { hdr "Status: draft"; printf '## Scenarios\n### Later @planned\nA user mails ops%sexample.com\n' "$v"; tail_; } > "$r/docs/plans/at.md"
  pc 1 "look-alike for '@'" at "@ look-alike fails: $v"
done
{ hdr "Status: built"; okscen; printf '\n## Two still open @planned\nG\n'; tail_; } > "$r/docs/plans/n3.md"
pc 1 "a heading with an evidence tag that is not a '### ' heading" n3 "N3 a tagged ## heading fails"
{ printf '# Plan: x @planned\n\nStatus: draft\n\n## Goal\ng\n\n## Glossary\n- **R**: r\n\n## Scenarios\n### Later @planned\nG\n'; tail_; } > "$r/docs/plans/n3b.md"
pc 1 "a heading with an evidence tag" n3b "N3 a tagged # heading fails"
{ hdr "Status: built"; okscen; printf 'Text <h3>Not done @planned</h3> here\n'; tail_; } > "$r/docs/plans/inl.md"
pc 1 "raw HTML" inl "inline HTML mid-line fails"
{ hdr "Status: built"; okscen; printf 'Text \\`<h3 x="`">Not done</h3>` here\n'; tail_; } > "$r/docs/plans/bt.md"
pc 1 "raw HTML" bt "an escaped backtick does not open a code span that hides HTML"
{ hdr "Status: built"; okscen; printf 'Text <h3 title="`">Not done</h3> and `x`\n'; tail_; } > "$r/docs/plans/bt2.md"
pc 1 "raw HTML" bt2 "an HTML tag that starts before a backtick wins"
{ printf '<!-->\n'; hdr "Status: built"; okscen; printf '\n### Not done @planned\nG\n\n-->\n'; tail_; } > "$r/docs/plans/cm.md"
pc 1 "renderers disagree on where it ends" cm "<!--> as a comment opener fails"
{ printf '<!--->\n\n'; hdr "Status: built"; okscen; tail_; } > "$r/docs/plans/cm2.md"
pc 1 "renderers disagree on where it ends" cm2 "<!---> as a comment fails"
{ printf '[a\nb]: # "x"\n\n'; hdr "Status: built"; okscen; tail_; } > "$r/docs/plans/ld.md"
pc 1 "a link reference definition" ld "a link reference definition with a two-line label fails"
{ hdr "Status: built"; okscen; printf 'Line\n====\n'; tail_; } > "$r/docs/plans/se.md"
pc 1 "turns that text into a heading" se "a setext = underline fails"
{ printf '<!-- a whole-line comment -->\n\n<!--\nnotes for later\n-->\n\n'; hdr "Status: built"; okscen
  printf 'Uses `Option<T>` and `&amp;` in code, mails <ops@example.com>, links <https://example.com>.\n'; tail_
  printf '\n---\n\nAfter a rule.\n'; } > "$r/docs/plans/fine.md"
pc 0 "pass docs/plans/fine.md" fine "whole-line comments, code spans, autolinks and a rule after a blank line pass"
{ printf '# Plan: x\n\nStatus: draft\n\n## Goal\ng\n\n## Glossary\n- **Status**: where the plan stands. _Avoid_: state\n\n## Scenarios\n### Later @planned\nG\n'; tail_; } > "$r/docs/plans/gs.md"
pc 0 "pass docs/plans/gs.md" gs "a glossary entry for the word Status passes"
{ hdr "Status: built"; okscen; printf 'Uses Vec<T> in prose\n'; tail_; } > "$r/docs/plans/vt.md"
pc 1 "put code in backticks" vt "a type in prose without backticks reads as raw HTML"
rm -f "$r"/docs/plans/*.md

# N4 opt-in: only a Scenarios heading (any form) or a tagged heading makes a docs/plans file a factory plan
r=$(newrepo optin); mkdir -p "$r/docs/plans"
printf '# Plan: migrate to Postgres\n\n1. Dump.\n2. Load.\n' > "$r/docs/plans/pg.md"
out=$(cd "$r" && fv plan-check); t "N4 a '# Plan:' title alone is skipped" 0 "skip docs/plans/pg.md: not a factory plan" $? "$out"
printf '# Notes\n\nScenarios\n---------\n\nStatus: built\n' > "$r/docs/plans/se.md"
out=$(cd "$r" && fv plan-check); t "N4 a setext Scenarios heading opts in" 1 "fail docs/plans/se.md" $? "$out"
printf '# Notes\n\n<h2>Scenarios</h2>\n' > "$r/docs/plans/se.md"
out=$(cd "$r" && fv plan-check); t "N4 an HTML Scenarios heading opts in" 1 "fail docs/plans/se.md" $? "$out"
printf '# Notes\n\n### Refunds @planned\n' > "$r/docs/plans/se.md"
out=$(cd "$r" && fv plan-check); t "N4 a tagged heading opts in" 1 "fail docs/plans/se.md" $? "$out"
rm -f "$r/docs/plans/se.md"
plan "$r/docs/plans/up.MD" built "Later @planned"; plan "$r/docs/plans/x.markdown" built "Later @planned"
out=$(cd "$r" && fv plan-check); t "gate .MD plans are read" 1 "fail docs/plans/up.MD" $? "$out"; t "gate .markdown plans are read" 1 "fail docs/plans/x.markdown" 1 "$out"
rm -f "$r/docs/plans/up.MD" "$r/docs/plans/x.markdown"
o=$tmp/outside; mkdir -p "$o"; plan "$o/s.md" built "Later @planned"; ln -s "$o" "$r/docs/plans/sub"
out=$(cd "$r" && fv plan-check); t "a symlinked sub-folder of docs/plans fails" 1 "fail docs/plans: docs/plans/sub is a symlink" $? "$out"
rm "$r/docs/plans/sub"; rm -rf "$r/docs/plans"; ln -s "$o" "$r/docs/plans"
out=$(cd "$r" && fv plan-check); t "docs/plans as a symlink fails" 1 "docs/plans is a symlink" $? "$out"
k=$(kit g2); mkdir -p "$k/docs/plans"; plan "$k/docs/plans/a.MD" built "Later @planned"
out=$(cd "$k" && bash scripts/factory-check.sh 2>&1); t "gate checks .MD plans" 1 "fail docs/plans/a.MD" $? "$out"
rm -f "$k/docs/plans/a.MD"; plan "$k/docs/plans/b.markdown" built "Later @planned"
out=$(cd "$k" && bash scripts/factory-check.sh 2>&1); t "gate checks .markdown plans" 1 "fail docs/plans/b.markdown" $? "$out"
rm -f "$k/docs/plans/b.markdown"; ln -s "$o" "$k/docs/plans/sub"
out=$(cd "$k" && bash scripts/factory-check.sh 2>&1); t "gate fails on a symlinked sub-folder" 1 "plans: docs/plans contains a symlink" $? "$out"
rm "$k/docs/plans/sub"; rmdir "$k/docs/plans"; ln -s "$o" "$k/docs/plans"
out=$(cd "$k" && bash scripts/factory-check.sh 2>&1); t "gate fails when docs/plans is a symlink" 1 "plans: docs/plans contains a symlink" $? "$out"
printf '# Plan: migrate\n\n1. Dump.\n' > "$o/s.md"; rm "$k/docs/plans"; mkdir -p "$k/docs/plans"; cp "$o/s.md" "$k/docs/plans/"
out=$(cd "$k" && bash scripts/factory-check.sh 2>&1); t "N4 gate passes a '# Plan:' note with no Scenarios" 0 "skip docs/plans/s.md" $? "$out"

# N2 project root: the kit installed in mono/svc, commands run from svc and from svc/sub
m=$(newrepo mono); echo top > "$m/README"; mkdir -p "$m/svc/scripts" "$m/svc/tests" "$m/svc/sub"
cp "$repo/scripts/factory-check.sh" "$repo/scripts/factory-stack.sh" "$repo/scripts/factory-verify.py" "$m/svc/scripts/"
if [ -d "$repo/.claude/hooks" ]; then cp -r "$repo/.claude" "$m/svc/.claude"; else cp -r "$repo/.agents" "$m/svc/.agents"; fi
printf '# case-a\n' > "$m/svc/tests/t.sh"; plan "$m/svc/docs/plans/p.md" built "Works @test(tests/t.sh::case-a)" "Gate green @receipt(check)"
printf '.factory/receipts/\n.factory/runs/\n' > "$m/svc/.gitignore"; commit "$m"
out=$(cd "$m/svc" && python3 -I scripts/factory-verify.py receipt record --name check -- bash scripts/factory-check.sh 2>&1); t "N2 record the gate from the sub-project" 0 "receipt check recorded (exit 0)" $? "$out"
[ -f "$m/svc/.factory/receipts/check.json" ] && [ ! -e "$m/.factory" ] && ok "N2 the receipt is in the project's .factory" || bad "N2 the receipt is in the project's .factory" "$(find "$m" -name check.json)"
out=$(cd "$m/svc" && fv plan-check); t "N2 plan-check resolves @test from the project root" 0 "pass docs/plans/p.md" $? "$out"
out=$(cd "$m/svc/sub" && fv plan-check --receipts); t "N2 plan-check --receipts from a sub-folder" 0 "pass docs/plans/p.md" $? "$out"
t "P12 a passing receipt prints its command" 0 "pass docs/plans/p.md: receipt check ok  cmd: bash scripts/factory-check.sh" 0 "$out"
out=$(cd "$m/svc/sub" && fv receipt check check); t "N2 receipt check from a sub-folder" 0 "root: $m/svc" $? "$out"
t "N2 receipt check prints the git top level when it differs" 0 "git: $m" 0 "$out"
echo changed > "$m/README"
out=$(cd "$m/svc" && fv receipt check check); t "N2 the fingerprint still covers the whole repo" 1 "stale check" $? "$out"
out=$(cd "$m/svc" && bash scripts/factory-check.sh 2>&1); t "N2 the gate agrees on the project root" 0 "== plans" $? "$out"

# F1 and DoS: nested repos cannot hide files with their own excludes, share a git folder, or force huge reads
g=$(newrepo nestex); echo a > "$g/a"; commit "$g"; mkdir -p "$g/nest"; git -C "$g/nest" init -q; echo v1 > "$g/nest/n.py"; echo '*' > "$g/nest/.git/info/exclude"
out=$(fp "$g" sh -c "echo v2 > '$g/nest/n.py'"); t "F1 a nested repo's info/exclude does not hide its files" 1 "stale t" $? "$out"
g=$(newrepo nestex2); echo a > "$g/a"; commit "$g"; mkdir -p "$g/nest"; git -C "$g/nest" init -q; echo v1 > "$g/nest/n.py"
printf '*\n' > "$tmp/ex-all"; git -C "$g/nest" config core.excludesFile "$tmp/ex-all"
out=$(fp "$g" sh -c "echo v2 > '$g/nest/n.py'"); t "F1 a nested repo's core.excludesFile does not hide its files" 1 "stale t" $? "$out"
g=$(newrepo share); echo a > "$g/a"; commit "$g"; (cd "$g" && python3 -I "$V" receipt record --name t -- true >/dev/null 2>&1)
for i in 1 2 3; do mkdir -p "$g/n$i"; echo 'gitdir: ../.git' > "$g/n$i/.git"; done
out=$(cd "$g" && fv receipt check t); t "DoS a nested folder sharing the parent's git folder is unchecked" 2 "shares its git folder" $? "$out"
g=$(newrepo big); echo a > "$g/a"; commit "$g"; (cd "$g" && python3 -I "$V" receipt record --name t -- true >/dev/null 2>&1)
python3 -I -c 'import sys; f=open(sys.argv[1],"wb"); f.truncate(4*1024**3); f.close()' "$g/big.bin"
out=$(cd "$g" && fv receipt check t); t "DoS a file over 512 MiB is unchecked" 2 "big.bin is larger than 512 MiB" $? "$out"
rm -f "$g/big.bin"; mkdir -p "$g/many"; python3 -I -c 'import os,sys
for i in range(200001): open(os.path.join(sys.argv[1], "f%d" % i), "wb").close()' "$g/many"
out=$(cd "$g" && fv receipt check t); t "DoS more than 200000 files is unchecked" 2 "more than 200000 files" $? "$out"
rm -rf "$g/many"

# N5 exit codes: 1 when any fails, else 2 when any is unchecked, else 0
g=$(newrepo codes); echo a > "$g/a"; commit "$g"; (cd "$g" && python3 -I "$V" receipt record --name ok -- true >/dev/null 2>&1; python3 -I "$V" receipt record --name bad -- false >/dev/null 2>&1)
printf '{"version":2}\n' > "$g/.factory/receipts/mal.json"
out=$(cd "$g" && fv receipt check ok mal); t "N5 pass + unchecked exits 2" 2 "unchecked mal: malformed receipt" $? "$out"
out=$(cd "$g" && fv receipt check ok mal bad); t "N5 unchecked + failed exits 1" 1 "failed bad" $? "$out"
out=$(cd "$g" && fv receipt check mal nosuch); t "N5 unchecked + none exits 1" 1 "none nosuch" $? "$out"
out=$(cd "$g" && fv receipt check ok); t "N5 all pass exits 0" 0 "pass ok" $? "$out"
out=$(python3 -I "$V" receipt check --help 2>&1); t "N5 receipt check --help states the exit codes" 0 "2 if any is unchecked" $? "$out"

# ---------------------------------------------------------------- round 3 (attack3 HIGH 1-3, MEDIUM, LOW; strict grammar; critic F1, F2)
r=$(newrepo strict); mkdir -p "$r/tests" "$r/docs/plans"; printf 'run_case plan-ok\n' > "$r/tests/run.sh"; commit "$r"
# sp NAME WANT TEXT LABEL BODY: a built plan whose Scenarios hold the Ok scenario then BODY (printf format)
sp() { { hdr "Status: built"; printf '## Scenarios\n\n### Ok @test(tests/run.sh::plan-ok)\nGiven it works.\n\n'; printf -- "$5"; tail_; } > "$r/docs/plans/$1.md"; pc "$2" "$3" "$1" "$4"; }
# HIGH 1: an untagged scenario heading inside a list item or quote
for v in '- ' '+ ' '1) ' '1. ' '> ' '> - ' '-\t' '- #'; do
  sp h1 1 "headings must start at column 0, outside lists and quotes" "HIGH1 heading after '$v' fails" "${v}### Refunds are idempotent\nNo evidence.\n"
done
sp h1b 1 "line 18: headings must start at column 0" "HIGH1 heading in an indented list continuation fails" "1.  Context.\n\n    ### Refunds are idempotent\n    No evidence.\n"
{ hdr "Status: built"; printf '## Scenarios\n\n### Ok @test(tests/run.sh::plan-ok)\nGiven it works.\n'; tail_; printf '\n- ## Notes\n\n  ### More\n'; } > "$r/docs/plans/h1c.md"
pc 1 "headings must start at column 0" h1c "rule 3 untagged headings in a list outside Scenarios fail"
sp h1d 1 "headings must start at column 0" "rule 3 a heading indented 1-3 spaces fails" " ### Refunds are idempotent\nNo evidence.\n"
# HIGH 2: a fence opened in a list item
sp h2 1 "line 17: fences must start at column 0, outside lists and quotes" "HIGH2 a fence in a list item fails" "- Setup notes:\n  \`\`\`\n  make seed\n### Refunds are idempotent\nNo evidence.\n"
{ hdr "Status: built"; printf '## Scenarios\n\n### Ok @test(tests/run.sh::plan-ok)\nGiven it works.\n'; tail_; printf '\n> ~~~\n> x\n'; } > "$r/docs/plans/h2b.md"
pc 1 "fences must start at column 0" h2b "rule 2 a fence in a quote fails"
{ hdr "Status: built"; printf '## Scenarios\n\n### Ok @test(tests/run.sh::plan-ok)\nGiven it works.\n'; tail_; printf '\n  ```\n  x\n  ```\n'; } > "$r/docs/plans/h2c.md"
pc 1 "fences must start at column 0" h2c "rule 2 an indented fence fails"
{ hdr "Status: built"; printf '## Scenarios\n\n### Ok @test(tests/run.sh::plan-ok)\nGiven it works.\n'; tail_; printf '\n```\nx\n  ```\n'; } > "$r/docs/plans/h2d.md"
pc 1 "closing fence indented" h2d "rule 2 an indented closing fence fails"
{ hdr "Status: built"; printf '## Scenarios\n\n### Ok @test(tests/run.sh::plan-ok)\nGiven it works.\n'; tail_; printf '\n```sh\n  ### not a heading\n- list in code\n```\n'; } > "$r/docs/plans/h2e.md"
pc 0 "pass docs/plans/h2e.md" h2e "rule 2 a column-0 fence outside Scenarios passes"
sp h2f 1 "a code block under '## Scenarios'" "rule 4 a fence under Scenarios fails" "\`\`\`\nx\n\`\`\`\n"
# HIGH 3 and rule 5/6: the Status line is its own paragraph and nothing else reads as a Status label
P='## Scenarios\n\n### Not done @planned\nGiven nothing was built.\n'
st() { { printf '# Plan: x\n\n'; printf "$1"; printf '\n\n## Goal\ng\n\n## Glossary\n- **Receipt**: r\n\n'; printf "$P"; tail_; } > "$r/docs/plans/st3.md"; pc 1 "$2" st3 "$3"; }
st 'See [the tracker](https://example.com "\nStatus: draft\n").\n\n| Status | built |\n|---|---|' "line 4: the Status line must be its own paragraph" "HIGH3 rule 6 a Status line in a link title fails"
t "HIGH3 a table cell Status label fails" 1 "line 7 reads like another Status line" 1 "$out"
st '![\nStatus: draft\n](x.png)' "line 4: the Status line must be its own paragraph" "HIGH3 a Status line in an image alt fails"
st 'Status: draft\n\nSta\xe2\x80\x8btus: built' "U+200B" "HIGH3 a zero-width Status label fails"
t "HIGH3 a zero-width Status label reads as a Status line" 1 "line 5 reads like another Status line" 1 "$out"
st 'Status: draft\n\nSta\xc2\xadtus: built' "line 5 reads like another Status line" "HIGH3 a soft-hyphen Status label fails"
st 'Status: draft\n\n\xd0\x85tatus: built' "line 5 reads like another Status line" "HIGH3 a Cyrillic look-alike Status label fails"
st 'Status: draft\n\n| Status | built |\n|---|---|' "line 5 reads like another Status line" "rule 5 a table Status cell fails"
st 'Status:  draft' "write the Status line exactly 'Status: draft'" "rule 5 two spaces after Status: fail"
st 'Status: draft ' "write the Status line exactly" "rule 5 trailing space after the Status value fails"
st 'Intro text.\nStatus: draft' "must be its own paragraph" "rule 5 text right before the Status line fails"
st 'Status: draft\nmore text' "must be its own paragraph" "rule 5 text right after the Status line fails"
{ printf '# Plan: x\n\n## Goal\ng\n\nStatus: draft\n\n## Glossary\n- **Receipt**: r\n\n'; printf "$P"; tail_; } > "$r/docs/plans/st3.md"
pc 1 "must come before the first '## ' heading" st3 "rule 5 a Status line after the first ## heading fails"
{ printf '# Plan: x\nStatus: draft\n\n## Goal\ng\n\n## Glossary\n- **Receipt**: r\n\n'; printf "$P"; tail_; } > "$r/docs/plans/st3.md"
pc 0 "pass docs/plans/st3.md" st3 "rule 5 a Status line right under the title passes"
{ printf '# Plan: x\n\nStatus: draft\n\n## Goal\n- **Status**: where it stands\n\n## Glossary\n- **Receipt**: r\n\n'; printf "$P"; tail_; } > "$r/docs/plans/st3.md"
pc 1 "line 6 reads like another Status line" st3 "rule 5 a '- **Status**:' entry outside the Glossary fails"
# rule 1: line breaks and invisible characters
{ printf '\xef\xbb\xbf'; hdr "Status: built"; printf '## Scenarios\n\n### Ok @test(tests/run.sh::plan-ok)\nGiven it works.\n'; tail_; } > "$r/docs/plans/bom.md"
pc 0 "pass docs/plans/bom.md" bom "rule 1 a leading BOM passes"
for v in '\r' '\xe2\x80\xa8' '\xe2\x80\xa9' '\xc2\x85'; do
  sp br 1 "a line break other than LF or CRLF" "rule 1 an odd line break fails: $v" "### Not done @planned${v}Given x.\n"
done
sp br 1 "still @planned" "rule 1 lines split at a lone CR are still read" "### Ok2 @test(tests/run.sh::plan-ok)\rGiven it.\r\r### Not done @planned\rGiven x.\n"
for v in '\xe2\x80\x8b' '\xe2\x80\xae' '\xc2\xad' '\xe2\x81\xa0' '\x1b'; do
  sp cf 1 "an invisible format or control character" "rule 1 a format or control character outside code fails: $v" "### Refunds are idempotent @test(tests/run.sh::plan-ok)\nGiven a re${v}fund.\n"
done
sp cf 0 "pass docs/plans/cf.md" "rule 1 a zero-width character inside a code span passes" "### Refunds are idempotent @test(tests/run.sh::plan-ok)\nGiven \`a\xe2\x80\x8bb\`.\n"
{ hdr "Status: built"; printf '## Scenarios\n\n### Ok @test(tests/run.sh::plan-ok)\nGiven it works.\n'; tail_; printf '\n```\na\xe2\x80\x8bb\n```\n'; } > "$r/docs/plans/cf2.md"
pc 0 "pass docs/plans/cf2.md" cf2 "rule 1 a zero-width character inside a fence passes"
sp cf3 1 "U+200B" "rule 1 an escaped backtick does not hide a zero-width character" "### Refunds are idempotent @test(tests/run.sh::plan-ok)\nGiven \\\\\`a\xe2\x80\x8b\`.\n"
# rule 4: the Scenarios line grammar
sp g4 0 "pass docs/plans/g4.md" "rule 4 prose starting with a letter, digit, backtick or emphasis passes" "### Refunds are idempotent @test(tests/run.sh::plan-ok)\nGiven a refund.\n3 retries happen.\n\`make\` runs.\n*When* it runs\n**Then** it works\n_And_ it stays\n\xef\xbc\xa1 fullwidth letter.\n"
for v in '1. item' '1) item' '* item' '- item' '+ item' '> quote' '| a | b |' '  indented' '\tindented' '***' '___' '* * *' '[a]: https://example.com' '[^1]: note' '#### Deeper' '# Top' '\\### escaped' '*' ':-- | --' '\x26copy; x'; do
  sp g4 1 "line 18: " "rule 4 a non-prose line under Scenarios fails: $v" "### Refunds are idempotent @test(tests/run.sh::plan-ok)\nGiven a refund.\n${v}\n"
done
sp g4 1 "line 18: an HTML comment under '## Scenarios'" "rule 4 an HTML comment under Scenarios fails" "### Refunds are idempotent @test(tests/run.sh::plan-ok)\nGiven a refund.\n<!-- note -->\n"
sp g4 1 "line 16: empty scenario" "rule 4 a scenario with no prose line fails" "### Refunds are idempotent @test(tests/run.sh::plan-ok)\n\n### Partial refunds @planned\nGiven x.\n"
sp g4 1 "line 16: empty scenario" "rule 4 a last scenario with no prose line fails" "### Refunds are idempotent @test(tests/run.sh::plan-ok)\n"
# critic F1: why a docs/plans file was checked
r1=$(newrepo f1); mkdir -p "$r1/docs/plans"; printf '# Design notes\n\nSome text.\n\n### Scenarios\n\nIdeas.\n' > "$r1/docs/plans/notes.md"
out=$(cd "$r1" && fv plan-check); t "F1 the first failure says why the file was checked" 1 "fail docs/plans/notes.md: checked as a factory plan (Scenarios heading at line 5; move the file out of docs/plans to skip it): " $? "$out"
[ "$(printf '%s\n' "$out" | grep -c 'checked as a factory plan')" = 1 ] && ok "F1 the reason is given once" || bad "F1 the reason is given once" "$out"
out=$(cd "$r1" && fv plan-check docs/plans/notes.md); case "$out" in *"checked as a factory plan"*) bad "F1 a file named explicitly has no reason prefix" "$out";; *) t "F1 a file named explicitly has no reason prefix" 1 "fail docs/plans/notes.md" 1 "$out";; esac
# critic F2: _Avoid_ parsing
av() { { printf '# Plan: x\n\nStatus: draft\n\n## Goal\ng\n\n## Glossary\n- **Amount**: money. %s\n\n## Scenarios\n\n### %s @planned\nGiven x.\n' "$1" "$2"; tail_; } > "$r/docs/plans/av.md"; pc "$3" "$4" av "$5"; }
av '_avoid_: total' 'The total is shown' 1 "'total', which the glossary entry Amount says to avoid" "F2 a lower-case _avoid_ label is read"
av '**AVOID**: total' 'The total is shown' 1 "says to avoid" "F2 an upper-case bold avoid label is read"
av '_Avoid_: "total", `sum`' 'The sum is shown' 1 "'sum', which the glossary entry Amount" "F2 quotes and backticks around items are stripped"
av $'_Avoid_: \xe2\x80\x9ctotal\xe2\x80\x9d' 'The total is shown' 1 "'total', which" "F2 curly quotes around items are stripped"
av '_Avoid_: total; sum' 'The sum is shown' 1 "'sum', which" "F2 items split on ;"
av '_Avoid_: total' 'The totals are shown' 1 "'total', which" "F2 a plural with s matches"
av '_Avoid_: box' 'The boxes are shown' 1 "'box', which" "F2 a plural with es matches"
av '_Avoid_: total' 'The totality is shown' 0 "pass" "F2 a longer word does not match"
av '_Avoid_: total, , sum' 'Shown' 1 "an empty _Avoid_ item" "F2 an empty item fails"
av '_Avoid_:' 'Shown' 1 "an empty _Avoid_ item" "F2 an _Avoid_ label with no items fails"
rm -f "$r"/docs/plans/*.md
# plans that must keep passing: the kit's own plan and a filled-in write-plan template
out=$(fv plan-check --root "$repo" "$repo/docs/plans/pdd-kit-verification.md"); t "the kit's own plan passes" 0 "pass" $? "$out"
{ printf '# Plan: refund idempotency\n\nStatus: draft\n\n## Goal\nA refund request sent twice pays out once, so customers are not paid twice when a client retries.\n\n'
  printf '## Glossary\n- **Refund**: money returned for one order, for example `REF-1001` for order `ORD-7`. _Avoid_: chargeback, reversal\n- **Idempotency key**: a client-chosen string sent with a request. _Avoid_: nonce\n\n'
  printf '## Scenarios\n### A repeated refund pays once @planned\nGiven a refund for order `ORD-7` with idempotency key `k1` has been paid\nWhen the same request arrives again with key `k1`\nThen no second payment is made and the first refund is returned\n\n'
  printf '### A refund without a key is refused @planned\nGiven a refund request with no idempotency key\nWhen it arrives\nThen it is refused with status `400`\n\n'
  printf '## Out of scope\n- Partial refunds.\n\n## Assumptions\n- TRUSTED: the payments API returns an error on a duplicate payout id, per its docs.\n'; } > "$r/docs/plans/filled.md"
pc 0 "pass docs/plans/filled.md" filled "a filled-in write-plan template passes"
skill="$repo/.agents/skills/write-plan/SKILL.md"
if [ -f "$skill" ]; then
  python3 -I - "$skill" "$r/docs/plans/tmpl.md" <<'PY'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
m = re.search(r"\n( *)```\n( *# Plan: .*?)\n\1```", text, re.S)
body = "\n".join(l[len(m.group(1)):] for l in m.group(2).split("\n")) + "\n" if m else ""
n = [0]
def fill(_):
    n[0] += 1
    return "Word" + "".join(chr(97 + int(d)) for d in str(n[0]))
open(sys.argv[2], "w", encoding="utf-8").write(re.sub(r"\{[^{}\n]*\}|<[^<>\n]*>", fill, body))
PY
  pc 0 "pass docs/plans/tmpl.md" tmpl "the write-plan template with its placeholders filled passes"
else bad "the write-plan template is present" "$skill"; fi
rm -f "$r"/docs/plans/*.md

# MEDIUM: staging other content than is on disk makes a receipt stale; LOW: core.ignorecase cannot hide a file
g=$(newrepo idx); echo 'print("ok")' > "$g/app.py"; printf 'python3 app.py | grep -q ok\n' > "$g/check.sh"; commit "$g"
(cd "$g" && python3 -I "$V" receipt record --name check -- bash check.sh >/dev/null 2>&1)
cp "$g/app.py" "$tmp/good.py"; echo 'raise SystemExit(1)' > "$g/app.py"; git -C "$g" add app.py; cp "$tmp/good.py" "$g/app.py"
out=$(cd "$g" && fv receipt check --expect-cmd "bash check.sh" check); t "MEDIUM staged content that differs from disk is never a pass" 2 "the staged copy of app.py differs" $? "$out"
git -C "$g" add app.py
out=$(cd "$g" && fv receipt check check); t "MEDIUM restaging the recorded content passes again" 0 "pass check" $? "$out"
echo '# note' >> "$g/check.sh"; (cd "$g" && python3 -I "$V" receipt record --name check -- bash check.sh >/dev/null 2>&1); git -C "$g" add check.sh
out=$(cd "$g" && fv receipt check check); t "G1 staging the recorded bytes after recording still passes" 0 "pass check" $? "$out"
git -C "$g" commit -qm y
out=$(cd "$g" && fv receipt check check); t "G1 committing the recorded bytes still passes" 0 "pass check" $? "$out"
echo '# again' >> "$g/check.sh"
out=$(cd "$g" && fv receipt check check); t "G1 an unstaged edit after recording is stale" 1 "stale check" $? "$out"
g=$(newrepo rmc); echo k > "$g/k.txt"; echo a > "$g/a.txt"; commit "$g"
(cd "$g" && python3 -I "$V" receipt record --name t -- true >/dev/null 2>&1); git -C "$g" rm -q --cached k.txt
out=$(cd "$g" && fv receipt check t); t "R5 a staged deletion of a file still on disk is never a pass" 2 "k.txt is staged for deletion but still on disk" $? "$out"
git -C "$g" commit -qm drop
out=$(cd "$g" && fv receipt check t); t "R5 after committing the deletion the file still on disk counts as untracked (documented limit)" 0 "pass t" $? "$out"
g=$(newrepo prestaged); echo good > "$g/app.txt"; commit "$g"; echo bad > "$g/app.txt"; git -C "$g" add app.txt; echo good > "$g/app.txt"
out=$(cd "$g" && fv receipt record --name t -- true); t "R5 record refuses while a staged copy differs from disk" 2 "the command was not run" $? "$out"
g=$(newrepo conflict); echo base > "$g/c.txt"; commit "$g"; git -C "$g" checkout -qb other; echo theirs > "$g/c.txt"; commit "$g"
git -C "$g" checkout -q -; echo ours > "$g/c.txt"; commit "$g"; git -C "$g" merge -q other >/dev/null 2>&1
out=$(cd "$g" && fv receipt record --name t -- true); t "R5 record refuses during a merge conflict" 2 "merge conflict" $? "$out"
s=$(newrepo subsrc); echo s > "$s/s.txt"; commit "$s"; echo s2 > "$s/s.txt"; commit "$s"; old=$(git -C "$s" rev-parse HEAD~1)
g=$(newrepo super); git -C "$g" -c protocol.file.allow=always submodule -q add "$s" sub >/dev/null 2>&1; commit "$g"
(cd "$g" && python3 -I "$V" receipt record --name t -- true >/dev/null 2>&1); git -C "$g" update-index --cacheinfo "160000,$old,sub"
out=$(cd "$g" && fv receipt check t); t "R5 a staged submodule pointer other than its checkout is never a pass" 2 "the staged copy of sub differs" $? "$out"

# ---------------------------------------------------------------- round 4: second Scenarios headings, ignored plans
r4=$(newrepo r4); mkdir -p "$r4/tests"; printf '#!/bin/sh
# case-a
' > "$r4/tests/t.sh"
n=0
for hd in '## *Scenarios*' '## [Scenarios](#scenarios)' '## `Scenarios`' "## Scenarios$(printf '\302\240')" '# Scenarios' '## Scenarios (continued)' '## \Scenarios'; do
  n=$((n+1)); plan "$r4/docs/plans/h$n.md" built "Done @test(tests/t.sh::case-a)"
  printf '\n%s\n\n### Refunds are idempotent\nGiven a refund\nWhen it repeats\nThen nothing happens\n' "$hd" >> "$r4/docs/plans/h$n.md"
  out=$(cd "$r4" && fv plan-check "docs/plans/h$n.md"); t "R4 second Scenarios heading form $n fails" 1 "fail docs/plans/h$n.md" $? "$out"
  rm -f "$r4/docs/plans/h$n.md"
done
plan "$r4/docs/plans/h.md" draft "x @planned"; printf '\n### Notes\nSome text\n' >> "$r4/docs/plans/h.md"
out=$(cd "$r4" && fv plan-check docs/plans/h.md); t "R4 a ### heading outside Scenarios fails" 1 "outside '## Scenarios'" $? "$out"
rm -f "$r4/docs/plans/h.md"
plan "$r4/docs/plans/ok.md" draft "x @planned"; commit "$r4"
mkdir -p "$r4/docs/plans/wip"; printf '*\n' > "$r4/docs/plans/wip/.gitignore"; plan "$r4/docs/plans/wip/bad.md" built "Not done @planned"
out=$(cd "$r4" && fv plan-check); t "R4 a gitignored plan fails plan-check" 1 "ignored by git" $? "$out"
rm -rf "$r4/docs/plans/wip"; mkdir -p "$r4/.git/info"; echo 'docs/plans/ex.md' >> "$r4/.git/info/exclude"; plan "$r4/docs/plans/ex.md" draft "x @planned"
out=$(cd "$r4" && fv plan-check); t "R4 a plan in info/exclude fails plan-check" 1 "fail docs/plans/ex.md: this plan is ignored by git" $? "$out"
g=$(newrepo ic); printf 'test:\n\ttrue\n' > "$g/Makefile"; commit "$g"; git -C "$g" config core.ignorecase true
(cd "$g" && python3 -I "$V" receipt record --name t -- true >/dev/null 2>&1); printf 'test:\n\tfalse\n' > "$g/makefile"
out=$(cd "$g" && fv receipt check t); t "LOW core.ignorecase=true does not hide an untracked case variant" 1 "stale t" $? "$out"
g=$(newrepo v2); echo a > "$g/a"; commit "$g"; mkdir -p "$g/.factory/receipts"
printf '{"version":2,"name":"check","command":["true"],"exit":0,"output_tail":[],"fingerprint":"sha256:x","recorded_at":"x"}\n' > "$g/.factory/receipts/check.json"
out=$(cd "$g" && fv receipt check check); t "version-2 receipt reads stale" 1 "stale check (recorded by an older factory-verify (receipt version 2)" $? "$out"

[ "$fail" = 0 ] && echo "verify: all passed" || echo "verify: FAILED"
exit "$fail"
