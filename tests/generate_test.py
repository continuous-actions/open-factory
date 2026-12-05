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
m, _ = parse("---\nname: a\ndescription: |- # strip\n  x\n---\nB\n")
check("block indicator with chomp and comment", m["description"], "x")
m, _ = parse("---\nname: a\ndescription: # only a comment\nmax_turns: 3\n---\nB\n")
check("empty value with comment", (m["description"], m["max_turns"]), ("", "3"))
m, _ = parse("---\nname: a\ndescription: |\n  line one\n  line two\n---\nB\n")
check("literal block scalar", m["description"], "line one\nline two")
m, _ = parse('---\npaths:\n  - "**/*.rs"\n  - \'a/**\'\n---\nB\n')
check("list items quoted either way", m["paths"], "**/*.rs\na/**")
m, _ = parse("---\nname: a\ndescription: café — \U0001F600\n---\nB\n")
check("unicode plain scalar", m["description"], "café — \U0001F600")
def fails(name, text, *needles):
    """The parser must raise FrontmatterError whose message names the file and line and mentions every needle."""
    global failures
    try:
        parse(text)
    except gen.FrontmatterError as e:
        msg = str(e)
        ok = bool(__import__("re").search(r"\.md:\d+: ", msg)) and all(n in msg for n in needles)
        check(name, ok, True) if ok else check(name, msg, "file:line with " + repr(needles))
    else:
        check(name, "no error", "FrontmatterError")


# odd descriptions that must parse exactly
m, _ = parse("---\nname: a\ndescription: plain text\n  continued here\n\n  after a blank line\nmax_turns: 5\n---\nB\n")
check("folded plain scalar", (m["description"], m["max_turns"]), ("plain text continued here\nafter a blank line", "5"))
m, _ = parse("---\nname: a\ndescription:\n  starts on the next line\n  and goes on # trailing\n---\nB\n")
check("plain scalar starting on next line", m["description"], "starts on the next line and goes on")
m, _ = parse("---\r\nname: a\r\ndescription: >-\r\n  one\r\n  two\r\nmax_turns: 4\r\n---\r\nline1\r\nline2\r\n")
check("CRLF block scalar", (m["description"], m["max_turns"], m["name"]), ("one two", "4", "a"))
m, _ = parse("---\nname: a\ndescription: 'say \"hi\" # not a comment' # real comment\n---\nB\n")
check("single quote holding double quotes and hash", m["description"], 'say "hi" # not a comment')
m, _ = parse('---\nname: a\ndescription: "tab\\there \\u00e9 \\ud83d\\ude00"\n---\nB\n')
check("double quoted JSON escapes", m["description"], "tab\there é \U0001F600")
m, _ = parse("---\nname: a\ndescription: C# and a#b # c\n---\nB\n")
check("hash without leading space is not a comment", m["description"], "C# and a#b")
m, _ = parse("---\nname: a\ndescription: see https://example.com/x:y\n---\nB\n")
check("colon without space in plain scalar", m["description"], "see https://example.com/x:y")
m, body = parse("---\nname: a\n---\nfirst\n---\nstill body\n")
check("body keeps later --- lines", body, "first\n---\nstill body\n")
m, _ = parse("﻿---\nname: a\n---\nB\n")
check("BOM tolerated", m["name"], "a")
m, _ = parse("---\n# leading comment\nname: a\n\n# between\ndescription: x\n---\nB\n")
check("comments and blank lines between keys", (m["name"], m["description"]), ("a", "x"))
m, _ = parse("---\npaths:\n- \"a/**\"   # comment\n- b/*.rs\n---\nB\n")
check("list at column 0 with comment and plain item", m["paths"], "a/**\nb/*.rs")
m, _ = parse("---\npaths: # note\n  - x\n---\nB\n")
check("list after key comment", m["paths"], "x")

m, _ = parse("---\nname: a\ndescription: a#b\tx#y # z\n---\nB\n")
check("hash only after space/tab starts a comment", m["description"], "a#b\tx#y")
m, _ = parse("---\nname: a\ndescription: x\t# tab comment\n---\nB\n")
check("tab before hash is a comment", m["description"], "x")
m, _ = parse("---\nname: a\ndescription: >\n\n  a\n  b\n---\nB\n")
check("folded block keeps leading blank line", m["description"], "\na b")
m, _ = parse("---\nname: a\ndescription:\n\n  a\n---\nB\n")
check("plain scalar ignores leading blank", m["description"], "a")

# unsupported input fails with file and line
fails("mis-indented list item", "---\npaths:\n  - a\n    - b\n---\nB\n", ":4:", "mis-indented")
fails("list items at differing indent", "---\npaths:\n- a\n  - b\n---\nB\n", ":4:", "mis-indented")
fails("lone surrogate", '---\nname: a\ndescription: "\\ud800"\n---\nB\n', ":3:", "surrogate")
for ch in ",]}":
    fails("plain value starting with " + ch, f"---\nname: a\ndescription: {ch}x\n---\nB\n", ":3:", "unsupported")
