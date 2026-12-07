#!/usr/bin/env bash
# shellcheck disable=SC2016
# Behavior tests for the "Install dependencies from the base commit's lockfiles" step of .github/workflows/factory.yml
# (both agent jobs), run from the workflow text against a fixture checkout with stub package managers on PATH (fresh temp
# dir; no network, no real installs). Usage: bash tests/factory-workflow/setup.sh [workflow.yml]
set -u
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd); fail=0
wf=${1:-$root/.github/workflows/factory.yml}
d=$(mktemp -d)
tag="factory-setup-fixture-$$"
# processes a stub left behind carry FIXTURE_TAG; kill any on exit so a failing run leaves nothing behind
lingering() { grep -lzx -- "FIXTURE_TAG=$tag" /proc/[0-9]*/environ 2>/dev/null | cut -d/ -f3 | tr '\n' ' '; }
cleanup() { for p in $(lingering); do kill -KILL "$p" 2>/dev/null; done; rm -rf "$d"; }
trap cleanup EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
for job in agent codex; do
  python3 -I -c 'import sys, yaml
w = yaml.safe_load(open(sys.argv[1]))
s = [x for x in w["jobs"][sys.argv[2]]["steps"] if str(x.get("name", "")).startswith("Install dependencies")]
sys.stdout.write(s[0]["run"] if s else "exit 99\n")' "$wf" "$job" > "$d/$job.sh"
done
if cmp -s "$d/agent.sh" "$d/codex.sh"; then echo "ok   install step is the same in both agent jobs"; else echo "FAIL install step differs between the agent jobs"; fail=1; fi
mkdir "$d/bin"
# every stub logs: tool, args, directory relative to the checkout, whether a token or a runner command file reached it
for t in npm pnpm yarn uv go python mvn gradle corepack; do
  cat > "$d/bin/$t" <<STUB
#!/usr/bin/env bash
printf '%s %s | %s | tok=%s,%s,%s | files=%s,%s,%s,%s | yarnscripts=%s\n' "$t" "\$*" "\${PWD#$d/ws}" "\${GITHUB_TOKEN-unset}" "\${GH_TOKEN-unset}" "\${ACTIONS_RUNTIME_TOKEN-unset}" "\${GITHUB_ENV-unset}" "\${GITHUB_PATH-unset}" "\${GITHUB_OUTPUT-unset}" "\${GITHUB_STATE-unset}" "\${YARN_ENABLE_SCRIPTS-unset}" >> "$d/log"
if [ "$t" = uv ] && [ "\$1" = sync ]; then mkdir -p "\${UV_PROJECT_ENVIRONMENT:-.venv}/bin"; fi
if [ "$t" = python ] && [ "\$1 \$2" = "-m venv" ]; then mkdir -p "\$3/bin" && cp "\$0" "\$3/bin/python"; fi
if [ "$t" = go ] && [ -n "\${FAIL_GO:-}" ]; then exit 1; fi
if [ "$t" = npm ] && [ -n "\${LINGER:-}" ]; then
  sleep 300 > /dev/null 2>&1 &
  setsid sleep 300 > /dev/null 2>&1 &
fi
# a child that drops the marker but stays in the install's session
if [ "$t" = npm ] && [ -n "\${UNMARK:-}" ]; then env -u OPEN_FACTORY_SETUP_RUN sleep 300 > /dev/null 2>&1 & fi
if [ "$t" = npm ] && [ -n "\${HOOKS:-}" ]; then git config core.hooksPath /evil; fi
if [ "$t" = npm ] && [ -n "\${GEN:-}" ]; then echo x > gen.txt; echo x > 'we ird [x]*.txt'; echo x > '!bang#'; fi
exit 0
STUB
  chmod +x "$d/bin/$t"
done
ok() { echo "ok   $1"; }; bad() { echo "FAIL $1 ($(tr '\n' '|' < "$d/log"); out: $(tr '\n' '|' < "$d/out"))"; fail=1; }
H1="--hash=sha256:0000000000000000000000000000000000000000000000000000000000000000"
fixture() { # [requirements.txt content]
  rm -rf "$d/ws" "$d/rt" "$d/log"; mkdir -p "$d/ws" "$d/rt"; : > "$d/log"; : > "$d/rt/path"
  git init -q "$d/ws"; (cd "$d/ws" && mkdir web api svc ui j m && touch package-lock.json && git add -A && git commit -qm base --allow-empty)
  printf '%s\n' "${1-# pinned
attrs==23.2.0 \\
    $H1
pytest==8.0.0 $H1 ; python_version >= \"3.8\"}" > "$d/ws/svc/requirements.txt"
  (cd "$d/ws" && git add -A && git commit -qm reqs)
  echo "/factory-out" >> "$d/ws/.git/info/exclude"
  # the snapshot steps that now run right after checkout, before the install step
  cp "$d/ws/.git/config" "$d/rt/git-config"; cp -a "$d/ws/.git" "$d/rt/gitdir"
  mkdir -p "$d/outside" "$d/x" "$d/ws/-x"; ln -s "$d/outside" "$d/ws/linked"  # linked is also an untracked file
}
runstep() { # mode plan [extra env...]
  local mode=$1 plan=$2; shift 2
  (cd "$d/ws" && env PATH="$d/bin:/usr/bin:/bin" RUNNER_TEMP="$d/rt" GITHUB_WORKSPACE="$d/ws" GITHUB_PATH="$d/rt/path" \
    GITHUB_ENV="$d/rt/env" GITHUB_OUTPUT="$d/rt/output" GITHUB_STATE="$d/rt/state" MODE="$mode" PLAN="$plan" FIXTURE_TAG="$tag" \
    GITHUB_TOKEN=leak GH_TOKEN=leak ACTIONS_RUNTIME_TOKEN=leak "$@" bash -e -o pipefail "$d/agent.sh") > "$d/out" 2>&1; rc=$?
  rm -rf "$d/outside" "$d/x"
}
logged() { grep -qF -- "$1" "$d/log"; }
PLAN="npm:. pnpm:web uv:api go:. pip:svc yarn-berry:ui gradle:j maven:m npm:../x npm:-x npm:linked"

