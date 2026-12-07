#!/usr/bin/env bash
# Tests for scripts/factory-lanes.sh. Usage: bash tests/lanes/run.sh
set -u
cd "$(dirname "${BASH_SOURCE[0]}")/../.." || exit 1
L="$PWD/scripts/factory-lanes.sh"
fail=0
T=$(mktemp -d) || exit 1; readonly T; trap 'rm -rf "$T"' EXIT
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1${2:+ ($2)}"; fail=1; }
expect_ok()   { local n=$1; shift; if "$@" >"$T/out" 2>&1; then ok "$n"; else bad "$n" "$(tr '\n' ' ' <"$T/out")"; fi; }
expect_fail() { local n=$1; shift; if "$@" >"$T/out" 2>&1; then bad "$n" "unexpected success"; else ok "$n"; fi; }
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

newrepo() { # newrepo name -> prints path
  local r="$T/$1"; mkdir -p "$r"; git -C "$r" init -q -b main
  mkdir -p "$r/a" "$r/b" "$r/dir with space"
  echo 1 > "$r/a/x.txt"; echo 1 > "$r/b/y.txt"; echo 1 > "$r/dir with space/s.txt"; echo 1 > "$r/shared.txt"
  git -C "$r" add -A; git -C "$r" commit -q -m init; echo "$r"
}
lc() { local r=$1; shift; (cd "$r" && bash "$L" "$@"); }
m() { printf '%s\n' "$2" > "$T/$1.m"; echo "$T/$1.m"; }

# plan
R=$(newrepo plan)
expect_ok   "valid plan"        lc "$R" plan "$(m ok $'# c\n\nalpha: a/ shared.txt\nbeta: b/*.txt "dir with space/*"')"
expect_fail "empty lane"        lc "$R" plan "$(m e 'alpha:   ')"
expect_fail "overlap prefix"    lc "$R" plan "$(m o $'a1: src/\na2: src/x.rs')"
expect_fail "overlap identical" lc "$R" plan "$(m o2 $'a1: f.txt\na2: f.txt')"
expect_fail "absolute path"     lc "$R" plan "$(m abs 'a1: /etc/passwd')"
expect_fail "dotdot path"       lc "$R" plan "$(m dd 'a1: a/../b/x')"
expect_fail "bad name upper"    lc "$R" plan "$(m bn 'Alpha: a/')"
expect_fail "bad name under"    lc "$R" plan "$(m bn2 'a_b: a/')"
expect_fail "duplicate name"    lc "$R" plan "$(m dn $'a1: a/\na1: b/')"
expect_fail "reserved .git"     lc "$R" plan "$(m rg 'a1: .git/config')"
nine=""; for i in 1 2 3 4 5 6 7 8 9; do nine="${nine}l$i: d$i/"$'\n'; done
expect_fail "more than 8 lanes" lc "$R" plan "$(m nine "$nine")"
expect_fail "missing manifest"  lc "$R" plan "$T/nope"
expect_fail "unknown subcommand" lc "$R" bogus

# start / check / merge / clean
R=$(newrepo run)
M=$(m run $'alpha: a/\nbeta: b/')
expect_ok "start" lc "$R" start "$M"
[ -d "$R/.factory/lanes/alpha/.git" ] || [ -f "$R/.factory/lanes/alpha/.git" ] && ok "worktree created" || bad "worktree created"
[ -f "$R/.factory/lanes/beta.owned" ] && grep -q '^b/\*$' "$R/.factory/lanes/beta.owned" && ok "owned file written" || bad "owned file written"
git -C "$R" branch --list 'factory/*/alpha' | grep -q . && ok "branch created" || bad "branch created"
[ -z "$(git -C "$R" status --porcelain)" ] && ok ".factory/lanes ignored" || bad ".factory/lanes ignored"
expect_fail "second start refused" lc "$R" start "$M"
expect_ok "check clean" lc "$R" check

