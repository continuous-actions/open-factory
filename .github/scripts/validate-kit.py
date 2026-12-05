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
# agent-scoped hooks are wired in an agent's own frontmatter instead
agent_text = "".join(a.read_text() for a in root.glob(".claude/agents/*.md"))
for h in sorted(hooks - used):
    if h not in agent_text: errs.append(f"{h} is not wired in settings.json or an agent's frontmatter")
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
# Claude Code plugin: manifest, namespaced skills, contract skill, hooks
pj = json.loads((root/".claude-plugin/plugin.json").read_text())
mk = json.loads((root/".claude-plugin/marketplace.json").read_text())
entry = next((p for p in mk.get("plugins", []) if p.get("name") == pj.get("name")), None)
if not entry: errs.append("marketplace.json has no entry for the plugin name in plugin.json")
elif entry.get("version") != pj.get("version"): errs.append("marketplace.json version differs from plugin.json version")
for key in ("skills", "agents"):
    for ref in ([pj[key]] if isinstance(pj.get(key), str) else pj.get(key, [])):
        if not ref.startswith("./") or ".." in ref: errs.append(f"plugin.json {key}: {ref} must be a ./ path inside the plugin")
        elif not (root/ref).exists(): errs.append(f"plugin.json {key}: {ref} does not exist")
for ref in pj.get("agents", []):
    if ref.startswith("./.claude/agents/") and not (root/ref).is_file(): errs.append(f"plugin.json agent missing: {ref}")
    elif not ref.endswith(".md"): errs.append(f"plugin.json agent must be a .md file: {ref}")
plugin_skills = root/"dist/plugin/skills"
src_skills = sorted(p.parent.name for p in root.glob(".agents/skills/*/SKILL.md"))
if sorted(p.parent.name for p in plugin_skills.glob("*/SKILL.md")) != sorted(src_skills + ["contract"]):
    errs.append("dist/plugin/skills must hold every .agents skill plus contract (run: python3 -I adapters/generate.py)")
agent_names = [a.stem for a in root.glob(".claude/agents/*.md")]
skill_names = src_skills
ref_pat = re.compile(r"(?<![\w:./-])(" + "|".join(map(re.escape, agent_names + skill_names)) + r")(?![\w-])")
for s in sorted(plugin_skills.glob("*/SKILL.md")):
    # a plugin namespaces its skills and agents, so a bare name in a plugin skill would not resolve
    if s.parent.name != "contract" and "AGENTS.md" in s.read_text(): errs.append(f"{s.relative_to(root)}: plugin skill must not cite AGENTS.md (point at the contract skill)")
    fenced = False
    for line in s.read_text().splitlines():
        if line.lstrip().startswith("```"): fenced = not fenced; continue
        if not fenced and not line.startswith("name:") and ref_pat.search(line): errs.append(f"{s.relative_to(root)}: bare skill/agent name in: {line[:80]}")
contract = plugin_skills/"contract/SKILL.md"
if contract.is_file():
    d = fm(contract)
    if "disable-model-invocation" in contract.read_text().split("\n---\n", 1)[0]: errs.append("contract skill must stay model-invocable")
    if "Rust" not in d.get("description", "") or "engineering task" not in d.get("description", ""):
        errs.append("contract skill description must say to load it for engineering tasks in a Rust repo")
    body = contract.read_text()
    for line in (root/"AGENTS.md").read_text().splitlines():
        if line.startswith("## ") and line not in body: errs.append(f"contract skill is missing AGENTS.md section: {line}")
if (root/"hooks/hooks.json").is_file():
    for ev in json.loads((root/"hooks/hooks.json").read_text()).get("hooks", {}).values():
        for g in ev:
            for h in g["hooks"]:
                for ref in re.findall(r"\.claude/hooks/[\w.-]+\.sh", h["command"]):
                    if not (root/ref).is_file(): errs.append(f"hooks/hooks.json references missing {ref}")
                if "${CLAUDE_PLUGIN_ROOT}" not in h["command"]: errs.append("hooks/hooks.json commands must use ${CLAUDE_PLUGIN_ROOT}")
else: errs.append("hooks/hooks.json missing")
n = len((root/"CLAUDE.md").read_text().splitlines())
if n > 150: errs.append(f"CLAUDE.md is {n} lines; keep it short (<=150)")
print("\n".join(errs) or "kit structure OK"); sys.exit(1 if errs else 0)
