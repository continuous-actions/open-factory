#!/usr/bin/env bash
# shellcheck disable=SC2015  # ok/bad always return 0, so A && ok || bad is a safe if/else here
# Smoke test: install the kit for every tool, then ask each real CLI what it loaded.
# No logins or API keys are used; every check is an offline inspection command.
# Usage: tests/smoke/run.sh   (STRICT=1 makes a missing CLI a failure instead of a skip)
set -uo pipefail
kit="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
w="$(mktemp -d)"; home="$(mktemp -d)"
trap 'rm -rf "$w" "$home"' EXIT
export HOME="$home" GEMINI_API_KEY=offline-placeholder
fail=0
ok()   { echo "ok   $*"; }
bad()  { echo "FAIL $*"; fail=1; }
skip() { if [ "${STRICT:-0}" = 1 ]; then bad "$1 not installed"; else echo "skip $1 not installed"; fi; }

git init -q "$w"
bash "$kit/install.sh" --tool all "$w" >/dev/null || { echo "install failed"; exit 1; }
cd "$w" || exit 1
roles=$(find "$kit/agents-src" -name '*.md' | wc -l)
skills=$(find "$kit/.agents/skills" -name SKILL.md | wc -l)

# Codex: prompt assembly must contain AGENTS.md and every skill; agent files must parse.
if command -v codex >/dev/null; then
  out=$(codex debug prompt-input 2>&1)
  grep -q 'Open Factory: autonomous engineering team lead' <<<"$out" && ok "codex loads AGENTS.md" || bad "codex does not load AGENTS.md"
  # Skills marked disable-model-invocation in SKILL.md must be absent from Codex's prompt (its agents/openai.yaml policy);
  # every other skill must be listed.
  for s in "$kit"/.agents/skills/*/; do
    name=$(basename "$s")
    if grep -q '^disable-model-invocation: true' "$s/SKILL.md"; then
      grep -q -F -- "- $name:" <<<"$out" && bad "codex lists manual-only skill $name" || ok "codex omits manual-only skill $name"
    else
      grep -q -F -- "- $name:" <<<"$out" && ok "codex lists skill $name" || { bad "codex does not list skill $name"; }
    fi
  done
else skip codex; fi
python3 -I - "$w/.codex/agents" "$roles" <<'P' && ok "codex agent files valid" || bad "codex agent files invalid"
import sys, tomllib, pathlib
d, want = pathlib.Path(sys.argv[1]), int(sys.argv[2])
fs = sorted(d.glob("*.toml")); assert len(fs) == want, f"{len(fs)} agents, want {want}"
for f in fs:
    t = tomllib.loads(f.read_text())
    assert t["name"] == f.stem and t["description"] and t["developer_instructions"].strip(), f
    assert set(t) <= {"name","description","model_reasoning_effort","developer_instructions"}, (f, set(t))
P

# Gemini CLI: its own skill discovery and its own agent loader.
if command -v gemini >/dev/null; then
  mkdir -p "$home/.gemini"; printf '{"%s":"TRUST_FOLDER"}' "$w" > "$home/.gemini/trustedFolders.json"
  out=$(gemini skills list 2>&1)
  n=$(for s in "$kit"/.agents/skills/*/; do grep -c -E "^$(basename "$s") \\[Enabled\\]" <<<"$out"; done | awk "{s+=\$1} END{print s}")
  [ "$n" -eq "$skills" ] && ok "gemini discovers $skills skills" || { bad "gemini discovers $n of $skills skills"; echo "$out"; }
  bundle="$(dirname "$(readlink -f "$(command -v gemini)")")/../bundle"
  [ -d "$bundle" ] || bundle="$(npm root -g)/@google/gemini-cli/bundle"
  export GEMINI_BUNDLE="$bundle"
  res=$(node "$kit/tests/smoke/gemini-agents.mjs" "$bundle" "$w/.gemini/agents" 2>&1 | tail -1)
  echo "$res" | python3 -I -c "import sys,json; d=json.loads(sys.stdin.read()); sys.exit(1 if d['errors'] or len(d['agents'])!=$roles else 0)" \
    && ok "gemini loads $roles agents" || bad "gemini agent load: $res"
  grep -q '^@AGENTS.md' GEMINI.md && ok "GEMINI.md imports AGENTS.md" || bad "GEMINI.md import"
else skip gemini; fi

# Claude Code: plugin validator covers manifest, skills, agents and hooks.
if command -v claude >/dev/null; then
  claude plugin validate "$kit" >/dev/null 2>&1 && ok "claude plugin validate" || { bad "claude plugin validate"; claude plugin validate "$kit" 2>&1 | tail -15; }
  # The generated plugin bundle must pass with warnings as errors (the repo root cannot: CLAUDE.md there is a known warning).
  if [ -d "$kit/dist/plugin" ]; then
    claude plugin validate --strict "$kit/dist/plugin" >/dev/null 2>&1 && ok "claude plugin validate --strict dist/plugin" || { bad "claude plugin validate --strict dist/plugin"; claude plugin validate --strict "$kit/dist/plugin" 2>&1 | tail -15; }
  fi
else skip claude; fi

# Cursor and Copilot have no offline CLI: check files against the documented schemas.
python3 -I - "$w" "$roles" "$kit" <<'P' && ok "cursor and copilot files match documented schema" || bad "cursor/copilot schema"
import sys, re, pathlib
w, want, kit = pathlib.Path(sys.argv[1]), int(sys.argv[2]), pathlib.Path(sys.argv[3])
def fm(p):
    m = re.match(r"---\n(.*?)\n---\n", p.read_text(), re.S); assert m, p
    return dict(l.split(": ", 1) for l in m.group(1).splitlines() if ": " in l)
