#!/usr/bin/env bash
# Static checks for the issue-to-PR workflow. Usage: bash tests/factory-workflow/run.sh
set -u
cd "$(dirname "${BASH_SOURCE[0]}")/../.." || exit 1
f=.github/workflows/factory.yml; fail=0
ok() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }
ok "valid YAML"                    "python3 -I -c 'import yaml,sys; yaml.safe_load(open(\"$f\"))' 2>/dev/null || ruby -ryaml -e 'YAML.load_file(\"$f\")' 2>/dev/null"
ok "label trigger only"            "grep -q 'types: \[labeled\]' $f && grep -q \"github.event.label.name == 'factory'\" $f"
ok "skips pull requests"           "grep -q 'issue.pull_request' $f"
ok "turn cap"                      "grep -q -- '--max-turns' $f"
ok "budget cap"                    "grep -q -- '--max-budget-usd' $f"
ok "job timeout"                   "grep -q 'timeout-minutes' $f"
ok "draft PRs only"                "grep -q 'gh pr create --draft' $f"
ok "no merge allowed"              "! grep -E 'Bash\(gh pr merge|--force|push origin (main|HEAD:refs/heads/main)' $f"
ok "no issue text in prompt"       "! grep -E 'event\.issue\.(title|body)|comment\.body' $f"
ok "no write-all permissions"      "! grep -q 'write-all' $f"
exit $fail
