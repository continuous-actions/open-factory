#!/usr/bin/env bash
# shellcheck disable=SC2016
# Static checks for the issue-to-PR workflow, plus mutants that MUST fail. Usage: bash tests/factory-workflow/run.sh
set -u
cd "$(dirname "${BASH_SOURCE[0]}")/../.." || exit 1
f=.github/workflows/factory.yml; c=tests/factory-workflow/check.py; fail=0
if python3 -I "$c" "$f"; then echo "ok   workflow passes"; else echo "FAIL workflow"; fail=1; fi
d=$(mktemp -d); trap 'rm -rf "$d"' EXIT
mutant() { # name sed-expr
  sed -E "$2" "$f" > "$d/m.yml"
  if cmp -s "$f" "$d/m.yml"; then echo "FAIL mutant '$1' changed nothing"; fail=1; return; fi
  if python3 -I "$c" "$d/m.yml" 2>&1 | grep -q '^FAIL '; then echo "ok   caught: $1"; else echo "FAIL mutant '$1' was not caught with a FAIL message"; fail=1; fi
}
mutant "issue_comment trigger"      's/types: \[labeled\]/types: [labeled, edited]/'
mutant "PR guard removed"           's/ && !github.event.issue.pull_request//; s/^(\s+)!github.event.issue.pull_request/\1true/'
mutant "push allowed"               's/Bash\(git commit \*\)/Bash(git commit *),Bash(git push *)/'
mutant "gh allowed"                 's/Bash\(git commit \*\)/Bash(git commit *),Bash(gh *)/'
mutant "bypass flag"                's/--max-turns 60/--max-turns 60 --dangerously-skip-permissions/'
mutant "budget cap removed"         's/--max-budget-usd 10//'
mutant "agent write token"          '0,/issues: read/s//issues: write/'
# shellcheck disable=SC2016
mutant "issue body in prompt"       's/Follow AGENTS.md\./Follow AGENTS.md. ${{ github.event.issue.body }}/'
mutant "inline event text in run" 's/BASE_SHA="\$\{BASE_SHA:-/T="${{ github.event.issue.title }}" BASE_SHA="${BASE_SHA:-/'
mutant "publish permission widened" 's/^      contents: write/      contents: write\n      actions: write/'
mutant "wildcard stack entry"       's/add "go test \.\/\.\.\."/add "go test *"/'
mutant "listed command copied"      's/then add "\$pm run \$s"/then add "$cmd"/'
mutant "hard-coded cargo wildcard"  's/Skill,Task,\$\{\{ needs/Skill,Task,Bash(cargo test *),${{ needs/'
mutant "allow list from issue"      's/Skill,Task,\$\{\{ needs.allowlist.outputs.tools \}\}/Skill,Task,${{ github.event.issue.body }}/'
mutant "stack list not from base"   's/bash scripts\/factory-stack.sh --list --no-rust/echo/'
mutant "allowlist write token"      '0,/^      contents: read$/s//      contents: write/'
mutant "codex not opt-in"           's/ \&\& vars.OPEN_FACTORY_AGENT == .codex.//'
mutant "codex write token"          '/^  codex:/,/^  publish:/s/^      contents: read$/      contents: read\n      pull-requests: write/'
mutant "codex unpinned"             's/codex-action@[0-9a-f]{40}/codex-action@v1/'
mutant "codex full access"          's/sandbox: workspace-write/sandbox: danger-full-access/'
mutant "codex unsafe"               's/safety-strategy: drop-sudo/safety-strategy: unsafe/'
mutant "plain git status after agent" '0,/gs status --porcelain/s//git status --porcelain/'
mutant "codex plain git add"         's/^          gs add -A$/          git add -A/'
mutant "nested .git check removed"   '0,/nested=\$\(find \. -mindepth 2 -name \.git[^)]*\)/s//nested=""/'
mutant "upload follows the checkout" '0,/path: \$\{\{ runner.temp \}\}\/factory-upload\//s//path: factory-out\//'
mutant "long retention"              '0,/retention-days: 1$/s//retention-days: 7/'
mutant "symlink check removed"       '0,/\[ -f "\$src" \] && \[ ! -L "\$src" \]/s//[ -f "$src" ]/'
mutant "claude action unpinned"      's/claude-code-action@[0-9a-f]{40}/claude-code-action@v1/'
mutant "upload unpinned"             '0,/upload-artifact@[0-9a-f]{40}/s//upload-artifact@v4/'
mutant "concurrency removed"         '/^concurrency:$/,/^  cancel-in-progress: false$/d'
mutant "concurrency cancels"         's/^  cancel-in-progress: false$/  cancel-in-progress: true/'
mutant "setup action unpinned"       '0,/setup-node@[0-9a-f]{40}/s//setup-node@v7/'
mutant "setup action ignores off"    '0,/if: needs.allowlist.outputs.go == .true. && vars.OPEN_FACTORY_SETUP != .off./s//if: needs.allowlist.outputs.go == '"'true'"'/'
mutant "install ignores off"         '0,/if: vars.OPEN_FACTORY_SETUP != .off./s//if: always()/'
mutant "secret in install env"       '0,/^          MODE: \$\{\{ vars.OPEN_FACTORY_SETUP \}\}$/s//&\n          GH_TOKEN: ${{ secrets.GITHUB_TOKEN }}/'
mutant "go cache saved"              '0,/^          cache: false$/s//          cache: true/'
mutant "node cache saved"            '0,/package-manager-cache: false/s//package-manager-cache: true/'
mutant "uv cache saved"              '0,/enable-cache: false/s//enable-cache: true/'
mutant "java cache writable"         '0,/cache-read-only: true/s//cache-read-only: false/'
mutant "install jobs differ"         '0,/npm\) inst npm "\$dd" npm ci/s//npm) inst npm "$dd" npm install/'
mutant "postgres unpinned"           's/postgres:17@sha256:[0-9a-f]{64}/postgres:17/'
mutant "postgres always on"          '0,/vars.OPEN_FACTORY_POSTGRES == .true. && .postgres/s//true \&\& '"'postgres"'/'
mutant "allowlist script unchecked"  '/^          addscript\(\) \{$/{n;d}'
mutant "post-agent shell from PATH"  '0,/^        shell: \/usr\/bin\/bash --noprofile/s//        shell: bash --noprofile/'
mutant "post-agent shell removed"    '0,/^        shell: \/usr\/bin\/bash.*$/{/^        shell: \/usr\/bin\/bash.*$/d}'
mutant "checkout path on GITHUB_PATH" '0,/echo "\$p" >> "\$GITHUB_PATH"/s//echo "$PWD\/.venv\/bin" >> "$GITHUB_PATH"/'
mutant "venv in the checkout"        '0,/v="\$\{RUNNER_TEMP\}\/factory-venv\/\$\{vn\}"/s//v="$PWD\/$1\/.venv"/'
mutant "setup defaults to auto"      '0,/mode=\$\{MODE:-ignore-scripts\}/s//mode=${MODE:-auto}/'
mutant "installs keep GITHUB_ENV"    '0,/ -u GITHUB_ENV -u GITHUB_PATH/s// -u GITHUB_PATH/'
mutant "installs not under setsid"   '0,/ setsid -w timeout 600/s// timeout 600/'
mutant "pip without hashes"          '0,/ --require-hashes \$\{pob/s// ${pob/'
mutant "postgres on all interfaces"  '0,/- 127\.0\.0\.1:5432:5432/s//- 5432:5432/'
mutant "codex keeps setup files"     's/^          if \[ -f "\$u" \] && \[ ! -L "\$u" \] && \[ -s "\$u" \]; then gs --literal-pathspecs reset.*$/          :/'
mutant "post-agent shell without -p"  '0,/--noprofile --norc -p -e/s//--noprofile --norc -e/'
mutant "BASH_ENV not blanked"        '0,/^          BASH_ENV: .*$/{/^          BASH_ENV: .*$/d}'
mutant "LD_PRELOAD not blanked"      '0,/^          LD_PRELOAD: .*$/{/^          LD_PRELOAD: .*$/d}'
mutant "BASE_SHA from GITHUB_ENV"    '0,/^          BASE_SHA: .*$/{/^          BASE_SHA: .*$/d}'
mutant "no process sweep"            '0,/- name: Stop every process left running after the agent/s//- name: Tidy up/'
mutant "bundle after a failed sweep" "0,/if: always\(\) \&\& steps.reap.outcome == 'success'/s//if: always()/"
mutant "upload after a failed collect" "0,/if: always\(\) \&\& steps.collect.outcome == 'success'/s//if: always()/"
mutant "trusted dir in RUNNER_TEMP"  's#^          T=/var/lib/open-factory$#          T=${RUNNER_TEMP}/trusted#'
mutant "trusted dir not root-owned"  '0,/sudo install -d -o root -g root -m 755/s//install -d -m 755/'
mutant "sandbox step removed"        's/name: Prepare the command sandbox/name: Something else/'
mutant "sandbox may be bypassed"     's/allowUnsandboxedCommands: false/allowUnsandboxedCommands: true/'
mutant "sandbox may fail open"       's/failIfUnavailable: true/failIfUnavailable: false/'
mutant "sandbox not opt-out"         's/MODE: \$\{\{ vars.OPEN_FACTORY_SANDBOX \}\}/MODE: on/'
mutant "egress entry unchecked"      's/if ! printf .%s\\n. "\$d" \| grep -Eq .*; then/if false; then/'
mutant "settings not passed"         's/^          settings: .*steps.sbx.outputs.settings.*$//'
mutant "api key visible to commands" 's/\{name: "ANTHROPIC_API_KEY", mode: "deny"\}, //'
mutant "sandbox defaults off"        's/\$\{MODE:-on\}/${MODE:-off}/'
mutant "sandbox step continues"      's/^(      - name: Prepare the command sandbox)$/\1\n        continue-on-error: true/'
mutant "bwrap probe ignored"         's/documented in docs\/issue-to-pr.md\)"; exit 1; \}/documented)"; }/'
mutant "hooks left on"               's/disableAllHooks: true/disableAllHooks: false/'
mutant "settings dir not denied"     's/"Edit\(\*\*\/\.claude\/\*\*\)", //'
mutant "token visible to commands"   's/\{name: "GITHUB_TOKEN", mode: "deny"\}, //'
mutant "scrub off"                   "s/&& '1' \|\| ''/\&\& '0' || ''/"
mutant "sandbox PATH not fixed"      '0,/^          PATH=\/usr\/sbin:\/usr\/bin:\/sbin:\/bin$/s///'
mutant "network not strict"          's/strictAllowlist: true/strictAllowlist: false/'
mutant "sudo kept for claude"        '/if sudo -n true 2> \/dev\/null; then echo "::error::sudo still works/d'
mutant "no sudo deny rule"           's/!ALL/ALL/'
mutant "codex git on RUNNER_TEMP"    's/cp -R -- "\$T\/gitdir" "\$g\/git"/cp -R -- "${RUNNER_TEMP}\/gitdir" "$g\/git"/'
# ordering mutant: Codex has no network, so installs moved after the agent must be caught
python3 -I -c 'import sys, yaml
w = yaml.safe_load(open(sys.argv[1])); st = w["jobs"]["codex"]["steps"]
i = [k for k, s in enumerate(st) if str(s.get("name", "")).startswith("Install dependencies")][0]
s = st.pop(i); j = [k for k, x in enumerate(st) if str(x.get("uses", "")).startswith("openai/codex-action")][0]; st.insert(j + 1, s)
yaml.safe_dump(w, open(sys.argv[2], "w"), sort_keys=False)' "$f" "$d/o.yml"
if python3 -I "$c" "$d/o.yml" 2>&1 | grep -q 'installs must run before'; then echo "ok   caught: install after the Codex agent"; else echo "FAIL install after the agent was not caught"; fail=1; fi
# ordering mutant: the .git snapshot moved after the installs (an install could then rewrite the restored config)
python3 -I -c 'import sys, yaml
w = yaml.safe_load(open(sys.argv[1])); st = w["jobs"]["agent"]["steps"]
i = [k for k, s in enumerate(st) if str(s.get("name", "")).startswith("Snapshot git")][0]
s = st.pop(i); j = [k for k, x in enumerate(st) if str(x.get("name", "")).startswith("Install dependencies")][0]; st.insert(j + 1, s)
yaml.safe_dump(w, open(sys.argv[2], "w"), sort_keys=False)' "$f" "$d/s.yml"
if python3 -I "$c" "$d/s.yml" 2>&1 | grep -q 'snapshot must be taken'; then echo "ok   caught: .git snapshot after the installs"; else echo "FAIL snapshot after installs was not caught"; fail=1; fi
# behavior mutants: the fixture tests must fail when the guards are removed from the real step text
bmutant() { # name sed-expr [test script]
  sed -E "$2" "$f" > "$d/b.yml"
  if cmp -s "$f" "$d/b.yml"; then echo "FAIL behavior mutant '$1' changed nothing"; fail=1; return; fi
  if bash "tests/factory-workflow/${3:-collect.sh}" "$d/b.yml" > "$d/b.out" 2>&1; then echo "FAIL behavior mutant '$1' was not caught"; fail=1; else echo "ok   caught (fixture): $1"; fi
}
bmutant "no nested check, plain git" 's/nested=\$\(find[^)]*\)/nested=""/; s/gs\(\) \{ git -c core.fsmonitor=false -c core.hooksPath=\/dev\/null -c submodule.recurse=false/gs() { git/; s/--ignore-submodules=all//'
bmutant "symlinks copied"            's/cp -P -- /cp -L -- /; s/\[ -f "\$src" \] && \[ ! -L "\$src" \]/[ -f "$src" ]/; s/\[ -L "\$out\/\$f" \] \|\| //'
bmutant "claude config not restored" 's/^          rm -f \.git\/config && cp .*$/          true/; s/-c core.fsmonitor=false //'
bmutant "PATH not reset after agent" 's/^          PATH=\/usr\/local\/bin:\/usr\/bin:\/bin$/          :/'
bmutant "install env keeps tokens"   's/^          nok=\(-u GITHUB_TOKEN.*\)$/          nok=(-u UNUSED_VARIABLE)/' setup.sh
bmutant "install plan dir unchecked" 's/case "\$dd" in .*\) echo "::warning::setup plan entry \$\{item\} skipped"; continue;; esac/:/' setup.sh
bmutant "ignore-scripts not applied" 's/ign=--ignore-scripts; fi/ign=""; fi/' setup.sh
bmutant "allowlist script unchecked" '/^          addscript\(\) \{$/{n;d}' allowlist.sh
bmutant "plan dir names unchecked"   "s/case \"\\\$dd\" in ''\|-\*\|\/\*\|\*\.\.\*\|\*\[!A-Za-z0-9._\/-\]\*\) continue;; esac/:/" allowlist.sh
bmutant "PATH guard removed, venv in checkout" 's/^            case "\$p\/" in .*refusing to put.*$/            :/; s/v="\$\{RUNNER_TEMP\}\/factory-venv\/\$\{vn\}"/v="$PWD\/$1\/.venv"/' setup.sh
bmutant "setup defaults to auto"     's/mode=\$\{MODE:-ignore-scripts\}/mode=${MODE:-auto}/' setup.sh
bmutant "installs see GITHUB_ENV"    's/ -u GITHUB_ENV -u GITHUB_PATH -u GITHUB_OUTPUT -u GITHUB_STATE//' setup.sh
bmutant "leftover processes kept"    's/^            reap "\$mark" .*$/            :/' setup.sh
bmutant "unhashed requirements"      's/elif ! reqok "/elif ! true "/' setup.sh
bmutant "option lines accepted"      's/-\*\) why="it has an option line/-*) ;; x) why="it has an option line/' setup.sh
bmutant "git config not restored"    's/^          for s in "\$\{RUNNER_TEMP\}\/git-config".*$/          :/' setup.sh
bmutant "setup files not excluded"   "s/^(          while IFS= read -r -d '' f;.*); excl\$/\\1/" setup.sh
bmutant "codex keeps setup files"    's/^          if \[ -f "\$u" \] && \[ ! -L "\$u" \] && \[ -s "\$u" \]; then gs --literal-pathspecs reset.*$/          :/'
bmutant "session not reaped"         's/pids="\$\(marked "\$1"\)\$\(insess "\$s0"\)"/pids="$(marked "$1")"/; s/^              if \[ -n "\$s0" \]; then pkill -KILL -s "\$s0".*$/              :/' setup.sh
bmutant "sweep kills nothing"        's/kill -STOP \$left 2> \/dev\/null \|\| true; kill -KILL \$left 2> \/dev\/null \|\| true; //'
bmutant "env not scrubbed"           's/^          for v in \$\(compgen -e\).*$/          :/'
bmutant "snapshots read from RUNNER_TEMP" 's/cp "\$T\/git-config" \.git\/config/cp "${RUNNER_TEMP}\/git-config" .git\/config/'
bmutant "seal accepts writable parents" 's/^            if \[ "\$u" != 0 \] \|\| .*; then$/            if false; then/'
bash tests/factory-workflow/collect.sh || fail=1
bash tests/factory-workflow/setup.sh || fail=1
bash tests/factory-workflow/allowlist.sh || fail=1
bash tests/factory-workflow/publish.sh || fail=1
exit $fail