ca = sorted((w/".cursor/agents").glob("*.md")); assert len(ca) == want
for f in ca:
    m = fm(f); assert m["name"] == f.stem and m["description"] and set(m) <= {"name","description","model","readonly","is_background"}, f
ga = sorted((w/".github/agents").glob("*.agent.md")); assert len(ga) == want
for f in ga:
    m = fm(f); assert m["description"] and set(m) <= {"name","description","target","tools","model","disable-model-invocation","user-invocable"}, f
# read-only roles must carry limits in every adapter that supports them
ro = [f.stem for f in sorted((w/".gemini/agents").glob("*.md")) if "access: read-only" in (kit/"agents-src"/f.name).read_text()]
assert len(ro) >= 3, ro
for r in ro:
    assert "readonly: true" in (w/f".cursor/agents/{r}.md").read_text(), r
    assert "Stay read-only" in (w/f".codex/agents/{r}.toml").read_text(), r
    for tf in (w/f".gemini/agents/{r}.md", w/f".github/agents/{r}.agent.md"):
        t = tf.read_text()
        tl = t.split("tools:", 1)[1].split("\n---")[0] if "tools:" in t else None
        assert tl is not None and not re.search(r"run_shell_command|execute|edit|write", tl.split("max_turns")[0]), tf
for f in (w/".cursor/rules").glob("*.mdc"):
    m = fm(f); assert {"description","globs","alwaysApply"} <= set(m), f
for f in (w/".github/instructions").glob("*.instructions.md"):
    assert "applyTo" in fm(f), f
P

# Hook configs: event and tool names come from each tool's own schema (Codex: JSON schemas in its binary;
# Gemini: constants in its bundle). Here we execute the installed hook commands with payloads of that shape.
# Cursor and Copilot payload shapes are docs only. A guard must deny .env access and allow a normal file.
python3 -I - "$w" <<'P' && ok "installed hook commands run and block .env" || bad "hook command smoke"
import json, os, subprocess, sys, pathlib
w = pathlib.Path(sys.argv[1])
def run(cmd, payload, env_extra=None):
    env = {k: v for k, v in os.environ.items() if k not in ("CLAUDE_PROJECT_DIR", "GEMINI_PROJECT_DIR")}
    env.update(env_extra or {})
    r = subprocess.run(["bash", "-c", cmd], input=json.dumps(payload), capture_output=True, text=True, cwd=w, env=env, timeout=60)
    return r.returncode, r.stdout + r.stderr
def first(cfg, event):
    h = cfg["hooks"][event][0]
    h = h["hooks"][0] if "hooks" in h else h
    return h.get("command") or h["bash"]
secret, ok_file = str(w/".env"), str(w/"src.rs")
codex = json.loads((w/".codex/hooks.json").read_text())
gem = json.loads((w/".gemini/settings.json").read_text())
cur = json.loads((w/".cursor/hooks.json").read_text())
cop = json.loads((w/".github/hooks/open-factory.json").read_text())
base = {"cwd": str(w), "session_id": "s"}
cases = [
  ("codex", first(codex, "PreToolUse"), {**base, "hook_event_name": "PreToolUse", "tool_name": "Write", "tool_input": {"file_path": secret, "content": "x"}}, {}),
  ("gemini", first(gem, "BeforeTool"), {**base, "hook_event_name": "BeforeTool", "tool_name": "read_file", "tool_input": {"file_path": secret}}, {"GEMINI_PROJECT_DIR": str(w)}),
  ("cursor", first(cur, "preToolUse"), {**base, "hook_event_name": "preToolUse", "tool_name": "Read", "tool_input": {"file_path": secret}}, {}),
  ("copilot", first(cop, "preToolUse"), {**base, "toolName": "edit", "toolArgs": json.dumps({"path": secret, "new_str": "x"})}, {}),
]
for name, cmd, payload, env in cases:
    rc, out = run(cmd, payload, env)
    assert rc == 2, (name, "did not block .env", rc, out)
    ok_payload = json.loads(json.dumps(payload).replace(secret, ok_file))
    rc, out = run(cmd, ok_payload, env)
    assert rc == 0, (name, "blocked a normal file", rc, out)
# Every configured hook command (all events, all entries) must run cleanly on a harmless payload,
# so a typo in any command string or a missing script fails here.
def entries(cfg):
    for event, lst in cfg["hooks"].items():
        for e in lst:
            for h in (e.get("hooks") or [e]):
                yield event, h.get("command") or h["bash"]
envs = {"gemini": {"GEMINI_PROJECT_DIR": str(w)}}
n = 0
for tool, cfg in (("codex", codex), ("gemini", gem), ("cursor", cur), ("copilot", cop)):
    for event, cmd in entries(cfg):
        payload = {**base, "hook_event_name": event, "tool_name": "Write", "tool_input": {"file_path": ok_file, "content": "fn main() {}"},
                   "file_path": ok_file, "content": "x", "toolName": "edit", "toolArgs": json.dumps({"path": ok_file, "new_str": "x"}),
                   "stop_hook_active": False, "loop_count": 0}
        rc, out = run(cmd, payload, envs.get(tool))
        assert rc == 0, (tool, event, cmd, rc, out)
        n += 1
print(f"ran {n} hook commands")
# event names the tools actually define
gb = pathlib.Path(os.environ["GEMINI_BUNDLE"]) if os.environ.get("GEMINI_BUNDLE") else None
if gb and gb.is_dir():
    text = "".join(f.read_text(errors="ignore") for f in gb.glob("chunk-*.js"))
    for ev in gem["hooks"]:
        assert f'"{ev}"' in text, f"gemini has no hook event {ev}"
P
exit $fail
