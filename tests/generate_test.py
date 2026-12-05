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
sys.exit(1 if failures else 0)
