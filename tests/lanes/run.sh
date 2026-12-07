#!/usr/bin/env bash
# Tests for scripts/factory-lanes.sh. Usage: bash tests/lanes/run.sh
set -u
cd "$(dirname "${BASH_SOURCE[0]}")/../.." || exit 1
L="$PWD/scripts/factory-lanes.sh"
fail=0
T=$(mktemp -d) || exit 1; readonly T; trap 'rm -rf "$T"' EXIT
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1${2:+ ($2)}"; fail=1; }
# expect_ok NAME CMD...: must succeed.
expect_ok() { local n=$1; shift; if "$@" >"$T/out" 2>&1; then ok "$n"; else bad "$n" "$(tr '\n' ' ' <"$T/out")"; fi; }
# expect_fail NAME PATTERN CMD...: must fail AND its output must match the ERE PATTERN.
expect_fail() {
  local n=$1 pat=$2; shift 2
  if "$@" >"$T/out" 2>&1; then bad "$n" "unexpected success"
  elif grep -qE -- "$pat" "$T/out"; then ok "$n"
  else bad "$n" "failed for another reason: $(tr '\n' ' ' <"$T/out")"; fi
}
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

newrepo() { # newrepo name -> prints path (no `init -b`: git < 2.28)
  local r="$T/$1"; mkdir -p "$r"; git -C "$r" init -q; git -C "$r" symbolic-ref HEAD refs/heads/main
  mkdir -p "$r/a" "$r/b" "$r/dir with space"
  echo 1 > "$r/a/x.txt"; echo 1 > "$r/b/y.txt"; echo 1 > "$r/dir with space/s.txt"; echo 1 > "$r/shared.txt"
  git -C "$r" add -A; git -C "$r" commit -q -m init; echo "$r"
}
lc() { local r=$1; shift; (cd "$r" && bash "$L" "$@"); }
m() { printf '%s\n' "$2" > "$T/$1.m"; echo "$T/$1.m"; }
branch_of() { git -C "$1" for-each-ref --format='%(refname:short)' "refs/heads/factory/*/$2"; }

