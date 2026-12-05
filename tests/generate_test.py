#!/usr/bin/env python3
"""Unit tests for adapters/generate.py frontmatter parsing. Run: python3 -I tests/generate_test.py"""
import importlib.util, os, sys, tempfile

sys.dont_write_bytecode = True

root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
spec = importlib.util.spec_from_file_location("generate", os.path.join(root, "adapters", "generate.py"))
gen = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gen)

failures = 0


def parse(text):
    with tempfile.NamedTemporaryFile("w", suffix=".md", delete=False, encoding="utf-8", newline="") as f:
        f.write(text)
    try:
        return gen.split(f.name)
    finally:
        os.unlink(f.name)


def check(name, got, want):
    global failures
    if got == want:
        print("ok   " + name)
    else:
        print(f"FAIL {name}: got {got!r}, want {want!r}")
        failures += 1


m, body = parse('---\nname: a\ndescription: "x: y # not a comment \\" q"\n---\nBody\n')
check("double quoted with colon, hash, escape", m["description"], 'x: y # not a comment " q')
m, _ = parse("---\nname: a\ndescription: 'it''s: fine'\n---\nB\n")
check("single quoted with doubled quote", m["description"], "it's: fine")
m, _ = parse('---\nname: a  # trailing comment\ndescription: "ok" # comment\n---\nB\n')
check("trailing comments", (m["name"], m["description"]), ("a", "ok"))
m, body = parse("---\r\nname: a\r\ndescription: crlf\r\n---\r\nline\r\n")
check("CRLF", (m["description"], body), ("crlf", "line\n"))
m, _ = parse("---\nname: a\ndescription: >\n  folded text\n  continues here\nmax_turns: 5\n---\nB\n")
check("folded block scalar", (m["description"], m["max_turns"]), ("folded text continues here", "5"))
m, _ = parse("---\nname: a\ndescription: >-\n  a\n\n  b\n---\nB\n")
check("folded blank line is a newline", m["description"], "a\nb")
m, _ = parse("---\nname: a\ndescription: |\n  - item\n    nested\n  more\n---\nB\n")
check("literal block keeps dash line and indentation", m["description"], "- item\n  nested\nmore")
m, _ = parse("---\nname: a\ndescription: |+ # keep\n  x\n---\nB\n")
check("block indicator with chomp and comment", m["description"], "x")
m, _ = parse("---\nname: a\ndescription: # only a comment\nmax_turns: 3\n---\nB\n")
check("empty value with comment", (m["description"], m["max_turns"]), ("", "3"))
m, _ = parse("---\nname: a\ndescription: |\n  line one\n  line two\n---\nB\n")
check("literal block scalar", m["description"], "line one\nline two")
m, _ = parse('---\npaths:\n  - "**/*.rs"\n  - \'a/**\'\n---\nB\n')
check("list items quoted either way", m["paths"], "**/*.rs\na/**")
m, _ = parse("---\nname: a\ndescription: café — \U0001F600\n---\nB\n")
check("unicode plain scalar", m["description"], "café — \U0001F600")

# scoped Bash for pr-reviewer: Claude only; every other tool stays read-only and honest
out = tempfile.mkdtemp()
gen.build(out)
rd = lambda rel: open(os.path.join(out, rel), encoding="utf-8").read()
tools = [l for l in rd(".claude/agents/pr-reviewer.md").splitlines() if l.startswith("tools:")]
check("claude pr-reviewer tools", tools, ["tools: Read, Glob, Grep, Bash"])
pr = rd(".claude/agents/pr-reviewer.md")
check("pr-reviewer has no scoped Bash pattern (Claude ignores it and grants all of Bash)", "Bash(" in pr.split("---", 2)[1], False)
check("pr-reviewer frontmatter wires the PreToolUse gh guard", 'matcher: "Bash"' in pr and ".claude/hooks/pr-reviewer-gh-guard.sh" in pr.split("---", 2)[1] and "PreToolUse" in pr.split("---", 2)[1], True)
check("guard script exists and is executable", os.access(os.path.join(os.path.dirname(os.path.abspath(gen.__file__)), "..", ".claude", "hooks", "pr-reviewer-gh-guard.sh"), os.X_OK), True)
check("only pr-reviewer carries the guard", [f for f in os.listdir(os.path.join(out, ".claude/agents")) if "gh-guard" in rd(".claude/agents/" + f)], ["pr-reviewer.md"])
check("claude read-execute agents keep plain Bash", "tools: Read, Glob, Grep, Bash\n" in rd(".claude/agents/security-auditor.md"), True)
for rel, banned in [("dist/gemini/.gemini/agents/pr-reviewer.md", ("run_shell_command", "claude_tools")),
                    ("dist/copilot/.github/agents/pr-reviewer.agent.md", ("execute", "claude_tools")),
                    ("dist/cursor/.cursor/agents/pr-reviewer.md", ("claude_tools", "Bash")),
                    ("dist/codex/.codex/agents/pr-reviewer.toml", ("claude_tools", "Bash(" ))]:
    check("no shell or leaked field in " + rel, [b for b in banned if b in rd(rel).split("---", 2)[1] if rel.endswith(".md")] if rel.endswith(".md") else [b for b in banned if b in rd(rel).split("developer_instructions")[0]], [])
check("pr-reviewer body admits CI is UNVERIFIED without a shell", "CI: UNVERIFIED" in rd("dist/codex/.codex/agents/pr-reviewer.toml"), True)
sys.exit(1 if failures else 0)
