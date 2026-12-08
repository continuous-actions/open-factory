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
need(set(jobs) == {"allowlist", "agent", "codex", "publish"}, "jobs must be exactly allowlist, agent, codex and publish")
L, a, cx, p = jobs.get("allowlist", {}), jobs.get("agent", {}), jobs.get("codex", {}), jobs.get("publish", {})
WRITE = re.compile(r"write")
def conds(j):
    return " ".join(str(j.get("if", "")).split())
for name, j in (("allowlist", L), ("agent", a), ("codex", cx)):
    for s in ("github.event.label.name == 'factory'", "!github.event.issue.pull_request", "github.event.sender.type == 'User'"):
        need(s in conds(j), f"{name} if missing {s}")
need(a.get("permissions") == {"contents": "read", "issues": "read", "pull-requests": "read"}, "agent token must be read-only")
# allowlist: trusted, read-only, no agent action, builds the list from a base checkout with factory-stack.sh --list
need(L.get("permissions") == {"contents": "read"}, "allowlist token must be contents: read only")
need(not any("uses" in s for s in L.get("steps", [])), "allowlist job must not run any action (no agent)")
lrun = "\n".join(str(s.get("run", "")) for s in L.get("steps", []))
need("collaborators/${SENDER}/permission" in lrun, "allowlist job must check the labeler's write access")
need('"${REF}"' in lrun and "checkout -q --detach FETCH_HEAD" in lrun and "github.event.repository.default_branch" in str(L), "allowlist must check out the default branch")
need("bash scripts/factory-stack.sh --list --no-rust" in lrun and "env -i" in lrun, "allow list must come from factory-stack.sh --list run in the base checkout with a minimal env")
need(lrun.index("checkout -q --detach FETCH_HEAD") < lrun.index("factory-stack.sh --list") if "factory-stack.sh --list" in lrun and "checkout -q --detach FETCH_HEAD" in lrun else False, "stack list must run after the base checkout")
need(re.search(r'\[ -f Cargo\.toml \]', lrun) is not None, "cargo entries only when Cargo.toml exists at base")
entries = re.findall(r'add "([^"]*)"', lrun)
EXACT = {"cargo fmt --all -- --check", "cargo clippy --workspace --all-targets -- -D warnings", "cargo test --workspace",
         "cargo check --workspace", "$pm run $s", "ruff check .", "mypy .", "pytest", "gofmt -l .", "go vet ./...",
         "go test ./...", "mvn -q verify", "./gradlew check", "gradle check"}  # same table as scripts/factory-run.sh
need(len(entries) >= 10, "allowlist table looks truncated")
need(set(entries) <= EXACT, f"allowlist entries outside the fixed table: {sorted(set(entries) - EXACT)}")
for e in entries:
    need("*" not in e and not re.search(r"[;&|`<>]", e), f"stack entry must be an exact command, got {e!r}")