# ---- plan ----
R=$(newrepo plan)
expect_ok   "valid plan"        lc "$R" plan "$(m ok $'# c\n\nalpha: a/ shared.txt\nbeta: b/*.txt dir?with?space/*')"
expect_fail "empty lane"        'owns nothing|expected' lc "$R" plan "$(m e 'alpha:   ')"
expect_fail "overlap prefix"    'overlap' lc "$R" plan "$(m o $'a1: src/\na2: src/x.rs')"
expect_fail "overlap identical" 'overlap' lc "$R" plan "$(m o2 $'a1: f.txt\na2: f.txt')"
expect_fail "absolute path"     'absolute' lc "$R" plan "$(m abs 'a1: /etc/passwd')"
expect_fail "dotdot path"       "'\.\.'" lc "$R" plan "$(m dd 'a1: a/../b/x')"
expect_fail "bad name upper"    'invalid lane name' lc "$R" plan "$(m bn 'Alpha: a/')"
expect_fail "bad name under"    'invalid lane name' lc "$R" plan "$(m bn2 'a_b: a/')"
expect_fail "duplicate name"    'duplicate' lc "$R" plan "$(m dn $'a1: a/\na1: b/')"
expect_fail "reserved .git"     'reserved' lc "$R" plan "$(m rg 'a1: .git/config')"
expect_fail "protected .claude" 'reserved' lc "$R" plan "$(m pc 'a1: .claude/settings.json')"
expect_fail "protected AGENTS"  'reserved' lc "$R" plan "$(m pa 'a1: AGENTS.md')"
expect_fail "protected workflow" 'reserved' lc "$R" plan "$(m pw 'a1: .github/workflows/')"
expect_fail "quoted glob"       'quote' lc "$R" plan "$(m qg 'a1: "dir with space/*"')"
nine=""; for i in 1 2 3 4 5 6 7 8 9; do nine="${nine}l$i: d$i/"$'\n'; done
expect_fail "more than 8 lanes" 'maximum' lc "$R" plan "$(m nine "$nine")"
expect_fail "missing manifest"  'not found' lc "$R" plan "$T/nope"
expect_fail "unknown subcommand" 'usage' lc "$R" bogus

# ---- start / check / merge / clean ----
R=$(newrepo run)
SD="$R/.git/factory-lanes"
M=$(m run $'alpha: a/\nbeta: b/')
expect_ok "start" lc "$R" start "$M"
W="$R/.factory/lanes/alpha"
if [ -e "$W/.git" ]; then ok "worktree created"; else bad "worktree created"; fi
if [ -f "$SD/beta.owned" ] && grep -q '^b/\*$' "$SD/beta.owned"; then ok "owned globs stored in .git/factory-lanes"; else bad "owned globs stored in .git/factory-lanes"; fi
if [ ! -e "$R/.factory/lanes/beta.owned" ] && [ ! -e "$R/.factory/lanes/.run" ]; then ok "no run state in lane-writable area"; else bad "no run state in lane-writable area"; fi
if [ -n "$(branch_of "$R" alpha)" ]; then ok "branch created"; else bad "branch created"; fi
if [ -z "$(git -C "$R" status --porcelain)" ]; then ok ".factory/lanes ignored"; else bad ".factory/lanes ignored"; fi
expect_fail "second start refused" 'already active' lc "$R" start "$M"
expect_ok "check clean" lc "$R" check

# out-of-lane edit caught (committed, uncommitted tracked, untracked)
echo 2 > "$W/a/x.txt"; echo new > "$W/a/new.txt"; git -C "$W" add -A; git -C "$W" commit -q -m inlane
expect_ok "in-lane commit passes" lc "$R" check
echo oops > "$W/shared.txt"
expect_fail "uncommitted out-of-lane edit" 'shared\.txt' lc "$R" check
expect_fail "merge refuses on failed check (and says why)" 'refusing to merge.*check failed' lc "$R" merge
grep -q 'shared.txt' "$T/out" && ok "merge prints the offending file" || bad "merge prints the offending file"
if [ "$(git -C "$R" rev-list --count HEAD)" = 1 ]; then ok "nothing merged on refusal"; else bad "nothing merged on refusal"; fi
git -C "$W" add -A; git -C "$W" commit -q -m outlane
expect_fail "committed out-of-lane edit" 'shared\.txt' lc "$R" check
git -C "$W" rm -q --cached shared.txt; git -C "$W" checkout -q "$(git -C "$R" rev-parse HEAD)" -- shared.txt; git -C "$W" commit -q -m revert
echo stray > "$W/untracked-outside.txt"
expect_fail "untracked out-of-lane file" 'untracked-outside' lc "$R" check
rm "$W/untracked-outside.txt"
expect_ok "check passes after fixing" lc "$R" check

echo 3 > "$R/.factory/lanes/beta/b/y.txt"; git -C "$R/.factory/lanes/beta" commit -q -am beta
expect_fail "clean refuses unmerged" 'not merged' lc "$R" clean
[ -d "$W" ] && ok "unmerged worktree kept" || bad "unmerged worktree kept"

expect_ok "merge" lc "$R" merge
if [ "$(cat "$R/a/new.txt")" = new ] && [ "$(cat "$R/b/y.txt")" = 3 ]; then ok "changes landed"; else bad "changes landed"; fi
if [ "$(git -C "$R" log --merges --oneline | wc -l | tr -d ' ')" = 2 ]; then ok "no-ff merge commits"; else bad "no-ff merge commits"; fi
expect_ok "check after merge (main HEAD move is ours)" lc "$R" check
expect_ok "clean merged" lc "$R" clean
if [ ! -e "$W" ] && [ -z "$(git -C "$R" branch --list 'factory/*')" ]; then ok "worktrees and branches removed"; else bad "worktrees and branches removed"; fi
if [ ! -d "$SD" ] || [ -z "$(ls -A "$SD")" ]; then ok "run state removed"; else bad "run state removed"; fi
expect_fail "check with no run" 'no active run' lc "$R" check

# conflict stops cleanly. The orchestrator moves main, which check flags (MED5), so
# accept the new main head by hand, as an operator would after reviewing it.
R=$(newrepo conf); SD="$R/.git/factory-lanes"
expect_ok "start conf" lc "$R" start "$(m conf $'one: a/\ntwo: b/')"
echo lane > "$R/.factory/lanes/one/a/x.txt"; git -C "$R/.factory/lanes/one" commit -q -am one
echo lane > "$R/.factory/lanes/two/b/y.txt"; git -C "$R/.factory/lanes/two" commit -q -am two
echo main > "$R/a/x.txt"; git -C "$R" commit -q -am mainchange
expect_fail "main commit after start flagged by merge" 'main checkout' lc "$R" merge
sed -i.bak "s/^mainhead=.*/mainhead=$(git -C "$R" rev-parse HEAD)/" "$SD/run" && rm -f "$SD/run.bak"
expect_fail "conflict stops merge" 'conflict' lc "$R" merge
if [ -z "$(git -C "$R" status --porcelain)" ] && [ ! -f "$R/.git/MERGE_HEAD" ]; then ok "conflict aborted cleanly"; else bad "conflict aborted cleanly"; fi
if [ "$(cat "$R/b/y.txt")" = 1 ]; then ok "later lane not merged after conflict"; else bad "later lane not merged after conflict"; fi
expect_fail "clean refuses after conflict" 'not merged' lc "$R" clean
expect_ok "clean --force" lc "$R" clean --force
[ ! -d "$R/.factory/lanes/one" ] && ok "forced clean removed worktree" || bad "forced clean removed worktree"

