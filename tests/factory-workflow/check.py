"""Structural checks for .github/workflows/factory.yml. Usage: python3 -I check.py [workflow.yml]; exits 1 on any violation."""
import re, sys, yaml
path = sys.argv[1] if len(sys.argv) > 1 else ".github/workflows/factory.yml"
raw = open(path).read()
w = yaml.safe_load(raw)
errs = []
def need(c, m):
    if not c: errs.append(m)
on = w.get(True, w.get("on"))  # PyYAML parses bare `on` as True
need(on == {"issues": {"types": ["labeled"]}}, "trigger must be exactly issues: labeled")
need(w.get("permissions") == {"contents": "read"}, "top-level permissions must be exactly contents: read")
jobs = w["jobs"]
need(set(jobs) == {"agent", "publish"}, "jobs must be exactly agent and publish")
a, p = jobs["agent"], jobs["publish"]
cond = " ".join(str(a.get("if", "")).split())
for s in ("github.event.label.name == 'factory'", "!github.event.issue.pull_request", "github.event.sender.type == 'User'"):
    need(s in cond, f"agent if missing {s}")
need(a["permissions"] == {"contents": "read", "issues": "read", "pull-requests": "read"}, "agent token must be read-only")
need("id-token" not in raw, "no id-token permission")
need(isinstance(a.get("timeout-minutes"), int), "agent needs timeout-minutes")
need("concurrency" in a, "agent needs concurrency")
need(p.get("needs") == "agent", "publish must need agent")
claude = [s for s in a["steps"] if str(s.get("uses", "")).startswith("anthropics/claude-code-action")]
need(len(claude) == 1, "exactly one claude-code-action step")
args = claude[0]["with"]["claude_args"] if claude else ""
need("--max-turns" in args and "--max-budget-usd" in args, "turn and budget caps required")
need(not re.search(r"dangerously|bypassPermissions|--permission-mode", args), "no permission bypass flags")
m = re.search(r'--allowedTools "([^"]*)"', args)
tools = re.findall(r"Bash\([^)]*\)|[A-Za-z]+", m.group(1)) if m else []
need(bool(tools), "allowedTools required")
for t in tools:
    if t.startswith("Bash("):
        need(not re.match(r"Bash\((git push|gh |curl|wget|sudo|bash -c|sh |env|printenv)", t), f"forbidden tool {t}")
        need(re.match(r"Bash\((cargo (fmt|clippy|test|check|build) \*|bash scripts/factory-check\.sh \*|python3 -I scripts/factory-memory\.py (brief \*|check)|git (status|diff|log)\*|git (add|commit) \*)\)$", t), f"unexpected Bash rule {t}")
    else:
        need(t in {"Read", "Edit", "Write", "Glob", "Grep", "Skill", "Task"}, f"unexpected tool {t}")
need(not re.search(r"event\.issue\.(title|body)|comment\.body|toJSON\(github\.event", " ".join(str(s.get("with", "")) for s in a["steps"])), "issue text must not reach the agent's prompt inline")
need(p["permissions"].get("contents") == "write", "publish needs contents: write")
need(not any(str(s.get("uses", "")).startswith("anthropics/") for s in p["steps"]), "publish job must not run the agent")
runs = " ".join(str(s.get("run", "")) for j in jobs.values() for s in j["steps"])
need(not re.search(r"\$\{\{\s*github\.event\.(issue|comment|sender|label)", runs), "no event text inline in run: (pass through env)")
need(p["permissions"] == {"contents": "write", "pull-requests": "write", "issues": "write"}, "publish permissions must be exactly contents/pull-requests/issues write")
need("scripts/factory-publish.sh" in runs, "publish job must run scripts/factory-publish.sh")
need("git push" not in runs, "workflow must not push directly")
need(a["outputs"].get("base_sha"), "agent must export base_sha")
sp = open("scripts/factory-publish.sh").read() if len(sys.argv) < 3 else open(sys.argv[2]).read()
need('refs/heads/factory/issue-${N}"' in sp and "git -c" in sp and "+refs" not in sp, "publish pushes exactly refs/heads/factory/issue-N")
need("--no-renames" in sp and "-z" in sp and "protected paths" in sp, "publish must keep the rename-safe protected-path guard")
need("pr create --draft" in sp, "PRs must be drafts")
need(not re.search(r"pr merge|--force|--no-verify", raw + sp), "no merge or force")
need("is-ancestor" in sp and "fsckObjects" in sp, "publish must verify the bundle")
for e in errs: print("FAIL", e)
sys.exit(1 if errs else 0)
