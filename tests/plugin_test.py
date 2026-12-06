#!/usr/bin/env python3
"""Tests for the Claude Code plugin route. Run: python3 -I tests/plugin_test.py"""
import importlib.util, json, os, sys

sys.dont_write_bytecode = True
root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
spec = importlib.util.spec_from_file_location("generate", os.path.join(root, "adapters", "generate.py"))
gen = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gen)
failures = 0


def check(name, ok):
    global failures
    print(("ok   " if ok else "FAIL ") + name)
    failures += 0 if ok else 1


names = ["pr-reviewer", "land-pr", "audit-deliver"]
ns = lambda t: gen.namespace_refs(t, names)
check("backticked agent is namespaced", ns("Spawn `pr-reviewer` now") == "Spawn `open-factory:pr-reviewer` now")
check("bare skill in prose is namespaced", ns("then audit-deliver (or land-pr).") == "then open-factory:audit-deliver (or open-factory:land-pr).")
check("already namespaced is left alone", ns("`open-factory:pr-reviewer`") == "`open-factory:pr-reviewer`")
check("frontmatter name line is left alone", ns("name: land-pr\nUse land-pr") == "name: land-pr\nUse open-factory:land-pr")
check("longer words are not touched", ns("my-pr-reviewer pr-reviewers") == "my-pr-reviewer pr-reviewers")
check("paths are not touched", ns("docs/land-pr.md ./pr-reviewer") == "docs/land-pr.md ./pr-reviewer")

check("code fences are not namespaced", ns("land-pr\n```\nland-pr\n```\nland-pr") == "open-factory:land-pr\n```\nland-pr\n```\nopen-factory:land-pr")
pt = lambda rel, t: gen.plugin_skill_text(rel, t, names)
check("AGENTS.md rewritten to the contract skill", "AGENTS.md" not in pt("x/SKILL.md", "per the AGENTS.md ask rules; run the AGENTS.md verification commands; see AGENTS.md") and "open-factory:contract" in pt("x/SKILL.md", "see AGENTS.md"))
check("understand-plan loads the contract first", pt("understand-plan/SKILL.md", "---\nname: understand-plan\n---\n1. Orient").split("\n---\n", 1)[1].startswith("0. Load the `open-factory:contract` skill first"))
check("other skills get no contract-first step", "0. Load" not in pt("land-pr/SKILL.md", "---\nname: land-pr\n---\n1. Go"))

pj = json.load(open(os.path.join(root, ".claude-plugin", "plugin.json")))
check("plugin skills dir is the generated namespaced copy", pj["skills"] == ["./dist/plugin/skills"])
contract = open(os.path.join(root, "dist", "plugin", "skills", "contract", "SKILL.md"), encoding="utf-8").read()
head, _, body = contract[4:].partition("\n---\n")
check("plugin note says pr-guard-paths.sh must be committed on the default branch", "scripts/pr-guard-paths.sh` committed on the default branch" in contract)
check("contract skill is model-invocable", "disable-model-invocation" not in head)
check("contract skill carries the AGENTS.md contract", all(l in body for l in open(os.path.join(root, "AGENTS.md"), encoding="utf-8").read().splitlines() if l.startswith("## ")))
plug = os.path.join(root, "dist", "plugin")
for dp, _, fs in os.walk(os.path.join(plug, "skills")):
    for f in fs:
        if f == "SKILL.md" and os.path.basename(dp) != "contract":
            check(f"plugin skill {os.path.basename(dp)} does not cite AGENTS.md", "AGENTS.md" not in open(os.path.join(dp, f), encoding="utf-8").read())
for a in ("pr-reviewer", "rust-specialist"):
    check(f"agent {a} does not cite AGENTS.md", "AGENTS.md" not in open(os.path.join(root, ".claude", "agents", a + ".md"), encoding="utf-8").read())
check("contract note says plugin note wins", "this note wins" in body.split("\n\n", 1)[0])
# Claude Code ignores `hooks:` in a plugin agent, so a plugin agent must never rely on one: no hooks key, and no Bash unless unguarded Bash is intended (none are)
for a in pj["agents"]:
    path = os.path.join(root, a)
    check(f"plugin agent file exists: {a}", os.path.isfile(path))
    fm = open(path, encoding="utf-8").read().split("---", 2)[1] if os.path.isfile(path) else ""
    check(f"plugin agent has no hooks frontmatter: {a}", "\nhooks:" not in fm)
    if a.endswith("/pr-reviewer.md"):
        check("plugin pr-reviewer is the generated no-shell copy", a == "./dist/plugin/agents/pr-reviewer.md" and "Bash" not in fm and "gh-guard" not in fm)
        check("plugin pr-reviewer says it has no shell", "has no shell" in open(path, encoding="utf-8").read())
check("plugin hooks.json does not pretend to guard the reviewer", "pr-reviewer" not in open(os.path.join(root, "hooks", "hooks.json"), encoding="utf-8").read())
sys.exit(1 if failures else 0)
