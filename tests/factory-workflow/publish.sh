#!/usr/bin/env bash
# shellcheck disable=SC2016
# Behavior tests for scripts/factory-publish.sh with a local bare remote and a stub gh. Usage: bash tests/factory-workflow/publish.sh
set -u
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd); fail=0
d=$(mktemp -d); trap 'rm -rf "$d"' EXIT
export GIT_AUTHOR_DATE="2026-01-01T00:00:00Z" GIT_COMMITTER_DATE="2026-01-01T00:00:00Z" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
printf '#!/usr/bin/env bash\necho "$@" >> "$GH_LOG"\nwhile [ $# -gt 0 ]; do [ "$1" = --body-file ] && cat "$2" >> "$GH_LOG"; shift; done\n' > "$d/gh"; chmod +x "$d/gh"
mkrepo() { # builds $d/work (agent clone) and $d/remote.git, prints nothing
  rm -rf "$d/work" "$d/remote.git" "$d/pub" "$d/art"; mkdir -p "$d/art"
  git init -q -b main "$d/work"; (cd "$d/work" && mkdir -p src .claude/hooks && echo a > src/a && echo h > .claude/hooks/h.sh && git add -A && git commit -qm base)
  git init -q --bare "$d/remote.git"; cp -r "$d/work" "$d/pub"
  base=$(git -C "$d/work" rev-parse HEAD)
}
run() { # name want(0|1) expect-grep-in-gh-log
  : > "$d/log"
  (cd "$d/pub" && GH="$d/gh" GH_LOG="$d/log" PUSH_URL="$d/remote.git" ART="$d/art" BASE_SHA="$base" N=7 BASE=main REPO=o/r AGENT_RESULT="${AGENT_RESULT:-success}" bash "$root/scripts/factory-publish.sh" >/dev/null 2>&1); rc=$?
  if [ "$rc" = "$2" ] && grep -q -- "$3" "$d/log"; then echo "ok   $1"; else echo "FAIL $1 (rc=$rc, log: $(tr '\n' '|' < "$d/log"))"; fail=1; fi
}
bundle() { (cd "$d/work" && git bundle create "$d/art/result.bundle" "$base..HEAD" 2>/dev/null); }
mkrepo; (cd "$d/work" && echo b >> src/a && git commit -qam change); bundle; echo body > "$d/art/pr-body.md"
run "clean change publishes a draft PR" 0 "pr create --draft"
if git -C "$d/remote.git" rev-parse -q --verify refs/heads/factory/issue-7 >/dev/null; then echo "ok   branch pushed"; else echo "FAIL branch not pushed"; fail=1; fi
mkrepo; (cd "$d/work" && git mv .claude/hooks/h.sh src/h.sh && git commit -qm mv); bundle
run "rename out of .claude/hooks is refused" 1 "protected paths"
mkrepo; (cd "$d/work" && mkdir -p ".github/wörk" && echo x > ".github/wörk/w.yml" && git add -A && git commit -qm gh); bundle
run "new .github file is refused" 1 "protected paths"
mkrepo; (cd "$d/work" && echo 'k=sk-ant-api03-aaaaaaaaaaaaaaaaaaaa' > src/k && git add -A && git commit -qm k); bundle
run "secret in diff is refused" 1 "secret"
mkrepo; (cd "$d/work" && echo b >> src/a && git commit -qam c); bundle; (cd "$d/pub" && echo m > m && git add m && git commit -qm moved)
run "moved default branch still publishes" 0 "pr create --draft"
mkrepo; echo "Which crate?" > "$d/art/question.md"
run "question is posted as a comment" 0 "issue comment 7"
mkrepo
run "no bundle comments instead of failing" 0 "ended without a change"
mkrepo; (cd "$d/work" && mkdir -p .Claude && echo x > .Claude/settings.local.json && git add -A && git commit -qm case); bundle
run "mixed-case .Claude is refused" 1 "protected paths"
mkrepo; (cd "$d/work" && { echo 'k=sk-ant-api03-aaaaaaaaaaaaaaaaaaaa'; head -c 200000 /dev/zero | tr '\0' 'a' | fold -w 80; } > src/big && git add -A && git commit -qm big); bundle
run "secret hidden in a large diff is refused" 1 "secret"
mkrepo; echo "key sk-ant-api03-aaaaaaaaaaaaaaaaaaaa" > "$d/art/question.md"
run "secret in question is not posted" 1 "secret"
mkrepo; (cd "$d/work" && echo b >> src/a && git commit -qam c); bundle; echo "Which crate?" > "$d/art/question.md"
run "question goes into the PR body" 0 "Question from the agent"
AGENT_RESULT=failure run "partial run is flagged" 0 "Partial run"
rm "$d/art/question.md"; echo "k sk-ant-api03-aaaaaaaaaaaaaaaaaaaa" > "$d/art/pr-body.md"; run "secret PR body is withheld" 0 "withheld"
mkrepo; (cd "$d/work" && echo 'k=sk-ant-api03-aaaaaaaaaaaaaaaaaaaa' > src/k && echo b >> src/a && git add -A && git commit -qm add && git rm -q src/k && git commit -qm drop); bundle
run "secret added then deleted is not published in history" 0 "pr create --draft"
if [ "$(git -C "$d/remote.git" rev-list --count "$base..refs/heads/factory/issue-7")" = 1 ] && ! git -C "$d/remote.git" log -p refs/heads/factory/issue-7 | grep -q sk-ant; then echo "ok   published history is one clean commit"; else echo "FAIL history not squashed or leaks"; fail=1; fi
mkrepo; (cd "$d/work" && git init -q sub && (cd sub && echo x > x && git add x && git commit -qm s) && git add sub 2>/dev/null && git commit -qm gitlink); bundle
run "gitlink (nested repo) is refused" 1 "gitlink"
mkrepo; c=$(git -C "$d/work" rev-parse HEAD); (cd "$d/work" && git update-index --add --cacheinfo "160000,$c,vendor/x" && git commit -qm sub); bundle
run "submodule gitlink is refused" 1 "gitlink"
mkrepo; (cd "$d/work" && echo x > src/t && git add -A && git commit -qm add && git rm -q src/t && git commit -qm drop); bundle
run "no net change publishes nothing" 0 "no net change"
exit $fail