need(not re.search(r'add "\$cmd"|add "\$\{cmd', lrun), "the listed command text must never be copied into the list")
need(re.search(r"issue\.(title|body)", str(L)) is None, "allowlist must not read issue text")
need((L.get("outputs") or {}).get("tools", "").strip() == "${{ steps.list.outputs.tools }}", "allowlist must export tools from its own step")
need(a.get("needs") == "allowlist" and cx.get("needs") == "allowlist", "agent jobs must need allowlist")
# codex: opt-in, read-only token, pinned official action, narrow sandbox, sudo dropped
need("vars.OPEN_FACTORY_AGENT == 'codex'" in conds(cx), "codex job must be opt-in via vars.OPEN_FACTORY_AGENT == 'codex'")
need("vars.OPEN_FACTORY_AGENT != 'codex'" in conds(a), "claude job must step aside when codex is chosen")
need(cx.get("permissions") == {"contents": "read"}, "codex token must be contents: read only")
cxs = [s for s in cx.get("steps", []) if str(s.get("uses", "")).startswith("openai/codex-action")]
need(len(cxs) == 1, "exactly one openai/codex-action step")
cw = cxs[0].get("with", {}) if cxs else {}
need(re.fullmatch(r"openai/codex-action@[0-9a-f]{40}", str(cxs[0].get("uses", "")) if cxs else "") is not None, "codex-action must be pinned by full commit SHA")
need(cw.get("sandbox") in ("workspace-write", "read-only"), "codex sandbox must be workspace-write or narrower")
need(cw.get("safety-strategy") in ("drop-sudo", "unprivileged-user", "read-only"), "codex must not run with safety-strategy unsafe")
need(cw.get("openai-api-key") == "${{ secrets.OPENAI_API_KEY }}", "codex key must come from the OPENAI_API_KEY secret")
need(re.fullmatch(r"\d+\.\d+\.\d+", str(cw.get("codex-version", ""))) is not None, "codex-version must be pinned")
need(not re.search(r"danger|unsafe|bypass", str(cw)), "no codex bypass settings")
need("codex-args" not in cw, "no extra codex args")
need(not re.search(r"event\.issue\.(title|body)", str(cw)), "issue text must not reach the codex prompt inline")
need("id-token" not in raw, "no id-token permission")
need(isinstance(a.get("timeout-minutes"), int), "agent needs timeout-minutes")
cc = w.get("concurrency") or {}
need("github.event.issue.number" in str(cc.get("group", "")) and cc.get("cancel-in-progress") is False, "workflow needs a per-issue concurrency group with cancel-in-progress: false")
need(not any("concurrency" in j for j in jobs.values()), "no job-level concurrency (it would deadlock on the workflow group)")
for name, j in jobs.items():
    for st in j.get("steps", []):
        if "uses" in st:
            need(re.fullmatch(r"[\w.-]+/[\w.-]+@[0-9a-f]{40}", str(st["uses"])) is not None, f"{name}: action {st['uses']} must be pinned by full commit SHA")
GIT = re.compile(r"(?:^|[\s;(|&`$])git\s")
for name, j, agent_prefix in (("agent", a, "anthropics/claude-code-action"), ("codex", cx, "openai/codex-action")):
    steps = j.get("steps", [])
    idx = [i for i, st in enumerate(steps) if str(st.get("uses", "")).startswith(agent_prefix)]
    after = steps[idx[0] + 1:] if idx else []
    post = "\n".join(str(st.get("run", "")) for st in after)
    need("find . -mindepth 2 -name .git" in post, f"{name}: must fail on a nested .git before running git")
    need(post.count("gs() { git -c core.fsmonitor=false -c core.hooksPath=/dev/null") >= 1, f"{name}: post-agent git must use the hardened wrapper")
    for line in post.splitlines():
        code = re.sub(r'echo "[^"]*"', 'echo', line.split(" # ")[0]) if not line.strip().startswith("#") else ""
        if GIT.search(code):
            need(line.strip().startswith("gs() { git -c core.fsmonitor=false -c core.hooksPath=/dev/null"), f"{name}: plain git after the agent: {line.strip()}")
    if "find . -mindepth 2" in post and "gs " in post:
        need(post.index("find . -mindepth 2") < post.index("gs ", post.index("print -quit")), f"{name}: nested-repo check must run before git")
    need("status" not in post or "--ignore-submodules=all" in post, f"{name}: status must ignore submodules")
    ups = [st for st in after if str(st.get("uses", "")).startswith("actions/upload-artifact")]
    need(len(ups) == 1, f"{name}: exactly one upload after the agent")
    uw = ups[0].get("with", {}) if ups else {}
    need(uw.get("path") == "${{ runner.temp }}/factory-upload/" and uw.get("retention-days") == 1, f"{name}: upload only the fresh dir under runner.temp, retention-days: 1")
    need('mkdir "$out"' in post and 'rm -rf "$out"' in post, f"{name}: the upload dir must be created fresh after the agent")
    need('[ ! -L "$src" ]' in post and "cp -P" in post and '[ -L "$out/$f" ]' in post and "65536" in post, f"{name}: outputs must be regular, non-symlink, size-capped files")
    need("factory-out/result.bundle" not in post, f"{name}: the bundle must be written outside the checkout")