fails("flow sequence", "---\nname: a\npaths: [a, b]\n---\nB\n", ":3:", "unsupported")
fails("plain value with colon-space", "---\nname: a\ndescription: use this: always\n---\nB\n", ":3:", "': '")
fails("multi-line double quote", '---\nname: a\ndescription: "starts here\n  and ends there"\n---\nB\n', ":3:", "quoted")
fails("multi-line single quote", "---\nname: a\ndescription: 'starts\n  here'\n---\nB\n", ":3:")
fails("text after closing quote", '---\nname: a\ndescription: "ok" trailing\n---\nB\n', ":3:", "after quoted")
fails("bad escape in double quote", '---\nname: a\ndescription: "bad \\e escape"\n---\nB\n', ":3:")
fails("duplicate key", "---\nname: a\nname: b\n---\nB\n", ":3:", "duplicate")
fails("nested mapping", "---\nname: a\nmeta:\n  - k: v\n---\nB\n", ":4:", "mapping")
fails("tab indentation", "---\nname: a\ndescription: >\n\ttabbed\n---\nB\n", ":4:", "tab")
fails("keep chomping", "---\nname: a\ndescription: |+\n  x\n---\nB\n", ":3:", "block scalar")
fails("indent indicator", "---\nname: a\ndescription: |2\n  x\n---\nB\n", ":3:", "block scalar")
fails("anchor", "---\nname: &x a\n---\nB\n", ":2:")
fails("indented line outside a key", "---\n  name: a\n---\nB\n", ":2:")
fails("garbage line", "---\nname: a\njust some words\n---\nB\n", ":3:", "unsupported line")
fails("more-indented folded line", "---\nname: a\ndescription: >\n  a\n    b\n---\nB\n", ":5:", "folded")
fails("unindented block body", "---\nname: a\ndescription: |\nflush\n---\nB\n", ":4:")
fails("comment inside multi-line plain", "---\nname: a\ndescription: x\n  # c\n  y\n---\nB\n", ":4:", "comment")
fails("no opening fence", "name: a\n---\nB\n", ":1:", "start")
fails("no closing fence", "---\nname: a\nB\n", ":1:", "not closed")

import re as _re
# a rule without `paths` is a file:line error, not a KeyError
_real = gen.ROOT
_tmp = tempfile.mkdtemp()
_sh0 = __import__("shutil")
_sh0.copytree(_real, _tmp, dirs_exist_ok=True, ignore=_sh0.ignore_patterns(".git", "dist"))
_rules = os.path.join(_tmp, "rules-src")
_f = sorted(os.listdir(_rules))[0]
open(os.path.join(_rules, _f), "w").write("---\nname: x\n---\nBody\n")
_old = gen.ROOT
gen.ROOT = _tmp
try:
    gen.build(tempfile.mkdtemp())
    check("rule without paths", "no error", "FrontmatterError")
except gen.FrontmatterError as e:
    check("rule without paths", bool(_re.search(r"\.md:1: .*paths", str(e))), True)
finally:
    gen.ROOT = _old
    _sh0.rmtree(_tmp, ignore_errors=True)

# generated agent prompts say what each tool enforces
out = tempfile.mkdtemp()
gen.build(out)
rd = lambda rel: open(os.path.join(out, rel), encoding="utf-8").read()
codex = rd("dist/codex/.codex/agents/adversarial-reviewer.toml")
check("codex read-only says instruction, not enforced", "not one the tool enforces" in codex and "inherits the session sandbox" in codex, True)
check("codex full access has no tool note", "Tool limits" in rd("dist/codex/.codex/agents/rust-specialist.toml"), False)
check("gemini read-only states the tool list", "no shell and no write tools" in rd("dist/gemini/.gemini/agents/adversarial-reviewer.md"), True)
check("gemini read-only does not disclaim enforcement", "not one the tool enforces" in rd("dist/gemini/.gemini/agents/adversarial-reviewer.md"), False)
check("copilot read-only states the tool list", "no execute or edit tools" in rd("dist/copilot/.github/agents/adversarial-reviewer.agent.md"), True)
check("read-execute shell is instruction only", "not one the tool enforces" in rd("dist/copilot/.github/agents/security-auditor.agent.md"), True)
check("cursor read-only is hedged", "does not document" in rd("dist/cursor/.cursor/agents/adversarial-reviewer.md"), True)
check("claude agents get no appended note", "Tool limits" in rd(".claude/agents/adversarial-reviewer.md"), False)
check("every real source agent parses", sorted(f[:-3] for f in os.listdir(os.path.join(root, "agents-src"))) == sorted(f[:-3] for f in os.listdir(os.path.join(out, ".claude", "agents"))), True)
import shutil as _sh
_sh.rmtree(out, ignore_errors=True)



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
