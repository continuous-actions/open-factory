#!/usr/bin/env bash
# Static checks for the issue-to-PR workflow, plus mutants that MUST fail. Usage: bash tests/factory-workflow/run.sh
set -u
cd "$(dirname "${BASH_SOURCE[0]}")/../.." || exit 1
f=.github/workflows/factory.yml; c=tests/factory-workflow/check.py; fail=0
if python3 -I "$c" "$f"; then echo "ok   workflow passes"; else echo "FAIL workflow"; fail=1; fi
d=$(mktemp -d); trap 'rm -rf "$d"' EXIT
mutant() { # name sed-expr
  sed -E "$2" "$f" > "$d/m.yml"
  if cmp -s "$f" "$d/m.yml"; then echo "FAIL mutant '$1' changed nothing"; fail=1; return; fi
  if python3 -I "$c" "$d/m.yml" >/dev/null 2>&1; then echo "FAIL mutant '$1' was not caught"; fail=1; else echo "ok   caught: $1"; fi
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
mutant "merge"                      's/gh pr create --draft/gh pr create --draft; gh pr merge/'
exit $fail