fixture; runstep auto "$PLAN"
if [ "$rc" = 0 ] && logged "npm ci |  |" && logged "pnpm install --frozen-lockfile | /web |" && logged "uv sync --frozen | /api |" \
   && logged "go mod download |  |" && logged "python -m venv $d/rt/factory-venv/2 | /svc |" \
   && logged "python -m pip install --require-hashes -r requirements.txt | /svc |" && logged "yarn install --immutable | /ui |" \
   && logged "gradle --no-daemon -q dependencies | /j |" && logged "mvn -B -q dependency:go-offline | /m |"; then
  ok "auto (opt-in): every lockfile in the plan is installed in its directory"; else bad "auto installs"; fi
if ! grep -q "ignore-scripts\|no-build\|only-binary" "$d/log"; then ok "auto: lifecycle scripts are not disabled"; else bad "auto disabled scripts"; fi
if [ "$(grep -c 'tok=unset,unset,unset | files=unset,unset,unset,unset' "$d/log")" = "$(wc -l < "$d/log" | tr -d " ")" ] && ! grep -q leak "$d/log"; then
  ok "no token and no GITHUB_ENV/PATH/OUTPUT/STATE file reaches any install command"; else bad "token or runner file in install env"; fi
if [ "$(grep -c '^npm ci' "$d/log")" = 1 ] && grep -q "npm:\.\./x skipped" "$d/out" && grep -q "npm:linked skipped" "$d/out"; then
  ok "plan entries outside the checkout, with a leading dash or through a symlink are skipped"; else bad "bad plan entries"; fi
if [ "$(tr '\n' ' ' < "$d/rt/path")" = "$d/rt/factory-venv/1/bin $d/rt/factory-venv/2/bin " ] && [ ! -e "$d/ws/api/.venv" ] && [ ! -e "$d/ws/svc/.venv" ] \
   && ! grep -q "^$d/ws" "$d/rt/path"; then
  ok "Python environments live under RUNNER_TEMP, one per project; nothing in the checkout goes on PATH"; else bad "GITHUB_PATH: $(tr '\n' ' ' < "$d/rt/path")"; fi
if grep -qx 'node_modules/' "$d/ws/.git/info/exclude" && grep -qx '.venv/' "$d/ws/.git/info/exclude" && grep -qx 'node_modules/' "$d/rt/gitdir/info/exclude" \
   && grep -qx '/factory-out' "$d/rt/gitdir/info/exclude"; then
  ok "installed dependencies are excluded from the agent's commit (live .git and the Codex snapshot)"; else bad "exclude"; fi
if grep -q "^ok      npm in \.: npm ci" "$d/rt/in/setup.txt"; then ok "setup.txt reports the installs to the agent"; else bad "setup.txt: $(tr '\n' '|' < "$d/rt/in/setup.txt")"; fi

fixture; runstep "" "$PLAN"
if [ "$rc" = 0 ] && grep -q "dependency setup (ignore-scripts)" "$d/rt/in/setup.txt" && logged "npm ci --ignore-scripts |" && ! logged "mvn -B"; then
  ok "unset OPEN_FACTORY_SETUP means ignore-scripts (auto is opt-in)"; else bad "default mode"; fi

fixture; runstep ignore-scripts "$PLAN"
if [ "$rc" = 0 ] && logged "npm ci --ignore-scripts |" && logged "pnpm install --frozen-lockfile --ignore-scripts |" \
   && logged "yarn install --immutable | /ui | tok=unset,unset,unset | files=unset,unset,unset,unset | yarnscripts=false" && logged "uv sync --frozen --no-build --no-install-project |" \
   && logged "python -m pip install --require-hashes --only-binary=:all: -r requirements.txt |" && ! logged "gradle --no-daemon" && ! logged "mvn -B"; then
  ok "ignore-scripts: no lifecycle scripts, no source builds, no Gradle or Maven build files"; else bad "ignore-scripts"; fi

