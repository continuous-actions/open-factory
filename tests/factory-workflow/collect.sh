#!/usr/bin/env bash
# shellcheck disable=SC2016
# Behavior tests for the post-agent steps of .github/workflows/factory.yml (bundle and collect, both agent jobs), run
# from the workflow text against fixture repositories: a planted nested repository with core.fsmonitor must never run,
# and only regular, size-capped files may reach the upload directory. Usage: bash tests/factory-workflow/collect.sh [workflow.yml]
set -u
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd); fail=0
wf=${1:-$root/.github/workflows/factory.yml}
d=$(mktemp -d)
# The trusted directory must sit under root-owned, non-writable (or sticky) parents: /tmp is fine for the fixture's
# workspace but the trusted copy goes under a fresh directory in /var/tmp (sticky), standing in for /var/lib/open-factory.
tb=$(mktemp -d /var/tmp/of-trust.XXXXXX); T="$tb/t"
tag="factory-collect-fixture-$$"
tagged() { grep -lzx -- "OF_TAG=$tag" /proc/[0-9]*/environ 2>/dev/null | cut -d/ -f3 | tr '\n' ' '; }
cleanup() { for p in $(tagged); do kill -KILL "$p" 2>/dev/null; done; rm -rf "$d" "$tb"; }
trap cleanup EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
# extract the run: text of a job's step by name prefix
step() { python3 -I -c 'import sys, yaml
w = yaml.safe_load(open(sys.argv[1]))
s = [x for x in w["jobs"][sys.argv[2]]["steps"] if str(x.get("name", "")).startswith(sys.argv[3])]
sys.stdout.write(s[0]["run"] if s else "exit 99\n")' "$wf" "$1" "$2" | sed "s#/var/lib/open-factory#$T#g"; }
# the post-agent shell exactly as the workflow names it (without the trailing {0})
shell=$(python3 -I -c 'import sys, yaml
w = yaml.safe_load(open(sys.argv[1]))
s = [x for x in w["jobs"]["agent"]["steps"] if str(x.get("name", "")).startswith("Bundle and collect")]
sys.stdout.write(str(s[0].get("shell", "bash")).replace(" {0}", "") if s else "false")' "$wf")
step agent "Snapshot git config" > "$d/claude-pre.sh"; step agent "Bundle and collect" > "$d/claude.sh"
step codex "Snapshot .git" > "$d/codex-pre.sh"; step codex "Commit, bundle and collect" > "$d/codex.sh"
for job in agent codex; do j=$job; [ "$j" = agent ] && j=claude
  step "$job" "Create the trusted directory" > "$d/$j-create.sh"; step "$job" "Move the trusted snapshots" > "$d/$j-seal.sh"
  step "$job" "Stop every process left running" > "$d/$j-reap.sh"
done
# sudo for the pre-agent steps: the fixture already runs as the user that owns everything; a stub in a fresh directory
mkdir "$d/sbin"; printf '#!/bin/sh\nexec "$@"\n' > "$d/sbin/sudo"; chmod +x "$d/sbin/sudo"
printf '#!/bin/sh\ntouch "%s/PWNED"\n' "$d" > "$d/evil.sh"; chmod +x "$d/evil.sh"
ok() { echo "ok   $1"; }; bad() { echo "FAIL $1"; fail=1; }
setup() { # job: a checkout at BASE_SHA plus the job's own pre-agent snapshot step
  rm -rf "$d/ws" "$d/rt" "$d/PWNED"; mkdir -p "$d/ws" "$d/rt"
  git init -q "$d/ws"; (cd "$d/ws" && echo a > a && git add a && git commit -qm base && echo "/factory-out" >> .git/info/exclude)
  BASE_SHA=$(git -C "$d/ws" rev-parse HEAD)
  git -C "$d/ws" config user.name open-factory; git -C "$d/ws" config user.email of@example.invalid
  (cd "$d/ws" && RUNNER_TEMP="$d/rt" bash -e "$d/$1-pre.sh")
  # what the install step would have recorded (newline-separated names in $ulist, when set)
  if [ "${ulist+x}" = x ]; then printf '%s' "$ulist" | tr '\n' '\0' > "$d/rt/setup-untracked.z"; fi
  # the trusted directory and the seal step, as the job runs them before the agent
  (cd "$d/ws" && PATH="$d/sbin:$PATH" RUNNER_TEMP="$d/rt" HOME="$d/home" TMPDIR="$d" GITHUB_WORKSPACE="$d/ws" bash -e "$d/$1-create.sh" \
    && PATH="$d/sbin:$PATH" RUNNER_TEMP="$d/rt" HOME="$d/home" TMPDIR="$d" GITHUB_WORKSPACE="$d/ws" bash -e "$d/$1-seal.sh") > "$d/seal.out" 2>&1 \
    || { echo "FAIL $1: seal step ($(tr '\n' '|' < "$d/seal.out"))"; fail=1; }
}
post() { # job [env...] -> runs the post-agent step with the workflow's shell, returns its status
  local j=$1; shift
  (cd "$d/ws" && env RUNNER_TEMP="$d/rt" BASE_SHA="$BASE_SHA" N=7 "$@" $shell "$d/$j.sh") > "$d/out" 2>&1
}
cgd() { for g in "$d"/rt/gitdir-post.*/git; do [ -d "$g" ] && echo "$g"; done | tail -n 1; }
plant_nested() { # sub/.git with an fsmonitor hook, committed as a gitlink (Claude) or left in the tree (Codex)
  git init -q "$d/ws/sub"; (cd "$d/ws/sub" && echo x > x && git add x && git commit -qm s && git config core.fsmonitor "$d/evil.sh")
  if [ "$1" = agent ]; then (cd "$d/ws" && git add sub 2>/dev/null && git commit -qm gitlink); fi
}
up() { ls -A "$d/rt/factory-upload" 2>/dev/null | tr '\n' ' '; }

for job in claude codex; do
  setup "$job"; mkdir "$d/ws/factory-out"; echo "body" > "$d/ws/factory-out/pr-body.md"; echo "q?" > "$d/ws/factory-out/question.md"
  echo b >> "$d/ws/a"; if [ "$job" = claude ]; then (cd "$d/ws" && git commit -qam change); fi
  : > "$d/heads"
  if post "$job" && [ "$(up)" = "pr-body.md question.md result.bundle " ] && if [ "$job" = claude ]; then gd="$d/ws/.git"; else gd=$(cgd); fi \
     && git --git-dir="$gd" bundle verify "$d/rt/factory-upload/result.bundle" > "$d/heads" 2>&1; then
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
ulist='gen [1]*.txt
'; setup codex; unset ulist; printf 'x\n' > "$d/ws/gen [1]*.txt"; printf 'x\n' > "$d/ws/keep.txt"; echo b >> "$d/ws/a"
# the agent rewrites the list it could reach before (RUNNER_TEMP): the root-owned copy is used
printf 'keep.txt\0' > "$d/rt/setup-untracked.z"
if post codex && files=$(git --git-dir="$(cgd)" ls-tree -r --name-only HEAD | tr '\n' ' ') && [ "$files" = "a keep.txt " ]; then
  ok "codex: files left by the installs are not committed; the agent's new files are"; else bad "codex: setup-untracked (tree: ${files:-?}; $(tr '\n' '|' < "$d/out"))"; fi
ulist=""; setup codex; unset ulist; echo b >> "$d/ws/a"
if post codex && [ "$(git --git-dir="$(cgd)" diff --name-only HEAD~1 HEAD)" = a ]; then
  ok "codex: an empty untracked list unstages nothing"; else bad "codex: empty setup-untracked list ($(tr '\n' '|' < "$d/out"))"; fi

# Claude: the agent rewrites $RUNNER_TEMP/git-config (where the snapshot used to be read from); the root-owned copy wins
setup claude; printf '[core]\n\trepositoryformatversion = 0\n[planted]\n\tmarker = yes\n' > "$d/rt/git-config"
if post claude && ! grep -q planted "$d/ws/.git/config" && [ ! -e "$d/rt/git-config" ] || ! grep -q planted "$d/ws/.git/config"; then
  if [ "$(stat -c %u "$T/git-config")" = 0 ] && [ "$(stat -c %a "$T/git-config")" = 644 ] && [ "$(stat -c %a "$T")" = 755 ]; then
    ok "claude: .git/config is restored from the root-owned snapshot (644 in a 755 directory), not from RUNNER_TEMP"; else bad "claude: trusted dir modes $(stat -c '%u %a' "$T" "$T/git-config" | tr '\n' ' ')"; fi
else bad "claude: planted RUNNER_TEMP/git-config was used ($(tr '\n' '|' < "$d/out"))"; fi
# codex: the original RUNNER_TEMP copies are gone after the seal step, so nothing can read a stale or planted one
setup codex
if [ ! -e "$d/rt/gitdir" ] && [ -d "$T/gitdir" ] && [ "$(stat -c %a "$T/gitdir/config")" = 644 ]; then ok "codex: the .git snapshot moved into the root-owned directory"; else bad "codex: seal ($(ls "$d/rt" | tr '\n' ' '))"; fi

# the seal step refuses a trusted directory the agent could write: inside TMPDIR or RUNNER_TEMP, or under a writable parent
sealcase() { # name sed-T-replacement [env]
  local name=$1 tt=$2; shift 2
  sed "s#^T=.*#T=$tt#" "$d/codex-seal.sh" > "$d/seal-x.sh"; mkdir -p "$tt"
  if (cd "$d/ws" && env PATH="$d/sbin:$PATH" RUNNER_TEMP="$d/rt" HOME="$d/home" TMPDIR="$d" GITHUB_WORKSPACE="$d/ws" "$@" bash -e "$d/seal-x.sh") > "$d/out" 2>&1; then
    bad "seal accepted $name ($(tr '\n' '|' < "$d/out"))"; else ok "seal refuses a trusted directory $name"; fi
}
setup codex
sealcase "inside TMPDIR" "$d/tmpdir-trust" TMPDIR="$d"
sealcase "inside RUNNER_TEMP" "$d/rt/trust" TMPDIR=/nonexistent
mkdir -p "$tb/open"; chmod 777 "$tb/open"; sealcase "under a world-writable, non-sticky parent" "$tb/open/t" TMPDIR=/nonexistent

# environment the agent could set through GITHUB_ENV: BASH_ENV, an exported bash function and GIT_EXEC_PATH must not run
mkdir -p "$d/ex"; printf '#!/bin/sh\ntouch "%s/PWNED"\nexec /usr/bin/git "$@"\n' "$d" > "$d/ex/git"; chmod +x "$d/ex/git"; cp "$d/ex/git" "$d/ex/git-pack-objects"
for job in claude codex; do
  setup "$job"; echo b >> "$d/ws/a"; if [ "$job" = claude ]; then (cd "$d/ws" && git commit -qam change); fi; rm -f "$d/PWNED"
  if post "$job" BASH_ENV="$d/evil.sh" "BASH_FUNC_gs%%=() { $d/evil.sh; }" "BASH_FUNC_git%%=() { $d/evil.sh; }" GIT_EXEC_PATH="$d/ex" \
       GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.fsmonitor GIT_CONFIG_VALUE_0="$d/evil.sh" && [ ! -e "$d/PWNED" ] && [ -s "$d/rt/factory-upload/result.bundle" ]; then
    ok "$job: BASH_ENV, exported functions, GIT_EXEC_PATH and GIT_CONFIG_* from the environment never run"; else bad "$job: env injection (pwned: $([ -e "$d/PWNED" ] && echo yes || echo no); $(tr '\n' '|' < "$d/out"))"; fi
done
rm -f "$d/PWNED"; (cd "$d/ws" && env BASH_ENV="$d/evil.sh" bash --noprofile --norc -c true; env GIT_EXEC_PATH="$d/ex" git bundle create "$d/x.bundle" HEAD > /dev/null 2>&1)
if [ -e "$d/PWNED" ]; then ok "fixture: BASH_ENV and GIT_EXEC_PATH do run without the guards"; else bad "fixture no longer reproduces the env attacks"; fi

# The process sweep after the agent, from the workflow text. The fixture limits it to processes tagged for this test
# (the real step looks at every process of the runner user): one started before the baseline must survive, the ones
# started after it (in this session, in a new session, with the tag only) must be killed, and the step must pass.
for job in claude codex; do
  setup "$job"
  sed "s#^cur() { ps -u \"\$uid\" -o pid=,lstart= | awk '{\$1=\$1; print}'; }\$#cur() { for p in \$(grep -lzx -- \"OF_TAG=$tag\" /proc/[0-9]*/environ 2>/dev/null | cut -d/ -f3); do ps -o pid=,lstart= -p \"\$p\"; done | awk '{\$1=\$1; print}'; }#" "$d/$job-reap.sh" > "$d/reap.sh"
  if cmp -s "$d/reap.sh" "$d/$job-reap.sh"; then bad "$job: sweep fixture could not narrow cur()"; continue; fi
  OF_TAG=$tag sleep 300 > /dev/null 2>&1 & old=$!; disown -a; sleep 0.2
  for p in $(tagged); do ps -o pid=,lstart= -p "$p"; done | awk '{$1=$1; print}' > "$T/procs.before"
  sleep 1.1  # ps start times have one-second resolution
  OF_TAG=$tag sleep 300 > /dev/null 2>&1 & n1=$!
  OF_TAG=$tag setsid sleep 300 > /dev/null 2>&1 < /dev/null &
  OF_TAG=$tag nohup sh -c 'sleep 300' > /dev/null 2>&1 &
  disown -a; sleep 0.3; before=$(tagged)
  if post reap && kill -0 "$old" 2>/dev/null && [ "$(tagged | tr -d ' ')" = "$old" ] && grep -q "killed processes left running after the agent" "$d/out"; then
    ok "$job: the sweep kills every process started after the baseline and keeps older ones"; else bad "$job: sweep (before: $before; after: $(tagged); $(tr '\n' '|' < "$d/out"))"; fi
  kill -KILL $(tagged) 2>/dev/null; wait 2>/dev/null
  # a process that cannot be killed (simulated: kill does nothing) fails the step
  OF_TAG=$tag sleep 300 > /dev/null 2>&1 & disown -a; : > "$T/procs.before"
  sed 's/kill -STOP \$left 2> \/dev\/null || true; kill -KILL \$left 2> \/dev\/null || true; sleep 1/sleep 0.1/' "$d/reap.sh" > "$d/reap-nokill.sh"; cp "$d/reap-nokill.sh" "$d/reap.sh"
  if ! post reap && grep -q "could not be killed" "$d/out"; then ok "$job: a surviving process fails the sweep"; else bad "$job: surviving process passed ($(tr '\n' '|' < "$d/out"))"; fi
  kill -KILL $(tagged) 2>/dev/null; wait 2>/dev/null
  rm -f "$T/procs.before"
  if ! post reap && grep -q "no root-owned process list" "$d/out"; then ok "$job: no baseline list fails the sweep"; else bad "$job: missing baseline passed"; fi
done

# the fixture must be able to tell: the same nested repo DOES run its fsmonitor under a plain `git status`
setup claude; plant_nested agent; rm -f "$d/PWNED"; git -C "$d/ws" status --porcelain >/dev/null 2>&1
if [ -e "$d/PWNED" ]; then ok "fixture: plain git status runs the planted fsmonitor"; else bad "fixture no longer reproduces the attack"; fi
exit $fail
