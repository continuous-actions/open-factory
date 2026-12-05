import json, re, sys, pathlib
errs = []
def fm(path):
    t = path.read_text()
    m = re.match(r"---\n(.*?)\n---\n", t, re.S)
    if not m:
        errs.append(f"{path}: missing frontmatter"); return {}
    d = {}
    for line in m.group(1).splitlines():
        if ":" in line:
            k, v = line.split(":", 1); d[k.strip()] = v.strip()
    return d
root = pathlib.Path(__file__).resolve().parents[2]
settings = json.loads((root/".claude/settings.json").read_text())
for a in sorted(root.glob(".claude/agents/*.md")):
    d = fm(a)
    if d.get("name") != a.stem: errs.append(f"{a}: name must equal filename")
    if not d.get("description"): errs.append(f"{a}: missing description")
    if d.get("model") and d["model"] not in ("opus","sonnet","haiku","inherit") and not d["model"].startswith("claude-"):
        errs.append(f"{a}: unknown model {d['model']}")
    if re.search(r"read-only|independent|review|audit|research", a.stem + " " + d.get("description", ""), re.I):
        tools = d.get("tools", "")
        if not tools: errs.append(f"{a}: read-only agent must declare tools (omitting inherits Edit/Write)")
        elif re.search(r"\b(Edit|Write|MultiEdit|NotebookEdit)\b", tools): errs.append(f"{a}: read-only agent must not have write tools")
for s in sorted(root.glob(".agents/skills/*/SKILL.md")):
    d = fm(s)
    if d.get("name") != s.parent.name: errs.append(f"{s}: name must equal directory")
    if not d.get("description"): errs.append(f"{s}: missing description")
for r in sorted(root.glob(".claude/rules/*.md")):
    if not r.read_text().strip(): errs.append(f"{r}: empty")
cmds = [h["command"] for ev in settings.get("hooks", {}).values() for g in ev for h in g["hooks"]]
for c in cmds:
    for ref in re.findall(r"\.claude/hooks/[\w.-]+\.sh", c):
        if not (root/ref).is_file(): errs.append(f"settings.json references missing {ref}")
hooks = {str(p.relative_to(root)) for p in root.glob(".claude/hooks/*.sh")}
used = {ref for c in cmds for ref in re.findall(r"\.claude/hooks/[\w.-]+\.sh", c)}
for h in sorted(hooks - used): errs.append(f"{h} is not wired in settings.json")
if "Read(./.env)" not in settings.get("permissions", {}).get("deny", []): errs.append("settings.json must deny reading .env")
n = len((root/"CLAUDE.md").read_text().splitlines())
if n > 150: errs.append(f"CLAUDE.md is {n} lines; keep it short (<=150)")
print("\n".join(errs) or "kit structure OK"); sys.exit(1 if errs else 0)
