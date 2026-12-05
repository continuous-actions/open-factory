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
# unattended-run settings fragment: valid JSON, sandboxed, and it must not loosen the kit's permissions
frag_path = root/"docs/examples/unattended-settings.json"
try:
    frag = json.loads(frag_path.read_text())
except Exception as e:
    frag = None; errs.append(f"{frag_path.name}: not valid JSON ({e})")
if frag is not None:
    sb = frag.get("sandbox", {})
    for k, want in (("enabled", True), ("failIfUnavailable", True), ("allowUnsandboxedCommands", False), ("autoAllowBashIfSandboxed", False)):
        if sb.get(k) is not want: errs.append(f"{frag_path.name}: sandbox.{k} must be {str(want).lower()}")
    if not sb.get("network", {}).get("allowedDomains"): errs.append(f"{frag_path.name}: needs a sandbox.network.allowedDomains allowlist")
    if sb.get("network", {}).get("strictAllowlist") is not True: errs.append(f"{frag_path.name}: sandbox.network.strictAllowlist must be true")
    perms = frag.get("permissions", {})
    for k in ("allow", "ask"):
        if perms.get(k): errs.append(f"{frag_path.name}: must not add permissions.{k}")
    if perms.get("defaultMode") or frag.get("hooks") or frag.get("disableAllHooks"):
        errs.append(f"{frag_path.name}: must not set defaultMode, hooks or disableAllHooks")
    if "deny" in perms:
        missing = set(settings.get("permissions", {}).get("deny", [])) - set(perms["deny"])
        if missing: errs.append(f"{frag_path.name}: permissions.deny drops {sorted(missing)[:3]}")
n = len((root/"CLAUDE.md").read_text().splitlines())
if n > 150: errs.append(f"CLAUDE.md is {n} lines; keep it short (<=150)")
print("\n".join(errs) or "kit structure OK"); sys.exit(1 if errs else 0)
