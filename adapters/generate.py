#!/usr/bin/env python3
"""Generate per-tool adapter files from the neutral sources.

Sources (edit these):  AGENTS.md, .agents/skills/, agents-src/, rules-src/
Generated (do not edit): CLAUDE.md, .claude/{agents,rules,skills}, dist/<tool>/...
Usage: python3 -I adapters/generate.py [--check]   (--check fails if outputs are stale)
Frontmatter parsing is a strict subset of YAML (see FrontmatterError below); unsupported syntax fails with file:line.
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
# Per-tool wording appended to each non-Claude agent prompt so it matches what the tool enforces.
# Enforced = the adapter emits a tool limit (Gemini `tools:`, Copilot `tools:`, Cursor `readonly`); a shell can still
# write files, so read-execute never forbids editing by enforcement. Codex emits no limits at all.
# (tests/smoke/run.sh looks for "Stay read-only" in the Codex read-only prompts.)
_INSTRUCTION = "Do not edit files or run commands that change state; this is a rule you follow, not one the tool enforces."
_INSPECT = "Run commands only to inspect or verify and do not edit files; the shell could technically modify files, so this is a rule you follow, not one the tool enforces."
TOOL_NOTE = {
    "codex": {
        "read-only": "Stay read-only. Codex does not restrict tools per agent: this agent inherits the session sandbox and could technically edit files or run commands. " + _INSTRUCTION,
        "read-execute": "Codex does not restrict tools per agent: this agent inherits the session sandbox. " + _INSPECT,
    },
    "gemini": {
        "read-only": "Gemini CLI limits this agent to read-only tools (read, list, glob, grep) through its tools list: it has no shell and no write tools.",
        "read-execute": "Gemini CLI limits this agent to read tools plus the shell. " + _INSPECT,
    },
    "copilot": {
        "read-only": "Copilot limits this agent to read and search tools through its tools list: it has no execute or edit tools.",
        "read-execute": "Copilot limits this agent to read, search and execute tools. " + _INSPECT,
    },
    "cursor": {
        "read-only": "This agent is marked readonly in Cursor, which restricts writes; Cursor does not document whether shell commands are blocked. " + _INSTRUCTION,
        "read-execute": "Cursor does not restrict tools for this agent. " + _INSPECT,
    },
}
GENERIC_CAVEAT = "Where this prompt says you cannot run commands or edit files, read it as that rule, not as a guarantee of what the tool blocks."


def tool_note(tool, access):
    """Closing paragraph ('' for full access) saying honestly what `tool` enforces for this access level."""
    n = TOOL_NOTE[tool].get(access)
    if not n:
        return ""
    if "not one the tool enforces" in n:
        n += " " + GENERIC_CAVEAT
    return "Tool limits. " + n


def with_note(body, tool, access):
    n = tool_note(tool, access)
    return body if not n else body.rstrip("\n") + "\n\n" + n + "\n"


CODEX_EFFORT = {"low": "low", "medium": "medium", "high": "high", "xhigh": "xhigh", "max": "xhigh"}


class FrontmatterError(ValueError):
    """Unsupported or malformed frontmatter; the message starts with `file:line:`."""


# The frontmatter subset we accept; anything else raises FrontmatterError naming file and line.
#   key: value        plain, 'single-quoted' or "double-quoted" (JSON escapes) scalar, optional trailing ` # comment`
#   key: plain text   a plain scalar may continue on more-indented lines (folded with single spaces)
#   key: | or >       block scalar: indented lines, literal or folded; `-` chomping accepted; trailing newlines
#                     are always dropped (these are metadata strings); `+` and indent digits are rejected
#   key:              followed by "- item" lines, each a one-line scalar; stored newline-joined
# Rejected loudly: plain values starting with , ] }; mis-indented list items; lone surrogates; flow collections ([..], {..}), nested mappings, anchors/tags, multi-line quoted scalars,
# duplicate keys, tab indentation, a plain value containing ': ', text after a closing quote.
_KEY = re.compile(r"^([A-Za-z_][A-Za-z0-9_-]*):(?:[ \t]+(.*))?$")
_BLOCK = re.compile(r"^([|>])(-?)[ \t]*(?:#.*)?$")
_TAIL = re.compile(r"^\s*(?:#.*)?$")


def _fail(path, lineno, msg):
    raise FrontmatterError(f"{path}:{lineno}: {msg}")


def _plain(path, lineno, v):
    v = re.sub(r"(^|[ \t])#.*$", "", v).strip()
    if v[:1] in ("[", "{", "&", "*", "!", "%", "@", "`", "?", "|", ">", "#", ",", "]", "}") or (v[:1] == "-" and v[1:2] in ("", " ")):
        _fail(path, lineno, f"unsupported YAML value {v!r} (quote it, or use a block scalar)")
    if ": " in v or v.endswith(":"):
        _fail(path, lineno, f"plain value {v!r} contains ': ' (quote it)")
    return v


def scalar(path, lineno, v):
    """One single-line scalar: double-quoted (JSON escapes), single-quoted, or plain. A trailing ` # comment` is dropped."""
    v = v.strip()
    if v.startswith('"'):
        try:
            val, end = json.JSONDecoder().raw_decode(v)
        except ValueError as e:
            _fail(path, lineno, f"bad or unterminated double-quoted scalar (multi-line quoted scalars are unsupported): {e}")
        if not _TAIL.match(v[end:]):
            _fail(path, lineno, f"unexpected text after quoted scalar: {v[end:].strip()!r}")
        if isinstance(val, str):
            try:
                val.encode("utf-8")
            except UnicodeEncodeError:
                _fail(path, lineno, "double-quoted scalar contains a lone surrogate escape")
        return val
    if v.startswith("'"):
        m = re.match(r"^'((?:[^']|'')*)'", v)
        if not m:
            _fail(path, lineno, "unterminated single-quoted scalar (multi-line quoted scalars are unsupported)")
        if not _TAIL.match(v[m.end():]):
            _fail(path, lineno, f"unexpected text after quoted scalar: {v[m.end():].strip()!r}")
        return m.group(1).replace("''", "'")
    return _plain(path, lineno, v)


def _fold(texts):
    """YAML folding: adjacent lines join with a space, each blank line becomes one newline."""
    out, nl = "", 0
    for t in texts:
        if not t:
            nl += 1
            continue
        out = (out + ("\n" * nl if nl else " ") + t) if out else "\n" * nl + t
        nl = 0
    return out


def _block(path, lines, style):
    """Value of a | (literal) or > (folded) block scalar; `lines` are (lineno, text) pairs."""
    lines = list(lines)
    while lines and not lines[-1][1].strip():
        lines.pop()
    base = min((len(l) - len(l.lstrip(" ")) for _, l in lines if l.strip()), default=0)
    if lines and base == 0:
        _fail(path, lines[0][0], "block scalar content must be indented")
    text = []
    for n, l in lines:
        if l.strip() and l[:base].strip():
            _fail(path, n, "inconsistent block scalar indentation")
        text.append(l[base:] if l.strip() else "")
        if style == ">" and text[-1][:1] == " ":
            _fail(path, n, "more-indented lines in a folded (>) block are unsupported; use |")
    return "\n".join(text) if style == "|" else _fold(text)


def _split_frontmatter(path, s):
    lines = s.replace("\r\n", "\n").lstrip("﻿").split("\n")
    if lines[0].rstrip() != "---":
        _fail(path, 1, "frontmatter must start with a '---' line")
    for i in range(1, len(lines)):
        if lines[i].rstrip() == "---":
            return lines[1:i], "\n".join(lines[i + 1:])
    _fail(path, 1, "frontmatter is not closed by a '---' line")


def _plain_lines(path, lines):
    """Multi-line plain scalar; a comment line inside it is an error rather than silently dropped."""
    texts = []
    while lines and not lines[0][1]:
        lines = lines[1:]
    for n, t in lines:
        if t.startswith("#"):
            _fail(path, n, "comment line inside a multi-line plain scalar is unsupported")
        texts.append(_plain(path, n, t) if t else "")
    return _fold(texts)


def split(path):
    """Parse `---` frontmatter (see the subset above) into ({key: str}, body)."""
    head, body = _split_frontmatter(path, open(path, encoding="utf-8").read())
    meta, i = {}, 0
    while i < len(head):
        line, lineno = head[i], i + 2
        i += 1
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        if line[0] in " \t" or line.startswith("- "):
            _fail(path, lineno, f"unexpected indented or list line outside a key: {line.strip()!r}")
        m = _KEY.match(line)
        if not m:
            _fail(path, lineno, f"unsupported line (expected 'key: value'): {line!r}")
        key, v = m.group(1), (m.group(2) or "").strip()
        if key in meta:
            _fail(path, lineno, f"duplicate key {key!r}")
        rest = []  # lines owned by this key: blank, indented, or column-0 list items
        while i < len(head) and (not head[i].strip() or head[i][0] in " \t" or head[i].startswith("- ")):
            rest.append((i + 2, head[i])); i += 1
        while rest and not rest[-1][1].strip():
            rest.pop()
        for n, l in rest:
            if "\t" in l[:len(l) - len(l.lstrip(" \t"))]:
                _fail(path, n, "tab indentation is unsupported")
        bm = _BLOCK.match(v)
        if bm:
            meta[key] = _block(path, rest, bm.group(1))
        elif v[:1] in ("|", ">"):
            _fail(path, lineno, f"unsupported block scalar header {v!r} (only | or > with optional -)")
        elif not v or v.startswith("#"):
            items = [(n, l.strip()) for n, l in rest if l.strip() and not l.lstrip().startswith("#")]
            if not items:
                meta[key] = ""
            elif items[0][1].startswith("- "):
                vals = []
                ind = {n: len(l) - len(l.lstrip(" ")) for n, l in rest}
                for n, t in items:
                    if ind[n] != ind[items[0][0]]:
                        _fail(path, n, "mis-indented list item (all items must share one indent)")
                    if not t.startswith("- "):
                        _fail(path, n, "list items cannot be mixed with other text")
                    if re.match(r"^[A-Za-z_][\w-]*:(\s|$)", t[2:]):
                        _fail(path, n, "mappings inside lists are unsupported")
                    vals.append(scalar(path, n, t[2:]))
                meta[key] = "\n".join(vals)
            else:
                meta[key] = _plain_lines(path, [(n, l.strip()) for n, l in rest])
        elif v[0] in "\"'":
            if any(l.strip() for _, l in rest):
                _fail(path, lineno, "multi-line quoted scalars are unsupported")
            meta[key] = scalar(path, lineno, v)
        elif any(l.strip() for _, l in rest):
            meta[key] = _plain_lines(path, [(lineno, v)] + [(n, l.strip()) for n, l in rest])
        else:
            meta[key] = scalar(path, lineno, v)
    return meta, body


def write(out, rel, text):
    p = os.path.join(out, rel)
    os.makedirs(os.path.dirname(p), exist_ok=True)
    with open(p, "w", encoding="utf-8", newline="\n") as f:
        f.write(text)


def check_agent(path, meta):
    """Fail with the file name on a missing key or unknown access/tier/effort instead of a bare KeyError."""
    for k in ("name", "description", "access", "tier", "effort", "max_turns"):
        if not meta.get(k):
            raise FrontmatterError(f"{path}: missing or empty frontmatter key {k!r}")
    for k, allowed in (("access", CLAUDE_TOOLS), ("tier", CLAUDE_TIER), ("effort", CODEX_EFFORT)):
        if meta[k] not in allowed:
            raise FrontmatterError(f"{path}: {k} must be one of {sorted(allowed)}, got {meta[k]!r}")
    if not meta["max_turns"].isdigit():
        raise FrontmatterError(f"{path}: max_turns must be a number, got {meta['max_turns']!r}")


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
        check_agent(src("agents-src", fn), meta)
        n, d = meta["name"], meta["description"]
        tools = CLAUDE_TOOLS[meta["access"]]
        if meta.get("claude_tools"):  # optional extra Claude Code tools (names only; pair Bash with claude_bash_guard); Claude Code only, other tools stay on `access`
            tools = ", ".join([tools, meta["claude_tools"]]) if tools else None
        guard = meta.get("claude_bash_guard")  # frontmatter PreToolUse hook; `tools:` cannot scope Bash arguments
        hooks = (f'hooks:\n  PreToolUse:\n    - matcher: "Bash"\n      hooks:\n        - type: command\n'
                 f'          command: "\\"$CLAUDE_PROJECT_DIR\\"/.claude/hooks/{guard} || exit 2"\n') if guard else ""
        write(out, f".claude/agents/{fn}",
              f"---\nname: {n}\ndescription: {json.dumps(d, ensure_ascii=False)}\n" + (f"tools: {tools}\n" if tools else "") +
              f"model: {CLAUDE_TIER[meta['tier']]}\neffort: {meta['effort']}\nmaxTurns: {meta['max_turns']}\n{hooks}---\n{body}")
        assert "'''" not in body
        write(out, f"dist/codex/.codex/agents/{n}.toml",
              f'name = "{n}"\ndescription = {json.dumps(d, ensure_ascii=False)}\n'
              f'model_reasoning_effort = "{CODEX_EFFORT[meta["effort"]]}"\n'
              f"developer_instructions = '''\n{with_note(body.strip(), 'codex', meta['access']).rstrip()}\n'''\n")
        write(out, f"dist/gemini/.gemini/agents/{fn}",
              f"---\nname: {n}\ndescription: {json.dumps(d, ensure_ascii=False)}\nmax_turns: {meta['max_turns']}\n"
              + (("tools:\n" + "".join(f"  - {t}\n" for t in GEMINI_TOOLS[meta["access"]])) if GEMINI_TOOLS[meta["access"]] else "")
              + f"---\n{with_note(body, 'gemini', meta['access'])}")
        write(out, f"dist/cursor/.cursor/agents/{fn}",
              f"---\nname: {n}\ndescription: {json.dumps(d, ensure_ascii=False)}\n"
              + ("readonly: true\n" if meta["access"] == "read-only" else "") + f"---\n{with_note(body, 'cursor', meta['access'])}")
        write(out, f"dist/copilot/.github/agents/{n}.agent.md",
              f"---\nname: {n}\ndescription: {json.dumps(d, ensure_ascii=False)}\n"
              + (f"tools: {json.dumps(COPILOT_TOOLS[meta['access']])}\n" if COPILOT_TOOLS[meta["access"]] else "")
              + f"---\n{with_note(body, 'copilot', meta['access'])}")
    build_plugin(out, src)
    # Plugin agents cannot carry `hooks:` (Claude Code ignores it for plugin agents), so a guarded-Bash agent would get an
    # unrestricted shell. The plugin copy therefore drops Bash and the hook: it stays read-only and reports CI as UNVERIFIED.
    for fn in sorted(os.listdir(src("agents-src"))):
        meta, body = split(src("agents-src", fn))
        if not meta.get("claude_bash_guard"):
            continue
        assert meta["access"] == "read-only", f"{fn}: a plugin copy of a guarded agent must be read-only (no Bash)"
        write(out, f"dist/plugin/agents/{fn}",
              f"---\nname: {meta['name']}\ndescription: {json.dumps(meta['description'], ensure_ascii=False)}\n"
              f"tools: {CLAUDE_TOOLS[meta['access']]}\nmodel: {CLAUDE_TIER[meta['tier']]}\neffort: {meta['effort']}\nmaxTurns: {meta['max_turns']}\n---\n"
              f"{body.rstrip(chr(10))}\n\n{PLUGIN_AGENT_NOTE}\n")
    # path-scoped rules
    for fn in sorted(os.listdir(src("rules-src"))):
        meta, body = split(src("rules-src", fn))
        base = fn[:-3]
        if not meta.get("paths"):
            raise FrontmatterError(f"{src('rules-src', fn)}:1: rule is missing a non-empty 'paths' key")
        globs = meta["paths"].split("\n")
        write(out, f".claude/rules/{fn}", open(src("rules-src", fn), encoding="utf-8").read())
        write(out, f"dist/cursor/.cursor/rules/{base}.mdc",
              f"---\ndescription: {body.strip().splitlines()[0].lstrip('# ')}\nglobs: {','.join(globs)}\nalwaysApply: false\n---\n{body}")
        write(out, f"dist/copilot/.github/instructions/{base}.instructions.md",
              f"---\napplyTo: \"{','.join(globs)}\"\n---\n{body}")


PLUGIN = "open-factory"
PLUGIN_AGENT_NOTE = ("Tool limits. This plugin copy has no shell: a plugin agent cannot carry the hook that would limit its shell to the three `gh pr` commands, "
                     "so the shell is left out instead of left open. Treat CI and the head SHA as UNVERIFIED and write `CI: UNVERIFIED (pasted by the orchestrator)`; "
                     "the orchestrator must run `gh pr checks` and re-check the head SHA itself before it merges.")
PLUGIN_NOTE = """> If this note conflicts with installer-route text further down (`CLAUDE.md`, `scripts/factory-check.sh`, `.claude/` or `.agents/` paths, `AGENTS.md` references), this note wins.
>
> Plugin route. This kit is installed as the Claude Code plugin `open-factory`, which cannot ship `CLAUDE.md`, so this skill carries the contract below. Plugin components are namespaced: skills are `open-factory:<skill>` and subagents are `open-factory:<agent>` (for example `open-factory:pr-reviewer`); use those exact names when you spawn an agent or invoke a skill. The plugin provides the agents, skills and hooks (secret guard, panic scan, fmt check, which need `jq`). It does not install `scripts/factory-check.sh`, the path-scoped Rust and WASM rules or the `.env` deny rules; run the verification commands below directly (for Rust repos the three cargo gates are mandatory). `open-factory:land-pr` and `open-factory:address-review` also need `scripts/pr-guard-paths.sh` committed on the default branch (the gate runs the base branch's copy and the plugin does not install it): copy it in from the kit repo, or they stop at the protected-path gate every time.

"""
PLUGIN_CONTRACT_DESC = (
    "Open Factory engineering contract: when to stop and ask, the plan-implement-audit workflow, the verification commands and delivery rules. "
    "Load it at the start of any engineering task in a repository (feature, bug fix, refactor, review or release), before planning or editing."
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
    text = text.replace("root instruction file (`AGENTS.md`)", "root instruction file (`CLAUDE.md`)")
    text = text.replace('contents/AGENTS.md?', 'contents/CLAUDE.md?')
    text = text.replace("root `AGENTS.md` or `CLAUDE.md`", "root `CLAUDE.md`")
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
        try:
            build(tmp)
        except FrontmatterError as e:
            print(f"error: {e}", file=sys.stderr); return 1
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
