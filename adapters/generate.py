#!/usr/bin/env python3
"""Generate per-tool adapter files from the neutral sources.

Sources (edit these):  AGENTS.md, .agents/skills/, agents-src/, rules-src/
Generated (do not edit): CLAUDE.md, .claude/{agents,rules,skills}, dist/<tool>/...
Usage: python3 -I adapters/generate.py [--check]   (--check fails if outputs are stale)
"""
import json, os, re, shutil, sys, tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CLAUDE_TIER = {"fast": "haiku", "balanced": "sonnet", "deep": "opus"}
CLAUDE_TOOLS = {"read-only": "Read, Glob, Grep", "read-execute": "Read, Glob, Grep, Bash", "full": None}
# Per-tool tool limits for read-only roles (absent = inherit everything).
GEMINI_TOOLS = {"read-only": ["read_file", "list_directory", "glob", "grep_search"],
                "read-execute": ["read_file", "list_directory", "glob", "grep_search", "run_shell_command"], "full": None}
COPILOT_TOOLS = {"read-only": ["read", "search"], "read-execute": ["read", "search", "execute"], "full": None}
CODEX_EFFORT = {"low": "low", "medium": "medium", "high": "high", "xhigh": "high", "max": "high"}


def split(path):
    s = open(path, encoding="utf-8").read()
    _, head, body = s.split("---\n", 2)
    meta, key = {}, None
    for line in head.splitlines():
        m = re.match(r"^([A-Za-z_]+):\s*(.*)$", line)
        if m:
            key = m.group(1); v = m.group(2)
            meta[key] = json.loads(v) if v.startswith('"') else v
        elif line.strip().startswith("- ") and key:
            meta[key] = (meta[key] + "\n" if meta[key] else "") + line.strip()[2:].strip().strip('"')
    return meta, body


def write(out, rel, text):
    p = os.path.join(out, rel)
    os.makedirs(os.path.dirname(p), exist_ok=True)
    with open(p, "w", encoding="utf-8", newline="\n") as f:
        f.write(text)


def build(out):
    src = lambda *a: os.path.join(ROOT, *a)
    # instruction shims
    write(out, "CLAUDE.md", "@AGENTS.md\n")
    write(out, "dist/gemini/GEMINI.md", "@AGENTS.md\n")
    # skills (portable source -> Claude Code location)
    shutil.copytree(src(".agents", "skills"), os.path.join(out, ".claude", "skills"))
    # agents
    for fn in sorted(os.listdir(src("agents-src"))):
        meta, body = split(src("agents-src", fn))
        n, d = meta["name"], meta["description"]
        tools = CLAUDE_TOOLS[meta["access"]]
        write(out, f".claude/agents/{fn}",
              f"---\nname: {n}\ndescription: {json.dumps(d, ensure_ascii=False)}\n" + (f"tools: {tools}\n" if tools else "") +
              f"model: {CLAUDE_TIER[meta['tier']]}\neffort: {meta['effort']}\nmaxTurns: {meta['max_turns']}\n---\n{body}")
        assert "'''" not in body
        write(out, f"dist/codex/.codex/agents/{n}.toml",
              f'name = "{n}"\ndescription = {json.dumps(d, ensure_ascii=False)}\n'
              f'model_reasoning_effort = "{CODEX_EFFORT[meta["effort"]]}"\n'
              + ('sandbox_mode = "read-only"\n' if meta["access"] == "read-only" else "") +
              f"developer_instructions = '''\n{body.strip()}\n'''\n")
        gt, ct = GEMINI_TOOLS[meta["access"]], COPILOT_TOOLS[meta["access"]]
        write(out, f"dist/gemini/.gemini/agents/{fn}",
              f"---\nname: {n}\ndescription: {json.dumps(d, ensure_ascii=False)}\n" +
              (f"tools: {json.dumps(gt)}\n" if gt else "") + f"max_turns: {meta['max_turns']}\n---\n{body}")
        write(out, f"dist/copilot/.github/agents/{n}.agent.md",
              f"---\nname: {n}\ndescription: {json.dumps(d, ensure_ascii=False)}\n" +
              (f"tools: {json.dumps(ct)}\n" if ct else "") + f"---\n{body}")
        write(out, f"dist/cursor/.cursor/agents/{fn}",
              f"---\nname: {n}\ndescription: {json.dumps(d, ensure_ascii=False)}\n" +
              ("readonly: true\n" if meta["access"] == "read-only" else "") + f"---\n{body}")
    # path-scoped rules
    for fn in sorted(os.listdir(src("rules-src"))):
        meta, body = split(src("rules-src", fn))
        base = fn[:-3]
        globs = meta["paths"].split("\n")
        write(out, f".claude/rules/{fn}", open(src("rules-src", fn), encoding="utf-8").read())
        write(out, f"dist/cursor/.cursor/rules/{base}.mdc",
              f"---\ndescription: {body.strip().splitlines()[0].lstrip('# ')}\nglobs: {','.join(globs)}\nalwaysApply: false\n---\n{body}")
        write(out, f"dist/copilot/.github/instructions/{base}.instructions.md",
              f"---\napplyTo: \"{','.join(globs)}\"\n---\n{body}")


def tree(d):
    res = {}
    for dp, _, fs in os.walk(d):
        for f in fs:
            p = os.path.join(dp, f); rel = os.path.relpath(p, d)
            res[rel] = open(p, "rb").read()
    return res


def main():
    extra = [a for a in sys.argv[1:] if a != "--check"]
    if extra:
        print(__doc__); return 2
    check = "--check" in sys.argv
    tmp = tempfile.mkdtemp()
    try:
        build(tmp)
        new = tree(tmp)
        owned = [".claude/agents", ".claude/rules", ".claude/skills", "dist"]
        cur = {}
        for o in owned:
            for rel, data in tree(os.path.join(ROOT, o)).items() if os.path.isdir(os.path.join(ROOT, o)) else []:
                cur[os.path.join(o, rel)] = data
        if os.path.exists(os.path.join(ROOT, "CLAUDE.md")):
            cur["CLAUDE.md"] = open(os.path.join(ROOT, "CLAUDE.md"), "rb").read()
        if check:
            bad = sorted(set(new) ^ set(cur) | {k for k in new if k in cur and new[k] != cur[k]})
            if bad:
                print("stale generated files (run: python3 -I adapters/generate.py):\n  " + "\n  ".join(bad)); return 1
            print("generated files up to date"); return 0
        for o in owned:
            shutil.rmtree(os.path.join(ROOT, o), ignore_errors=True)
        for rel, data in new.items():
            p = os.path.join(ROOT, rel); os.makedirs(os.path.dirname(p), exist_ok=True)
            open(p, "wb").write(data)
        print(f"wrote {len(new)} files"); return 0
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
