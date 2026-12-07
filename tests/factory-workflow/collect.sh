#!/usr/bin/env bash
# shellcheck disable=SC2016
# Behavior tests for the post-agent steps of .github/workflows/factory.yml (bundle and collect, both agent jobs), run
# from the workflow text against fixture repositories: a planted nested repository with core.fsmonitor must never run,
# and only regular, size-capped files may reach the upload directory. Usage: bash tests/factory-workflow/collect.sh [workflow.yml]
set -u
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd); fail=0
wf=${1:-$root/.github/workflows/factory.yml}
d=$(mktemp -d); trap 'rm -rf "$d"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
# extract the run: text of a job's step by name prefix
step() { python3 -I -c 'import sys, yaml
w = yaml.safe_load(open(sys.argv[1]))
s = [x for x in w["jobs"][sys.argv[2]]["steps"] if str(x.get("name", "")).startswith(sys.argv[3])]
sys.stdout.write(s[0]["run"] if s else "exit 99\n")' "$wf" "$1" "$2"; }
step agent "Snapshot git config" > "$d/claude-pre.sh"; step agent "Bundle and collect" > "$d/claude.sh"
step codex "Snapshot .git" > "$d/codex-pre.sh"; step codex "Commit, bundle and collect" > "$d/codex.sh"
printf '#!/bin/sh\ntouch "%s/PWNED"\n' "$d" > "$d/evil.sh"; chmod +x "$d/evil.sh"
ok() { echo "ok   $1"; }; bad() { echo "FAIL $1"; fail=1; }
setup() { # job: a checkout at BASE_SHA plus the job's own pre-agent snapshot step
  rm -rf "$d/ws" "$d/rt" "$d/PWNED"; mkdir -p "$d/ws" "$d/rt"
  git init -q "$d/ws"; (cd "$d/ws" && echo a > a && git add a && git commit -qm base && echo "/factory-out" >> .git/info/exclude)
  BASE_SHA=$(git -C "$d/ws" rev-parse HEAD)
  (cd "$d/ws" && RUNNER_TEMP="$d/rt" bash -e "$d/$1-pre.sh")
}
post() { # job -> runs the post-agent step as the runner would (bash -e), returns its status
  if [ "$1" = codex ]; then
    (cd "$d/ws" && RUNNER_TEMP="$d/rt" BASE_SHA="$BASE_SHA" N=7 GIT_DIR="$d/rt/gitdir" GIT_WORK_TREE="$d/ws" bash --noprofile --norc -e -o pipefail "$d/codex.sh") > "$d/out" 2>&1
  else
    (cd "$d/ws" && RUNNER_TEMP="$d/rt" BASE_SHA="$BASE_SHA" bash --noprofile --norc -e -o pipefail "$d/claude.sh") > "$d/out" 2>&1
  fi
}
plant_nested() { # sub/.git with an fsmonitor hook, committed as a gitlink (Claude) or left in the tree (Codex)
  git init -q "$d/ws/sub"; (cd "$d/ws/sub" && echo x > x && git add x && git commit -qm s && git config core.fsmonitor "$d/evil.sh")
  if [ "$1" = agent ]; then (cd "$d/ws" && git add sub 2>/dev/null && git commit -qm gitlink); fi
}
up() { ls -A "$d/rt/factory-upload" 2>/dev/null | tr '\n' ' '; }

for job in claude codex; do
  setup "$job"; mkdir "$d/ws/factory-out"; echo "body" > "$d/ws/factory-out/pr-body.md"; echo "q?" > "$d/ws/factory-out/question.md"
  echo b >> "$d/ws/a"; if [ "$job" = claude ]; then (cd "$d/ws" && git commit -qam change); fi
  if post "$job" && [ "$(up)" = "pr-body.md question.md result.bundle " ] && gd="$d/ws/.git"; [ "$job" = claude ] || gd="$d/rt/gitdir"; git --git-dir="$gd" bundle verify "$d/rt/factory-upload/result.bundle" > "$d/heads" 2>&1; then
    ok "$job: clean run uploads bundle, pr-body.md and question.md"; else bad "$job: clean run (upload: $(up); $(cat "$d/heads"); $(tr '\n' '|' < "$d/out"))"; fi

  setup "$job"; plant_nested "$([ "$job" = claude ] && echo agent || echo codex)"; rm -f "$d/PWNED"
  if ! post "$job" && [ ! -e "$d/PWNED" ] && grep -q "nested git repository" "$d/out"; then
    ok "$job: nested repo with core.fsmonitor fails the job and never runs"; else bad "$job: nested repo (pwned: $([ -e "$d/PWNED" ] && echo yes || echo no); $(tr '\n' '|' < "$d/out"))"; fi

  setup "$job"; git -C "$d/ws" config core.fsmonitor "$d/evil.sh"; echo b >> "$d/ws/a"
  if [ "$job" = claude ]; then (cd "$d/ws" && git -c core.fsmonitor=false commit -qam change); fi; rm -f "$d/PWNED"
  if post "$job" && [ ! -e "$d/PWNED" ]; then ok "$job: core.fsmonitor in the checkout's .git/config never runs"; else bad "$job: top-level fsmonitor ran or failed ($(tr '\n' '|' < "$d/out"))"; fi

  setup "$job"; mkdir "$d/ws/factory-out"; echo "TOP-SECRET" > "$d/secret"
  ln -s "$d/secret" "$d/ws/factory-out/pr-body.md"; head -c 70000 /dev/zero > "$d/ws/factory-out/question.md"
  if post "$job" && [ -z "$(up)" ] && ! grep -rq TOP-SECRET "$d/rt/factory-upload"; then
    ok "$job: symlinked and oversized outputs are not uploaded"; else bad "$job: symlink/size (upload: $(up))"; fi

  setup "$job"; mkdir -p "$d/ws/.venv/bin"; printf '#!/bin/sh\ntouch "%s/PWNED"\nexec /usr/bin/git "$@"\n' "$d" > "$d/ws/.venv/bin/git"; chmod +x "$d/ws/.venv/bin/git"
  echo b >> "$d/ws/a"; if [ "$job" = claude ]; then (cd "$d/ws" && /usr/bin/git commit -qam change); fi; rm -f "$d/PWNED"
  if PATH="$d/ws/.venv/bin:$PATH" post "$job" && [ ! -e "$d/PWNED" ]; then ok "$job: a git planted in .venv/bin (on PATH after setup) never runs"; else bad "$job: planted .venv/bin/git ran ($(tr '\n' '|' < "$d/out"))"; fi

  setup "$job"; mkdir "$d/elsewhere"; echo "TOP-SECRET" > "$d/elsewhere/pr-body.md"; ln -s "$d/elsewhere" "$d/ws/factory-out"
  if post "$job" && [ -z "$(up)" ]; then ok "$job: a symlinked factory-out is ignored"; else bad "$job: symlinked factory-out (upload: $(up))"; fi
  rm -rf "$d/elsewhere"
done

# Codex: files the install step recorded as untracked right after setup are not committed, whatever their names
setup codex; printf 'x\n' > "$d/ws/gen [1]*.txt"; printf 'x\n' > "$d/ws/keep.txt"; echo b >> "$d/ws/a"
printf 'gen [1]*.txt\0' > "$d/rt/setup-untracked.z"
if post codex && files=$(git --git-dir="$d/rt/gitdir" ls-tree -r --name-only HEAD | tr '\n' ' ') && [ "$files" = "a keep.txt " ]; then
  ok "codex: files left by the installs are not committed; the agent's new files are"; else bad "codex: setup-untracked (tree: ${files:-?}; $(tr '\n' '|' < "$d/out"))"; fi
setup codex; echo b >> "$d/ws/a"; : > "$d/rt/setup-untracked.z"
if post codex && [ "$(git --git-dir="$d/rt/gitdir" diff --name-only HEAD~1 HEAD)" = a ]; then
  ok "codex: an empty untracked list unstages nothing"; else bad "codex: empty setup-untracked list ($(tr '\n' '|' < "$d/out"))"; fi

# the fixture must be able to tell: the same nested repo DOES run its fsmonitor under a plain `git status`
setup claude; plant_nested agent; rm -f "$d/PWNED"; git -C "$d/ws" status --porcelain >/dev/null 2>&1
if [ -e "$d/PWNED" ]; then ok "fixture: plain git status runs the planted fsmonitor"; else bad "fixture no longer reproduces the attack"; fi
exit $fail