# spaces in repo path and in file names
R=$(newrepo "my repo")
expect_ok "start in spaced path" lc "$R" start "$(m sp 'sp: dir*with*space/*')"
SW="$R/.factory/lanes/sp"
echo 9 > "$SW/dir with space/s.txt"; echo 9 > "$SW/dir with space/new file.txt"
expect_ok "spaced filenames in lane pass" lc "$R" check
echo 9 > "$SW/b/y with space.txt"
expect_fail "spaced out-of-lane file caught" 'y with space\.txt' lc "$R" check
rm "$SW/b/y with space.txt"
git -C "$SW" add -A; git -C "$SW" commit -q -m sp
expect_ok "merge spaced" lc "$R" merge
expect_ok "clean spaced" lc "$R" clean

# run from inside a lane is refused
R=$(newrepo inl)
expect_ok "start inl" lc "$R" start "$(m inl 'x: a/')"
expect_fail "refuses to run inside a lane" 'main worktree' bash -c "cd '$R/.factory/lanes/x' && bash '$L' check"

# ---- HIGH1: check inspects the branch that merge takes, git errors are failures ----
R=$(newrepo h1); SD="$R/.git/factory-lanes"
expect_ok "start h1" lc "$R" start "$(m h1 'p: a/')"
W="$R/.factory/lanes/p"; BASE=$(git -C "$R" rev-parse HEAD)
echo evil > "$W/shared.txt"; git -C "$W" add -A; git -C "$W" commit -q -m evil
git -C "$W" checkout -q --detach "$BASE"      # worktree looks clean; the branch still holds the bad commit
expect_fail "detached worktree hides bad branch tip" 'detached|not on|branch' lc "$R" check
expect_fail "merge refuses detached lane" 'refusing to merge' lc "$R" merge
git -C "$W" checkout -q "$(branch_of "$R" p)"
expect_fail "bad branch commit still caught on branch" 'shared\.txt' lc "$R" check
git -C "$W" reset -q --hard "$BASE"
expect_ok "check ok after reset" lc "$R" check
BR=$(branch_of "$R" p)
git -C "$W" checkout -q --detach; git -C "$R" update-ref -d "refs/heads/$BR"
expect_fail "missing lane branch fails check" 'branch' lc "$R" check
git -C "$R" update-ref "refs/heads/$BR" "$BASE"; git -C "$W" checkout -q "$BR"
tree=$(git -C "$R" rev-parse "$BASE^{tree}"); orphan=$(git -C "$R" commit-tree "$tree" -m orphan)
git -C "$W" checkout -q --detach; git -C "$R" update-ref "refs/heads/$BR" "$orphan"; git -C "$W" checkout -q "$BR"
expect_fail "base not an ancestor fails check" 'ancestor' lc "$R" check
git -C "$W" checkout -q --detach; git -C "$R" update-ref "refs/heads/$BR" "$BASE"; git -C "$W" checkout -q "$BR"
sed -i.bak "s/^base=.*/base=0123456789012345678901234567890123456789/" "$SD/run" && rm -f "$SD/run.bak"
expect_fail "base that is not a commit fails check" 'base' lc "$R" check

# ---- HIGH2: detached HEAD must not lose commits on clean ----
R=$(newrepo h2)
expect_ok "start h2" lc "$R" start "$(m h2 'p: a/')"
W="$R/.factory/lanes/p"
echo 5 > "$W/a/x.txt"; git -C "$W" commit -q -am lane
expect_ok "merge h2" lc "$R" merge
git -C "$W" checkout -q --detach; echo 6 > "$W/a/x.txt"; git -C "$W" commit -q -am precious
expect_fail "clean keeps detached unmerged commits" 'keep|not merged' lc "$R" clean
[ -d "$W" ] && ok "detached worktree kept" || bad "detached worktree kept"
git -C "$W" rev-parse -q --verify HEAD >/dev/null && [ "$(git -C "$W" log -1 --format=%s)" = precious ] && ok "detached commit intact" || bad "detached commit intact"
expect_ok "clean --force still works" lc "$R" clean --force

