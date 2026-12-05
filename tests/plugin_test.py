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

pj = json.load(open(os.path.join(root, ".claude-plugin", "plugin.json")))
check("plugin skills dir is the generated namespaced copy", pj["skills"] == ["./dist/plugin/skills"])
contract = open(os.path.join(root, "dist", "plugin", "skills", "contract", "SKILL.md"), encoding="utf-8").read()
head, _, body = contract[4:].partition("\n---\n")
check("contract skill is model-invocable", "disable-model-invocation" not in head)
check("contract skill carries the AGENTS.md contract", all(l in body for l in open(os.path.join(root, "AGENTS.md"), encoding="utf-8").read().splitlines() if l.startswith("## ")))
sys.exit(1 if failures else 0)