need(any("GIT_DIR" in (st.get("env") or {}) and "runner.temp" in str((st.get("env") or {}).get("GIT_DIR")) for st in cx.get("steps", [])), "codex post-agent git must use the .git snapshot from before Codex ran")
need("git-config" in str(a.get("steps", [])), "claude job must restore .git/config from before the agent ran")
need(p.get("needs") == ["allowlist", "agent", "codex"], "publish must need allowlist, agent and codex")
for name, j in jobs.items():
    if name != "publish":
        need(not any(WRITE.search(str(v)) for v in (j.get("permissions") or {}).values()), f"{name} job must have no write permission")
claude = [s for s in a.get("steps", []) if str(s.get("uses", "")).startswith("anthropics/claude-code-action")]
need(len(claude) == 1, "exactly one claude-code-action step")
args = claude[0]["with"]["claude_args"] if claude else ""
need("--max-turns" in args and "--max-budget-usd" in args, "turn and budget caps required")
need(not re.search(r"dangerously|bypassPermissions|--permission-mode", args), "no permission bypass flags")
m = re.search(r'--allowedTools "([^"]*)"', args)
lst = m.group(1) if m else ""
need("${{ needs.allowlist.outputs.tools }}" in lst, "stack commands must come from the allowlist job output")
need(not re.search(r"\$\{\{(?!\s*needs\.allowlist\.outputs\.tools\s*\}\})", lst), "allowedTools may only interpolate needs.allowlist.outputs.tools")
lst = lst.replace("${{ needs.allowlist.outputs.tools }}", "")
need("cargo" not in lst, "cargo entries must come from the base allow list, not be hard-coded")
tools = re.findall(r"Bash\([^)]*\)|[A-Za-z]+", lst)
need(bool(tools), "allowedTools required")
for t in tools:
    if t.startswith("Bash("):
        need(not re.match(r"Bash\((git push|gh |curl|wget|sudo|bash -c|sh |env|printenv)", t), f"forbidden tool {t}")
        need(re.match(r"Bash\((bash scripts/factory-check\.sh \*|python3 -I scripts/factory-memory\.py (brief \*|check)|git (status|diff|log)\*|git (add|commit) \*)\)$", t), f"unexpected Bash rule {t}")
    else:
        need(t in {"Read", "Edit", "Write", "Glob", "Grep", "Skill", "Task"}, f"unexpected tool {t}")
need(not re.search(r"event\.issue\.(title|body)|comment\.body|toJSON\(github\.event", " ".join(str(s.get("with", "")) for s in a.get("steps", []) + cx.get("steps", []))), "issue text must not reach the agent's prompt inline")
need(p.get("permissions", {}).get("contents") == "write", "publish needs contents: write")
need(not any(str(s.get("uses", "")).startswith(("anthropics/", "openai/")) for s in p.get("steps", [])), "publish job must not run an agent")
runs = " ".join(str(s.get("run", "")) for j in jobs.values() for s in j.get("steps", []))
need(not re.search(r"\$\{\{\s*github\.event\.(issue|comment|sender|label)", runs), "no event text inline in run: (pass through env)")
need(p.get("permissions") == {"contents": "write", "pull-requests": "write", "issues": "write"}, "publish permissions must be exactly contents/pull-requests/issues write")
need("scripts/factory-publish.sh" in runs, "publish job must run scripts/factory-publish.sh")
need("git push" not in runs, "workflow must not push directly")
need(a.get("outputs", {}).get("base_sha") and L.get("outputs", {}).get("base_sha"), "agent and allowlist must export base_sha")
need("needs.allowlist.outputs.base_sha" in str(p), "publish must use the allowlist base_sha")
sp = open("scripts/factory-publish.sh").read() if len(sys.argv) < 3 else open(sys.argv[2]).read()
need('refs/heads/factory/issue-${N}"' in sp and "git -c" in sp and "+refs" not in sp, "publish pushes exactly refs/heads/factory/issue-N")
need("--no-renames" in sp and "-z" in sp and "protected paths" in sp, "publish must keep the rename-safe protected-path guard")
need("pr create --draft" in sp, "PRs must be drafts")
need(not re.search(r"pr merge|--force|--no-verify", raw + sp), "no merge or force")
need("is-ancestor" in sp and "fsckObjects" in sp, "publish must verify the bundle")
need("160000" in sp, "publish must refuse gitlinks (mode 160000)")
for e in errs: print("FAIL", e)
sys.exit(1 if errs else 0)
