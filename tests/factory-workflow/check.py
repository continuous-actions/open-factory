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
need(re.search(r'if rf Cargo\.toml; then\n\s+add "cargo fmt', lrun) is not None and re.search(r'rf\(\) \{ \[ -f "\$1" \] && \[ ! -L "\$1" \]; \}', lrun) is not None, "cargo entries only when Cargo.toml exists at base")
# factory-allowlist.sh (default branch) output: every line passes the character check before it reaches the list
need("bash scripts/factory-allowlist.sh" in lrun and "rf scripts/factory-allowlist.sh" in lrun, "allowlist must use scripts/factory-allowlist.sh from the base checkout when present")
m_as = re.search(r"addscript\(\) \{\n(.*?)\n\s*\}", lrun, re.S)
need(m_as is not None and m_as.group(1).find("*[!A-Za-z0-9\\ .:/_-]*") >= 0 and m_as.group(1).find("*[!A-Za-z0-9\\ .:/_-]*") < m_as.group(1).find('tools="${tools}Bash($1),"'), "addscript must character-check a script line before adding it")
need("factory-allowlist.sh ${cargo:+" in lrun and "env -i" in lrun.split("bash scripts/factory-allowlist.sh")[0].rsplit("\n", 3)[-2], "factory-allowlist.sh must run with a minimal env")
entries = re.findall(r'add "([^"]*)"', lrun)
EXACT = {"cargo fmt --all -- --check", "cargo clippy --workspace --all-targets -- -D warnings", "cargo test --workspace",
         "cargo check --workspace", "$pm run $s", "ruff check .", "mypy .", "mypy", "pytest", "gofmt -l .", "go vet ./...",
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
    need(bool(after) and str(after[0].get("run", "")).startswith("set -u\n") and "\nPATH=/usr/local/bin:/usr/bin:/bin\n" in str(after[0].get("run", "")).split("gs()")[0], f"{name}: the first post-agent step must reset PATH before any tool runs (setup puts .venv/bin from the checkout on PATH)")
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
need("--literal-pathspecs reset -q --pathspec-from-file=\"$u\" --pathspec-file-nul" in "\n".join(str(st.get("run", "")) for st in cx.get("steps", [])), "codex: files the installs left must be unstaged after gs add -A")
cxr = "\n".join(str(st.get("run", "")) for st in cx.get("steps", []))
need('cp -R -- "$T/gitdir" "$g/git"' in cxr and 'export GIT_DIR="$g/git" GIT_WORK_TREE="$(pwd -P)"' in cxr and 'u="$T/setup-untracked.z"' in cxr, "codex post-agent git must use a copy of the root-owned .git snapshot from before Codex ran")
need('cp "$T/git-config" .git/config' in str(a.get("steps", [])), "claude job must restore .git/config from the root-owned snapshot")
ast = a.get("steps", [])
dr = [i for i, st in enumerate(ast) if str(st.get("name", "")) == "Drop sudo before the agent"]
ca = [i for i, st in enumerate(ast) if str(st.get("uses", "")).startswith("anthropics/claude-code-action")]
need(bool(dr) and bool(ca) and dr[0] == ca[0] - 1 and "if" not in ast[dr[0]], "claude: sudo must be dropped (always) right before the agent")
if dr:
    rd = str(ast[dr[0]].get("run", ""))
    for frag in ("!ALL", "/etc/sudoers.d/zz-open-factory-nosudo", "visudo -cqf", 'if sudo -n true 2> /dev/null; then echo "::error::sudo still works', "chmod 600 /var/run/docker.sock"):
        need(frag in rd, f"claude: the drop-sudo step lacks {frag!r}")
sb = [i for i, st in enumerate(ast) if str(st.get("name", "")) == "Prepare the command sandbox"]
need(bool(sb) and bool(dr) and sb[0] < dr[0], "claude: the command sandbox must be prepared before sudo is dropped")
if sb:
    rs = str(ast[sb[0]].get("run", ""))
    for frag in ("bubblewrap socat", "bwrap --ro-bind / /", "failIfUnavailable: true", "allowUnsandboxedCommands: false", "enabled: true",
                 "allowedDomains: $doms", "strictAllowlist: true", "autoAllowBashIfSandboxed: false", "disableAllHooks: true", 'OPEN_FACTORY_STOP_CHECKS: "none"', 'Edit(**/.claude/**)', "PATH=/usr/sbin:/usr/bin:/sbin:/bin", "/usr/bin/bwrap --ro-bind", 'mode: "deny"}, {name: "GITHUB_TOKEN"', '${MODE:-on}', 'exit 1; }', "grep -Eq '^(\\*\\.)?", 'name: "ANTHROPIC_API_KEY", mode: "deny"', ".git/config", ".git/hooks", ".github", "OPEN_FACTORY_EGRESS"):
        need(frag in rs or frag in str(ast[sb[0]].get("env", "")), f"claude: the sandbox step lacks {frag!r}")
    need("if" not in ast[sb[0]] and "continue-on-error" not in ast[sb[0]], "claude: the sandbox step must always run and must not continue on error")
    need("OPEN_FACTORY_SANDBOX" in str(ast[sb[0]].get("env", "")), "claude: the sandbox must be opt-out through OPEN_FACTORY_SANDBOX")
if ca:
    cw2 = ast[ca[0]]
    need("steps.sbx.outputs.settings" in str(cw2.get("with", {}).get("settings", "")), "claude: the action must get the sandbox settings inline (no editable settings file)")
    need("SUBPROCESS_ENV_SCRUB" in str(cw2.get("env", {})) and "'1'" in str(cw2.get("env", {})), "claude: subprocess credentials must be scrubbed")
if dr:
    need("PATH=/usr/sbin:/usr/bin:/sbin:/bin" in str(ast[dr[0]].get("run", "")), "claude: the drop-sudo step must use a fixed PATH")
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

# trusted dependency setup in both agent jobs: pinned toolchain actions and an install step, all before the agent, no secrets
SETUP = {"actions/setup-node", "actions/setup-python", "astral-sh/setup-uv", "actions/setup-go", "actions/setup-java"}
NOCACHE = {"actions/setup-node": ("package-manager-cache", False), "astral-sh/setup-uv": ("enable-cache", False),
           "actions/setup-go": ("cache", False), "actions/setup-java": ("cache-read-only", True)}
inst_runs = []; seal_runs = []; reap_runs = []
for name, j, agent_prefix in (("agent", a, "anthropics/claude-code-action"), ("codex", cx, "openai/codex-action")):
    steps = j.get("steps", [])
    ai = [i for i, st in enumerate(steps) if str(st.get("uses", "")).startswith(agent_prefix)]
    ai = ai[0] if ai else -1
    snap = [i for i, st in enumerate(steps) if str(st.get("name", "")).startswith("Snapshot") and "git" in str(st.get("name", ""))]
    seen = set()
    for i, st in enumerate(steps):
        u = str(st.get("uses", "")).split("@")[0]
        if u in SETUP:
            seen.add(u)
            cond = " ".join(str(st.get("if", "")).split())
            need("needs.allowlist.outputs." in cond and "vars.OPEN_FACTORY_SETUP != 'off'" in cond, f"{name}: {u} must run only for a detected stack and not when OPEN_FACTORY_SETUP is off")
            need(0 <= i < ai, f"{name}: {u} must run before the agent")
            need(not re.search(r"secrets\.|github\.token", str(st.get("with", ""))), f"{name}: {u} must get no secret")
            need(not re.search(r"\b(run|post)\b", str(st.get("with", {}).get("cache", ""))) and "cache-dependency-path" not in (st.get("with") or {}), f"{name}: {u} must not save caches")
            if u in NOCACHE:
                k, v = NOCACHE[u]
                need((st.get("with") or {}).get(k) is v, f"{name}: {u} must set {k}: {str(v).lower()} (no cache saved after the agent ran)")
            if u in ("actions/setup-node", "actions/setup-python"):
                need("cache" not in (st.get("with") or {}), f"{name}: {u} must not cache")
    need(seen == SETUP, f"{name}: missing setup actions {sorted(SETUP - seen)}")
    ins = [i for i, st in enumerate(steps) if str(st.get("name", "")).startswith("Install dependencies")]
    need(len(ins) == 1, f"{name}: exactly one install step")
    if ins:
        st = steps[ins[0]]
        need(0 <= ins[0] < ai, f"{name}: installs must run before the agent (Codex has no network)")
        need(bool(snap) and snap[0] < ins[0], f"{name}: the .git snapshot must be taken before any install runs")
        need(" ".join(str(st.get("if", "")).split()) == "vars.OPEN_FACTORY_SETUP != 'off'", f"{name}: install step must be skipped when OPEN_FACTORY_SETUP is off")
        env = st.get("env") or {}
        need(set(env) == {"PLAN", "MODE"} and env.get("PLAN") == "${{ needs.allowlist.outputs.setup }}" and env.get("MODE") == "${{ vars.OPEN_FACTORY_SETUP }}", f"{name}: install step env must be only PLAN and MODE (no secrets, no token)")
        r = str(st.get("run", ""))
        need(not re.search(r"\$\{\{", r), f"{name}: no expressions inline in the install script")
        for cmd in ("npm ci", "pnpm install --frozen-lockfile", "yarn install --immutable", "uv sync --frozen", "-r requirements.txt", "go mod download", "--ignore-scripts", "-u GITHUB_TOKEN"):
            need(cmd in r, f"{name}: install step lacks {cmd!r}")
        need("node_modules/" in r and ".git/info" in r and '"${RUNNER_TEMP}/gitdir/info"' in r and '>> "$x/exclude"' in r, f"{name}: installed dependencies must be excluded from the agent's commit (live .git and the Codex snapshot)")
        need(re.search(r"^\s*mode=\$\{MODE:-ignore-scripts\}$", r, re.M) is not None, f"{name}: OPEN_FACTORY_SETUP must default to ignore-scripts (auto is opt-in)")
        m_cl = re.search(r"^\s*nok=\(([^\n]*)\)$", r, re.M)
        need('clean() { env "${nok[@]}" "$@"; }' in r, f"{name}: clean() must run commands through env with the nok list")
        for v in ("GITHUB_TOKEN", "GH_TOKEN", "ACTIONS_RUNTIME_TOKEN", "ACTIONS_ID_TOKEN_REQUEST_TOKEN", "GITHUB_ENV", "GITHUB_PATH", "GITHUB_OUTPUT", "GITHUB_STATE"):
            need(m_cl is not None and f"-u {v} " in m_cl.group(1) + " ", f"{name}: the nok list must unset {v} for install commands")
        need(re.search(r'\(cd -- "\./\$dd" && exec env "\$\{nok\[@\]\}" OPEN_FACTORY_SETUP_RUN="\$mark" setsid -w timeout 600 "\$@"\) < /dev/null & sid=\$!\n\s*if wait "\$sid"; then', r) is not None
             and 'reap "$mark" "${k} in ${dd}" "$sid"' in r, f"{name}: installs must run under setsid with a marker, their session id recorded by this shell, and be reaped")
        need('pkill -KILL -s "$s0"' in r and 'pids="$(marked "$1")$(insess "$s0")"' in r and '$(insess "$s0" | tr -d' in r, f"{name}: reap must kill and re-check every process in the install's session, marked or not")
        need("--require-hashes" in r and "reqok" in r, f"{name}: requirements.txt must be installed only in hash-checking mode")
        # GITHUB_PATH: only Python environments under RUNNER_TEMP, never a path in the checkout
        gp = [l for l in r.splitlines() if "GITHUB_PATH" in l and ">>" in l]
        need(len(gp) == 1 and gp[0].strip() == 'if [ -d "$p" ]; then echo "$p" >> "$GITHUB_PATH"; fi', f"{name}: exactly one guarded GITHUB_PATH write")
        need(re.search(r'v="\$\{RUNNER_TEMP\}/factory-venv/\$\{vn\}"', r) is not None and ".venv/bin" not in r and "$PWD/" not in r.split("GITHUB_PATH")[0].split("for p in")[-1], f"{name}: environments on PATH must live under RUNNER_TEMP, not in the checkout")
        need('"${GITHUB_WORKSPACE:-$PWD}"/*' in r, f"{name}: a PATH entry inside the checkout must fail the step")
        need("UV_PROJECT_ENVIRONMENT=\"$v\"" in r, f"{name}: uv must sync into the environment under RUNNER_TEMP")
        need("setup-untracked.z" in r and "ls-files -z --others" in r, f"{name}: untracked files left by installs must be recorded")
        inst_runs.append(r)
    co = [i for i, st in enumerate(steps) if st.get("name") == "Checkout"]
    need(bool(co) and bool(snap) and snap[0] == co[0] + 1, f"{name}: the .git snapshot must be taken right after checkout")
    # no GITHUB_PATH write anywhere in the job except the guarded one in the install step
    for st in steps:
        if "Install dependencies" not in str(st.get("name", "")):
            need("GITHUB_PATH" not in str(st.get("run", "")), f"{name}: step {st.get('name')!r} must not write GITHUB_PATH")
    # every run: step after the agent uses an absolute shell, so a `bash` planted on PATH never runs
    for st in steps[ai + 1:] if ai >= 0 else []:
        if "run" in st:
            need(st.get("shell") == "/usr/bin/bash --noprofile --norc -p -e -o pipefail {0}", f"{name}: post-agent step {st.get('name')!r} must use shell: /usr/bin/bash --noprofile --norc -p -e -o pipefail {{0}} (-p: no BASH_ENV, no imported functions)")
            env = st.get("env") or {}
            for v in ("BASH_ENV", "ENV", "LD_PRELOAD", "LD_LIBRARY_PATH", "LD_AUDIT"):
                need(env.get(v) == "", f"{name}: post-agent step {st.get('name')!r} must set {v}: '' (defence in depth; precedence over GITHUB_ENV is UNVERIFIED)")
            r2 = str(st.get("run", ""))
            need(re.search(r'^for v in \$\(compgen -e\); do case "\$v" in PATH\|RUNNER_TEMP\|BASE_SHA\|N\) ;; \*\) unset "\$v" 2> /dev/null \|\| true;; esac; done$', r2, re.M) is not None
                 and r2.index("compgen -e") < min([r2.index(x) for x in ("gs()", "ps -u", "cp ") if x in r2] or [len(r2)]), f"{name}: post-agent step {st.get('name')!r} must drop exported variables before running tools")
            need("${RUNNER_TEMP}/git-config" not in r2 and "${RUNNER_TEMP}/gitdir\"" not in r2 and "${RUNNER_TEMP}/gitdir/" not in r2 and "${RUNNER_TEMP}/setup-untracked" not in r2, f"{name}: post-agent step {st.get('name')!r} must read snapshots from the root-owned directory")
            need("${BASE_SHA}" not in r2 or env.get("BASE_SHA") == "${{ steps.co.outputs.base_sha }}", f"{name}: BASE_SHA must come from the checkout step output, not GITHUB_ENV")
        elif "uses" in st:
            env = st.get("env") or {}
            need(all(env.get(v) == "" for v in ("LD_PRELOAD", "LD_LIBRARY_PATH", "LD_AUDIT")), f"{name}: post-agent action {st.get('uses')} must blank the loader variables")
    # trusted directory: created before the installs, snapshots sealed into it before the agent, process sweep after it
    TD = "/var/lib/open-factory"
    names = [str(st.get("name", "")) for st in steps]
    def at(prefix):
        k = [i for i, n in enumerate(names) if n.startswith(prefix)]
        return k[0] if k else -1
    cr, se, rp = at("Create the trusted directory"), at("Move the trusted snapshots"), at("Stop every process left running")
    ins_i = at("Install dependencies")
    need(0 <= cr < ins_i and "if" not in steps[cr], f"{name}: the trusted directory must be created (always) before the installs")
    if cr >= 0:
        rc = str(steps[cr].get("run", ""))
        need(f"T={TD}\n" in rc and 'sudo install -d -o root -g root -m 755 "$T"' in rc and 'ps -u "$(id -u)" -o pid=,lstart=' in rc and 'sudo tee "$T/procs.before"' in rc, f"{name}: the trusted directory must be root-owned and hold the process list from before the installs")
    need(ins_i < se < ai and "if" not in steps[se], f"{name}: the snapshots must be sealed (always) after the installs and before the agent")
    if se >= 0:
        rs = str(steps[se].get("run", ""))
        for frag in (f"T={TD}\n", "for s in git-config gitdir setup-untracked.z; do", 'sudo cp -R -- "$src" "$T/$s"; rm -rf -- "$src"', 'sudo chown -R root:root "$T"; sudo chmod -R u=rwX,go=rX "$T"',
                     'for w in "${TMPDIR:-/tmp}" /tmp "$RUNNER_TEMP" "$HOME"', '[ "$u" != 0 ]'):
            need(frag in rs, f"{name}: the seal step lacks {frag!r}")
        seal_runs.append(rs)
    need(rp == ai + 1 and steps[rp].get("id") == "reap" and str(steps[rp].get("if")) == "always()" if rp >= 0 else False, f"{name}: the first step after the agent must be the process sweep (id reap, if always())")
    if rp >= 0:
        rr = str(steps[rp].get("run", ""))
        for frag in ('b="$T/procs.before"', '"$(stat -c %u -- "$b")" != 0', 'grep -vxF -f "$b"', "kill -KILL $left", 'echo "::error::processes still running after the agent could not be killed: ${left}"; exit 1', 'if [ "$q" = "$$" ]'):
            need(frag in rr, f"{name}: the process sweep lacks {frag!r}")
        reap_runs.append(rr)
    for st in steps[rp + 1:] if rp >= 0 else []:
        need("steps.reap.outcome == 'success'" in str(st.get("if", "")) or "steps.collect.outcome == 'success'" in str(st.get("if", "")), f"{name}: step {st.get('name') or st.get('uses')!r} must run only after a successful process sweep")
    svc = (j.get("services") or {}).get("postgres") or {}
    need(svc.get("ports") == ["127.0.0.1:5432:5432"], f"{name}: postgres must listen on 127.0.0.1 only")
    img = str(svc.get("image", ""))
    need(re.fullmatch(r"\$\{\{ vars\.OPEN_FACTORY_POSTGRES == 'true' && 'postgres:[\w.-]+@sha256:[0-9a-f]{64}' \|\| '' \}\}", img) is not None, f"{name}: postgres service must be opt-in and pinned by digest")
    need(not re.search(r"secrets\.", str(j.get("services", ""))), f"{name}: services get no secrets")
need(len(inst_runs) == 2 and inst_runs[0] == inst_runs[1], "the install step must be identical in both agent jobs")
need(len(seal_runs) == 2 and seal_runs[0] == seal_runs[1], "the seal step must be identical in both agent jobs")
need(len(reap_runs) == 2 and reap_runs[0] == reap_runs[1], "the process sweep must be identical in both agent jobs")
for k in ("setup", "node", "python", "uv", "go", "java", "gradle", "go_version_file"):
    need((L.get("outputs") or {}).get(k, "").strip() == "${{ steps.list.outputs.%s }}" % k, f"allowlist must export {k}")
for e in errs: print("FAIL", e)
sys.exit(1 if errs else 0)
