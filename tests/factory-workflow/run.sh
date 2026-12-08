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
# behavior mutants: the fixture tests must fail when the guards are removed from the real step text
bmutant() { # name sed-expr
  sed -E "$2" "$f" > "$d/b.yml"
  if cmp -s "$f" "$d/b.yml"; then echo "FAIL behavior mutant '$1' changed nothing"; fail=1; return; fi
  if bash tests/factory-workflow/collect.sh "$d/b.yml" > "$d/b.out" 2>&1; then echo "FAIL behavior mutant '$1' was not caught"; fail=1; else echo "ok   caught (fixture): $1"; fi
}
bmutant "no nested check, plain git" 's/nested=\$\(find[^)]*\)/nested=""/; s/gs\(\) \{ git -c core.fsmonitor=false -c core.hooksPath=\/dev\/null -c submodule.recurse=false/gs() { git/; s/--ignore-submodules=all//'
bmutant "symlinks copied"            's/cp -P -- /cp -L -- /; s/\[ -f "\$src" \] && \[ ! -L "\$src" \]/[ -f "$src" ]/; s/\[ -L "\$out\/\$f" \] \|\| //'
bmutant "claude config not restored" 's/^          rm -f \.git\/config && cp .*$/          true/; s/-c core.fsmonitor=false //'
bash tests/factory-workflow/collect.sh || fail=1
bash tests/factory-workflow/allowlist.sh || fail=1
bash tests/factory-workflow/publish.sh || fail=1
exit $fail