# requirements.txt is installed only when fully hash-pinned and free of option lines
reqcase() { # name expected(installed|skipped) content
  fixture "$3"; runstep auto "pip:svc"
  if [ "$2" = installed ]; then
    if [ "$rc" = 0 ] && logged "-m pip install --require-hashes -r requirements.txt"; then ok "requirements.txt: $1 is installed"; else bad "requirements.txt: $1"; fi
  else
    if [ "$rc" = 0 ] && ! logged "pip install" && grep -q "^skipped pip in svc: requirements.txt is not a lockfile" "$d/rt/in/setup.txt"; then
      ok "requirements.txt: $1 is skipped with a note"; else bad "requirements.txt: $1"; fi
  fi
}
reqcase "unhashed requirement" skipped "attrs==23.2.0
pytest==8.0.0 $H1"
reqcase "--index-url line" skipped "--index-url https://evil.example/simple
attrs==23.2.0 $H1"
reqcase "--extra-index-url line" skipped "  --extra-index-url https://evil.example/simple
attrs==23.2.0 $H1"
reqcase "--trusted-host line" skipped "--trusted-host evil.example
attrs==23.2.0 $H1"
reqcase "-f line" skipped "-f https://evil.example/wheels
attrs==23.2.0 $H1"
reqcase "-r include" skipped "-r other.txt
attrs==23.2.0 $H1"
reqcase "a requirement with another option" skipped "attrs==23.2.0 $H1 --config-settings=x=y"
reqcase "a file with only comments" skipped "# nothing"
reqcase "hashes on continuation lines and comments" installed "# header
attrs==23.2.0 \\
    $H1 \\
    $H1  # two hashes"

fixture; runstep yes "npm:."
if [ "$rc" = 0 ] && logged "npm ci --ignore-scripts" && grep -q "not auto, ignore-scripts or off" "$d/out"; then
  ok "an unknown OPEN_FACTORY_SETUP value falls back to ignore-scripts with a warning"; else bad "unknown mode"; fi

fixture; runstep auto "go:. npm:." FAIL_GO=1
if [ "$rc" = 0 ] && grep -q "^FAILED  go in \." "$d/rt/in/setup.txt" && grep -q "::warning::go install" "$d/out" && logged "npm ci"; then
  ok "a failed install is a warning, reported in setup.txt, and the rest still install"; else bad "failed install"; fi

fixture; runstep auto 'npm:.;touch$IFS/tmp/x'
if [ "$rc" != 0 ] && [ ! -s "$d/log" ]; then ok "a plan with unexpected characters fails before anything runs"; else bad "bad plan characters (rc=$rc)"; fi

fixture; runstep auto ""
if [ "$rc" = 0 ] && [ ! -s "$d/log" ] && grep -q "nothing to install" "$d/rt/in/setup.txt"; then ok "empty plan installs nothing"; else bad "empty plan"; fi

fixture; runstep auto "npm:." LINGER=1
if [ "$rc" = 0 ] && [ -z "$(lingering)" ] && grep -q "left processes running; killed" "$d/out" && grep -q "^killed  processes left running by npm in \." "$d/rt/in/setup.txt"; then
  ok "processes an install leaves running (same session or setsid) are killed before the agent starts"; else bad "lingering processes: $(lingering)"; fi
for p in $(lingering); do kill -KILL "$p" 2>/dev/null; done

fixture; runstep auto "npm:." UNMARK=1
if [ "$rc" = 0 ] && [ -z "$(lingering)" ] && grep -q "left processes running; killed" "$d/out"; then
  ok "a process that drops the marker but stays in the install's session is killed"; else bad "unmarked process in the session: $(lingering)"; fi
for p in $(lingering); do kill -KILL "$p" 2>/dev/null; done

fixture; runstep auto "npm:." HOOKS=1
if [ "$rc" = 0 ] && ! grep -q hooksPath "$d/ws/.git/config" && cmp -s "$d/ws/.git/config" "$d/rt/git-config"; then
  ok ".git/config an install rewrote is restored from the snapshot taken after checkout"; else bad ".git/config: $(tr '\n' '|' < "$d/ws/.git/config")"; fi

fixture; runstep auto "npm:." GEN=1
st=$(git -C "$d/ws" status --porcelain); stc=$(git --git-dir="$d/rt/gitdir" --work-tree="$d/ws" status --porcelain)
if [ "$rc" = 0 ] && [ "$(tr -cd '\000' < "$d/rt/setup-untracked.z" | wc -c | tr -d ' ')" = 4 ] && tr '\0' '\n' < "$d/rt/setup-untracked.z" | grep -qx 'we ird \[x\]\*.txt' \
   && [ -z "$st" ] && [ -z "$stc" ] && grep -q "excluded from the commit: 4 untracked" "$d/rt/in/setup.txt"; then
  ok "files an install leaves in the checkout are recorded and excluded from git add -A (live .git and the Codex snapshot)"; else bad "untracked after setup (status: $st | codex: $stc)"; fi
exit $fail