# out-of-lane edit caught (committed, uncommitted tracked, untracked)
W="$R/.factory/lanes/alpha"
echo 2 > "$W/a/x.txt"; echo new > "$W/a/new.txt"; git -C "$W" add -A; git -C "$W" commit -q -m inlane
expect_ok "in-lane commit passes" lc "$R" check
echo oops > "$W/shared.txt"
expect_fail "uncommitted out-of-lane edit" lc "$R" check
grep -q 'shared.txt' "$T/out" && ok "names the offending file" || bad "names the offending file"
expect_fail "merge refuses on failed check" lc "$R" merge
[ "$(git -C "$R" rev-list --count HEAD)" = 1 ] && ok "nothing merged on refusal" || bad "nothing merged on refusal"
git -C "$W" add -A; git -C "$W" commit -q -m outlane
expect_fail "committed out-of-lane edit" lc "$R" check
git -C "$W" rm -q --cached shared.txt; git -C "$W" checkout -q "$(git -C "$R" rev-parse HEAD)" -- shared.txt; git -C "$W" commit -q -m revert
echo stray > "$W/untracked-outside.txt"
expect_fail "untracked out-of-lane file" lc "$R" check
rm "$W/untracked-outside.txt"
expect_ok "check passes after fixing" lc "$R" check

echo 3 > "$R/.factory/lanes/beta/b/y.txt"; git -C "$R/.factory/lanes/beta" commit -q -am beta
# clean refuses unmerged
expect_fail "clean refuses unmerged" lc "$R" clean
[ -d "$W" ] && ok "unmerged worktree kept" || bad "unmerged worktree kept"

# merge ok
expect_ok "merge" lc "$R" merge
[ "$(cat "$R/a/new.txt")" = new ] && [ "$(cat "$R/b/y.txt")" = 3 ] && ok "changes landed" || bad "changes landed"
[ "$(git -C "$R" log --merges --oneline | wc -l | tr -d ' ')" = 2 ] && ok "no-ff merge commits" || bad "no-ff merge commits"
expect_ok "clean merged" lc "$R" clean
[ ! -e "$W" ] && [ -z "$(git -C "$R" branch --list 'factory/*')" ] && ok "worktrees and branches removed" || bad "worktrees and branches removed"
expect_fail "check with no run" lc "$R" check

# conflict stops cleanly (two lanes cannot overlap by manifest, so conflict via base moving)
R=$(newrepo conf)
expect_ok "start conf" lc "$R" start "$(m conf $'one: a/\ntwo: b/')"
echo lane > "$R/.factory/lanes/one/a/x.txt"; git -C "$R/.factory/lanes/one" commit -q -am one
echo lane > "$R/.factory/lanes/two/b/y.txt"; git -C "$R/.factory/lanes/two" commit -q -am two
echo main > "$R/a/x.txt"; git -C "$R" commit -q -am mainchange
expect_fail "conflict stops merge" lc "$R" merge
[ -z "$(git -C "$R" status --porcelain)" ] && [ ! -f "$R/.git/MERGE_HEAD" ] && ok "conflict aborted cleanly" || bad "conflict aborted cleanly"
[ "$(cat "$R/b/y.txt")" = 1 ] && ok "later lane not merged after conflict" || bad "later lane not merged after conflict"
expect_fail "clean refuses after conflict" lc "$R" clean
expect_ok "clean --force" lc "$R" clean --force
[ ! -d "$R/.factory/lanes/one" ] && ok "forced clean removed worktree" || bad "forced clean removed worktree"

# spaces in repo path and in file names
R=$(newrepo "my repo")
expect_ok "start in spaced path" lc "$R" start "$(m sp $'sp: dir*with*space/*')"
SW="$R/.factory/lanes/sp"
echo 9 > "$SW/dir with space/s.txt"; echo 9 > "$SW/dir with space/new file.txt"
expect_ok "spaced filenames in lane pass" lc "$R" check
echo 9 > "$SW/b/y with space.txt"
expect_fail "spaced out-of-lane file caught" lc "$R" check
grep -q 'y with space.txt' "$T/out" && ok "spaced name reported whole" || bad "spaced name reported whole"
rm "$SW/b/y with space.txt"
git -C "$SW" add -A; git -C "$SW" commit -q -m sp
expect_ok "merge spaced" lc "$R" merge
expect_ok "clean spaced" lc "$R" clean

# run from inside a lane is refused
R=$(newrepo inl)
lc "$R" start "$(m inl 'x: a/')" >/dev/null 2>&1
expect_fail "refuses to run inside a lane" bash -c "cd '$R/.factory/lanes/x' && bash '$L' check"

[ "$fail" -eq 0 ] && echo "all lanes tests passed"
exit "$fail"
