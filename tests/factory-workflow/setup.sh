#!/usr/bin/env bash
# shellcheck disable=SC2016
# Behavior tests for the "Install dependencies from the base commit's lockfiles" step of .github/workflows/factory.yml
# (both agent jobs), run from the workflow text against a fixture checkout with stub package managers on PATH (fresh temp
# dir; no network, no real installs). Usage: bash tests/factory-workflow/setup.sh [workflow.yml]
set -u
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd); fail=0
wf=${1:-$root/.github/workflows/factory.yml}
d=$(mktemp -d); trap 'rm -rf "$d"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
for job in agent codex; do
  python3 -I -c 'import sys, yaml
w = yaml.safe_load(open(sys.argv[1]))
s = [x for x in w["jobs"][sys.argv[2]]["steps"] if str(x.get("name", "")).startswith("Install dependencies")]
sys.stdout.write(s[0]["run"] if s else "exit 99\n")' "$wf" "$job" > "$d/$job.sh"
done
if cmp -s "$d/agent.sh" "$d/codex.sh"; then echo "ok   install step is the same in both agent jobs"; else echo "FAIL install step differs between the agent jobs"; fail=1; fi
mkdir "$d/bin"
# every stub logs: tool, args, directory relative to the checkout, and whether a token reached it
for t in npm pnpm yarn uv go python mvn gradle corepack; do
  cat > "$d/bin/$t" <<STUB
#!/usr/bin/env bash
printf '%s %s | %s | tok=%s,%s,%s | yarnscripts=%s\n' "$t" "\$*" "\${PWD#$d/ws}" "\${GITHUB_TOKEN-unset}" "\${GH_TOKEN-unset}" "\${ACTIONS_RUNTIME_TOKEN-unset}" "\${YARN_ENABLE_SCRIPTS-unset}" >> "$d/log"
if [ "$t" = uv ] && [ "\$1" = sync ]; then mkdir -p .venv/bin; fi
if [ "$t" = go ] && [ -n "\${FAIL_GO:-}" ]; then exit 1; fi
exit 0
STUB
  chmod +x "$d/bin/$t"
done
ok() { echo "ok   $1"; }; bad() { echo "FAIL $1 ($(tr '\n' '|' < "$d/log"); out: $(tr '\n' '|' < "$d/out"))"; fail=1; }
fixture() {
  rm -rf "$d/ws" "$d/rt" "$d/log"; mkdir -p "$d/ws" "$d/rt"; : > "$d/log"; : > "$d/rt/path"
  git init -q "$d/ws"; (cd "$d/ws" && mkdir web api svc ui j m && touch package-lock.json && git add -A && git commit -qm base --allow-empty)
  mkdir -p "$d/outside" "$d/x" "$d/ws/-x"; ln -s "$d/outside" "$d/ws/linked"
}
runstep() { # mode plan [extra env...]
  local mode=$1 plan=$2; shift 2
  (cd "$d/ws" && env PATH="$d/bin:/usr/bin:/bin" RUNNER_TEMP="$d/rt" GITHUB_PATH="$d/rt/path" MODE="$mode" PLAN="$plan" \
    GITHUB_TOKEN=leak GH_TOKEN=leak ACTIONS_RUNTIME_TOKEN=leak "$@" bash -e "$d/agent.sh") > "$d/out" 2>&1; rc=$?
  rm -rf "$d/outside" "$d/x"
}
logged() { grep -qF -- "$1" "$d/log"; }
PLAN="npm:. pnpm:web uv:api go:. pip:svc yarn-berry:ui gradle:j maven:m npm:../x npm:-x npm:linked"

fixture; runstep "" "$PLAN"
if [ "$rc" = 0 ] && logged "npm ci |  |" && logged "pnpm install --frozen-lockfile | /web |" && logged "uv sync --frozen | /api |" \
   && logged "go mod download |  |" && logged "python -m pip install -r requirements.txt | /svc |" && logged "yarn install --immutable | /ui |" \
   && logged "gradle --no-daemon -q dependencies | /j |" && logged "mvn -B -q dependency:go-offline | /m |"; then
  ok "auto (default): every lockfile in the plan is installed in its directory"; else bad "auto installs"; fi
if ! grep -q "ignore-scripts\|no-build\|only-binary" "$d/log"; then ok "auto: lifecycle scripts are not disabled"; else bad "auto disabled scripts"; fi
if [ "$(grep -c 'tok=unset,unset,unset' "$d/log")" = "$(wc -l < "$d/log" | tr -d " ")" ] && ! grep -q leak "$d/log"; then
  ok "no token reaches any install command"; else bad "token in install env"; fi
if [ "$(grep -c '^npm ci' "$d/log")" = 1 ] && grep -q "npm:\.\./x skipped" "$d/out" && grep -q "npm:linked skipped" "$d/out"; then
  ok "plan entries outside the checkout, with a leading dash or through a symlink are skipped"; else bad "bad plan entries"; fi
if [ "$(cat "$d/rt/path")" = "$d/ws/api/.venv/bin" ]; then ok "uv environment is put on PATH for later steps"; else bad "GITHUB_PATH: $(cat "$d/rt/path")"; fi
if grep -qx 'node_modules/' "$d/ws/.git/info/exclude" && grep -qx '.venv/' "$d/ws/.git/info/exclude"; then
  ok "installed dependencies are excluded from the agent's commit"; else bad "exclude"; fi
if grep -q "^ok      npm in \.: npm ci" "$d/rt/in/setup.txt"; then ok "setup.txt reports the installs to the agent"; else bad "setup.txt: $(tr '\n' '|' < "$d/rt/in/setup.txt")"; fi

fixture; runstep ignore-scripts "$PLAN"
if [ "$rc" = 0 ] && logged "npm ci --ignore-scripts |" && logged "pnpm install --frozen-lockfile --ignore-scripts |" \
   && logged "yarn install --immutable | /ui | tok=unset,unset,unset | yarnscripts=false" && logged "uv sync --frozen --no-build --no-install-project |" \
   && logged "python -m pip install --only-binary=:all: -r requirements.txt |" && ! logged "gradle --no-daemon" && ! logged "mvn -B"; then
  ok "ignore-scripts: no lifecycle scripts, no source builds, no Gradle or Maven build files"; else bad "ignore-scripts"; fi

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
exit $fail
