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
GEMINI_TOOLS = {  # ids from geminicli.com/docs/reference/tools
    "read-only": ["read_file", "list_directory", "glob", "grep_search"],
    "read-execute": ["read_file", "list_directory", "glob", "grep_search", "run_shell_command"],
    "full": None,
}
COPILOT_TOOLS = {  # aliases from docs.github.com custom-agents-configuration
    "read-only": ["read", "search"],
    "read-execute": ["read", "search", "execute"],
    "full": None,
}
# Codex subagents inherit the parent sandbox and have no per-agent tool list, so read-only is prompt-only there.
CODEX_NOTE = {
    "read-only": "\n\nStay read-only: do not edit files or run commands that change state.",
    "read-execute": "\n\nStay read-only: run commands only to inspect or verify; do not edit files.",
    "full": "",
}
CODEX_EFFORT = {"low": "low", "medium": "medium", "high": "high", "xhigh": "xhigh", "max": "xhigh"}


def scalar(v):
    """Parse a YAML-ish scalar: double-quoted (JSON escapes), single-quoted, or plain; trailing ' #' comments dropped."""
    v = v.strip()
    if v.startswith('"'):
        val, _ = json.JSONDecoder().raw_decode(v)
        return val
    if v.startswith("'"):
        m = re.match(r"^'((?:[^']|'')*)'", v)
        if not m:
            raise ValueError(f"unterminated single-quoted scalar: {v}")
        return m.group(1).replace("''", "'")
    return re.sub(r"\s+#.*$", "", v)


def _block(lines, style):
    """Join the lines of a | (literal) or > (folded) block scalar, keeping relative indentation."""
    body = [l for l in lines]
    while body and not body[-1].strip():
        body.pop()
    indents = [len(l) - len(l.lstrip()) for l in body if l.strip()]
    base = min(indents) if indents else 0
    body = [l[base:] if l.strip() else "" for l in body]
    if style == "|":
        return "\n".join(body)
    out, para = [], []
    for l in body:
        if l:
            para.append(l)
        else:
            out.append(" ".join(para)); para = []
    out.append(" ".join(para))
    return "\n".join(p for p in out)


def split(path):
    s = open(path, encoding="utf-8").read().replace("\r\n", "\n")
    _, head, body = s.split("---\n", 2)
    meta, key, block, style = {}, None, None, None
    for line in head.split("\n"):
        if block is not None:  # inside a | or > block: any indented (or blank) line belongs to it
            if not line.strip() or line.startswith((" ", "\t")):
                block.append(line); continue
            meta[key] = _block(block, style); block = None
        m = re.match(r"^([A-Za-z_][A-Za-z0-9_-]*):\s*(.*)$", line)
        if m:
            key, v = m.group(1), m.group(2).strip()
            bm = re.match(r"^([|>])[+-]?\d*\s*(#.*)?$", v)
            if bm:
                block, style = [], bm.group(1); meta[key] = ""
            elif v.startswith("#"):
                meta[key] = ""
            else:
                meta[key] = scalar(v) if v else ""
        elif line.strip().startswith("- ") and key:
            item = scalar(line.strip()[2:])
            meta[key] = (meta[key] + "\n" if meta[key] else "") + item
    if block is not None:
        meta[key] = _block(block, style)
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
              f"developer_instructions = '''\n{body.strip()}{CODEX_NOTE[meta['access']]}\n'''\n")
        write(out, f"dist/gemini/.gemini/agents/{fn}",
              f"---\nname: {n}\ndescription: {json.dumps(d, ensure_ascii=False)}\nmax_turns: {meta['max_turns']}\n"
              + (("tools:\n" + "".join(f"  - {t}\n" for t in GEMINI_TOOLS[meta["access"]])) if GEMINI_TOOLS[meta["access"]] else "")
              + f"---\n{body}")
        write(out, f"dist/cursor/.cursor/agents/{fn}",
              f"---\nname: {n}\ndescription: {json.dumps(d, ensure_ascii=False)}\n"
              + ("readonly: true\n" if meta["access"] == "read-only" else "") + f"---\n{body}")
        write(out, f"dist/copilot/.github/agents/{n}.agent.md",
              f"---\nname: {n}\ndescription: {json.dumps(d, ensure_ascii=False)}\n"
              + (f"tools: {json.dumps(COPILOT_TOOLS[meta['access']])}\n" if COPILOT_TOOLS[meta["access"]] else "")
              + f"---\n{body}")
    build_plugin(out, src)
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


