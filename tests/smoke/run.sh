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
  grep -q 'Open Factory: autonomous Rust software factory' <<<"$out" && ok "codex loads AGENTS.md" || bad "codex does not load AGENTS.md"
  # skills with agents/openai.yaml (allow_implicit_invocation: false) are deliberately kept out of Codex's prompt
  want=0; n=0
  for s in "$kit"/.agents/skills/*/; do
    [ -f "$s/agents/openai.yaml" ] && continue
    want=$((want+1)); n=$((n + $(grep -c -F -- "- $(basename "$s"):" <<<"$out")))
  done
  [ "$n" -eq "$want" ] && ok "codex lists $want implicit skills" || bad "codex lists $n of $want implicit skills"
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
  res=$(node "$kit/tests/smoke/gemini-agents.mjs" "$bundle" "$w/.gemini/agents" 2>&1 | tail -1)
  echo "$res" | python3 -I -c "import sys,json; d=json.loads(sys.stdin.read()); sys.exit(1 if d['errors'] or len(d['agents'])!=$roles else 0)" \
    && ok "gemini loads $roles agents" || bad "gemini agent load: $res"
  grep -q '^@AGENTS.md' GEMINI.md && ok "GEMINI.md imports AGENTS.md" || bad "GEMINI.md import"
else skip gemini; fi

# Claude Code: plugin validator covers manifest, skills, agents and hooks.
if command -v claude >/dev/null; then
  claude plugin validate "$kit" >/dev/null 2>&1 && ok "claude plugin validate" || { bad "claude plugin validate"; claude plugin validate "$kit" 2>&1 | tail -15; }
else skip claude; fi

# Cursor and Copilot have no offline CLI: check files against the documented schemas.
python3 -I - "$w" "$roles" <<'P' && ok "cursor and copilot files match documented schema" || bad "cursor/copilot schema"
import sys, re, pathlib
w, want = pathlib.Path(sys.argv[1]), int(sys.argv[2])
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
for r in ("pr-reviewer","adversarial-reviewer","architecture-researcher","dependency-scout"):
    assert "readonly: true" in (w/f".cursor/agents/{r}.md").read_text(), r
    assert "Stay read-only" in (w/f".codex/agents/{r}.toml").read_text(), r
    for tf in (w/f".gemini/agents/{r}.md", w/f".github/agents/{r}.agent.md"):
        t = tf.read_text()
        assert "tools:" in t and not re.search(r"run_shell_command|execute|edit|write", t.split("---")[1]), tf
for f in (w/".cursor/rules").glob("*.mdc"):
    m = fm(f); assert {"description","globs","alwaysApply"} <= set(m), f
for f in (w/".github/instructions").glob("*.instructions.md"):
    assert "applyTo" in fm(f), f
P
exit $fail