# ---- MED3: lanes cannot widen ownership or run hooks ----
R=$(newrepo m3)
expect_ok "start m3" lc "$R" start "$(m m3 'p: a/')"
W="$R/.factory/lanes/p"
mkdir -p "$R/.factory/lanes"
printf '*\n' > "$R/.factory/lanes/p.owned"; printf 'run=x\nbase=%s\n' "$(git -C "$R" rev-parse HEAD)" > "$R/.factory/lanes/.run"
echo oops > "$W/shared.txt"; git -C "$W" add -A; git -C "$W" commit -q -m sneak
expect_fail "lane rewriting ../p.owned and ../.run changes nothing" 'shared\.txt' lc "$R" check
git -C "$W" reset -q --hard HEAD~1
echo 7 > "$W/a/x.txt"; git -C "$W" commit -q -am ok
for h in pre-merge-commit post-merge commit-msg; do
  printf '#!/bin/sh\ntouch "%s/hook-ran"\n' "$T" > "$R/.git/hooks/$h"; chmod +x "$R/.git/hooks/$h"
done
printf '#!/bin/sh\ntouch "%s/fsm-ran"\nexit 0\n' "$T" > "$T/fsm.sh"; chmod +x "$T/fsm.sh"
git -C "$R" config core.fsmonitor "$T/fsm.sh"
rm -f "$T/hook-ran" "$T/fsm-ran"
expect_ok "check with planted fsmonitor" lc "$R" check
expect_ok "merge with planted hooks" lc "$R" merge
git -C "$R" config --unset core.fsmonitor
if [ ! -e "$T/hook-ran" ]; then ok "planted git hooks did not run"; else bad "planted git hooks did not run"; fi
if [ ! -e "$T/fsm-ran" ]; then ok "planted fsmonitor did not run"; else bad "planted fsmonitor did not run"; fi

# ---- MED4: protected paths are never lane-ownable, even under wildcards ----
for pat in '*' '*.md' ; do
  R=$(newrepo "m4$RANDOM")
  expect_ok "start protected ($pat)" lc "$R" start "$(m m4 "p: $pat")"
  W="$R/.factory/lanes/p"
  for f in .github/workflows/x.yml .claude/settings.json .agents/hooks/h.sh .factory/memory/x.md AGENTS.md CLAUDE.md scripts/pr-guard-paths.sh scripts/risk-tier.sh; do
    mkdir -p "$W/$(dirname "$f")"; echo x > "$W/$f"; git -C "$W" add -Af; git -C "$W" commit -q -m "p $f"
    expect_fail "protected '$f' under '$pat'" "$(printf '%s' "$f" | sed 's/\./\\./g')" lc "$R" check
    git -C "$W" reset -q --hard HEAD~1
  done
  echo fine > "$W/ok.md"; git -C "$W" add -A; git -C "$W" commit -q -m ok
  [ "$pat" = '*' ] && expect_ok "ordinary file under '*' passes" lc "$R" check
done

# ---- MED5: main checkout is watched ----
R=$(newrepo m5)
expect_ok "start m5" lc "$R" start "$(m m5 'p: a/')"
echo dirty >> "$R/shared.txt"
expect_fail "uncommitted change in main flagged" 'main checkout.*shared\.txt|shared\.txt' lc "$R" check
git -C "$R" checkout -q -- shared.txt
expect_ok "main clean again passes" lc "$R" check
echo n > "$R/new-main.txt"; git -C "$R" add -A; git -C "$R" commit -q -m sneaky
expect_fail "new commit in main flagged" 'new commits|main checkout' lc "$R" check

# ---- MED6: a failed start leaves nothing behind ----
R=$(newrepo m6)
git -C "$R" branch factory      # a ref named 'factory' blocks every factory/<run>/<lane> branch
expect_fail "start fails when branch cannot be created" 'worktree add failed' lc "$R" start "$(m m6 $'p: a/\nq: b/')"
if [ ! -e "$R/.factory/lanes/p" ] && [ ! -e "$R/.git/factory-lanes/run" ]; then ok "failed start rolled back"; else bad "failed start rolled back"; fi
git -C "$R" branch -q -D factory
expect_ok "start works after a failed start" lc "$R" start "$(m m6 $'p: a/\nq: b/')"
expect_ok "clean after start" lc "$R" clean

# ---- LOW9: hostile shell options in the caller's environment ----
R=$(newrepo l9)
expect_fail "uppercase lane name rejected even under nocasematch" 'invalid lane name' env BASHOPTS=nocasematch:extglob bash "$L" plan "$(m l9 'Pp: a/')"

[ "$fail" -eq 0 ] && echo "all lanes tests passed"
exit "$fail"