PLUGIN = "open-factory"
PLUGIN_NOTE = """> If this note conflicts with installer-route text further down (`CLAUDE.md`, `scripts/factory-check.sh`, `.claude/` or `.agents/` paths, `AGENTS.md` references), this note wins.
>
> Plugin route. This kit is installed as the Claude Code plugin `open-factory`, which cannot ship `CLAUDE.md`, so this skill carries the contract below. Plugin components are namespaced: skills are `open-factory:<skill>` and subagents are `open-factory:<agent>` (for example `open-factory:pr-reviewer`); use those exact names when you spawn an agent or invoke a skill. The plugin provides the agents, skills and hooks (secret guard, panic scan, fmt check, which need `jq`). It does not install `scripts/factory-check.sh`, the path-scoped Rust and WASM rules or the `.env` deny rules; run the cargo commands below directly.

"""
PLUGIN_CONTRACT_DESC = (
    "Open Factory engineering contract: when to stop and ask, the plan-implement-audit workflow, the verification commands and delivery rules. "
    "Load it at the start of any engineering task in a Rust repository (feature, bug fix, refactor, review or release), before planning or editing."
)


def plugin_names(src):
    """Skill and agent names that the plugin namespaces (skill dirs and agents-src file names)."""
    skills = sorted(os.listdir(src(".agents", "skills")))
    agents = sorted(fn[:-3] for fn in os.listdir(src("agents-src")))
    return skills + agents


def namespace_refs(text, names):
    """Prefix bare skill/agent names with `open-factory:`, leaving the frontmatter `name:` line and already-prefixed names alone."""
    pat = re.compile(r"(?<![\w:./-])(" + "|".join(re.escape(n) for n in sorted(names, key=len, reverse=True)) + r")(?![\w-])")
    out, fenced = [], False
    for line in text.split("\n"):
        if line.lstrip().startswith("```"):
            fenced = not fenced
            out.append(line)
        else:
            out.append(line if fenced or line.startswith("name:") else pat.sub(PLUGIN + r":\1", line))
    return "\n".join(out)


CONTRACT_REF = "the " + PLUGIN + ":contract skill"


def plugin_skill_text(rel, text, names):
    """Plugin copy of a SKILL.md: namespaced refs, AGENTS.md (absent in a plugin install) pointed at the contract skill, understand-plan loads the contract first."""
    text = namespace_refs(text, names)
    text = text.replace("the AGENTS.md ask rules", f"the ask rules in {CONTRACT_REF}")
    text = text.replace("the AGENTS.md verification commands", f"the verification commands in {CONTRACT_REF}")
    text = text.replace("AGENTS.md", CONTRACT_REF)
    if rel == "understand-plan/SKILL.md":
        head, sep, body = text.partition("\n---\n")
        text = head + sep + f"0. Load the `{PLUGIN}:contract` skill first if it is not already loaded; it holds the ask rules, workflow and verification commands.\n" + body
    return text


def build_plugin(out, src):
    """Plugin copies of the skills (namespaced references, since a plugin namespaces its agents and skills) plus the contract skill."""
    names = plugin_names(src)
    for d in sorted(os.listdir(src(".agents", "skills"))):
        for dp, _, fs in os.walk(src(".agents", "skills", d)):
            for f in sorted(fs):
                rel = os.path.relpath(os.path.join(dp, f), src(".agents", "skills"))
                text = open(os.path.join(dp, f), encoding="utf-8").read()
                write(out, f"dist/plugin/skills/{rel}", plugin_skill_text(rel, text, names) if f == "SKILL.md" else text)
    contract = open(src("AGENTS.md"), encoding="utf-8").read().replace("\r\n", "\n")
    write(out, "dist/plugin/skills/contract/SKILL.md",
          f"---\nname: contract\ndescription: {json.dumps(PLUGIN_CONTRACT_DESC)}\n---\n"
          + PLUGIN_NOTE + namespace_refs(contract, names))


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
