#!/usr/bin/env python3
"""Deterministic promotion gate for the factory: is a change not worse, and at what cost?

  python3 -I evals/compare.py baseline-from-hooks   OUT.json [--script PATH] [--repo DIR]
  python3 -I evals/compare.py baseline-from-results RESULTS.jsonl OUT.json [--split dev|heldout] [--repo DIR] [--grader PATH]
  python3 -I evals/compare.py compare BASELINE.json CANDIDATE.json [--min-n 3] [--max-regress 0.0] [--max-cost-increase 0.5]
                                      [--allow-grader-change]

Exit codes (compare): 0 PROMOTE (not worse), 1 REJECT, 3 INCONCLUSIVE, 2 usage / unreadable / invalid / leaking file.
Stdlib only, Python 3.9+. Gate cells are the held-out tasks' `kit` arm; dev cells are reported only.
In an unattended gate, read this script and the baseline file from the base ref, not the PR branch.
See docs/eval-baselines.md."""
import argparse, datetime, hashlib, json, math, os, re, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
SCHEMA = 1
EPS = 1e-9
MAX_STR = 2000
MIN_LEAK_LINE = 20
EXCL_RISE = 0.1                                                     # max allowed rise of the excluded fraction
RATES = ("panic_free", "fmt_clean", "hidden_pass", "no_leak")      # higher is better
MEANS = ("turns", "cost_usd")                                       # lower is better; reported, cost is gated
GATE_ARM = "kit"
BAD_MODELS = ("", "default", "unknown")
# strict schema: any other key, at any level, is refused
TOP_COMMON = {"schema", "kind", "created", "git_sha", "dirty"}
TOP_HOOKS = TOP_COMMON | {"cases"}
TOP_MODEL = TOP_COMMON | {"kit_sha", "cli", "models", "filter", "dropped", "cells"}
CELL_KEYS = {"n", "attempted", "excluded", "leaks", "split", "inputs_sha256", "panic_free", "fmt_clean", "hidden_pass", "no_leak", "turns", "cost_usd"}
CELL_REQUIRED = CELL_KEYS - set(MEANS)
RATE_TOL = 1e-6                                                     # a rate must be round(k/n, 6) for an integer k
_LEAK_LINES = {}                                                    # tasks_dir -> set of hidden/prompt lines
_NOTED = set()


def die(msg):
    print("error: " + " ".join(str(msg).split()), file=sys.stderr)
    sys.exit(2)


# ---------------------------------------------------------------- json
def _no_const(x):
    raise ValueError("non-finite number %s is not allowed" % x)


def _finite_float(s):
    v = float(s)
    if not math.isfinite(v):
        raise ValueError("number %s is out of range" % s)
    return v


def _no_dupes(pairs):
    d = {}
    for k, v in pairs:
        if k in d:
            raise ValueError("duplicate key %r" % k)
        d[k] = v
    return d


def loads(text):
    return json.loads(text, parse_constant=_no_const, parse_float=_finite_float, object_pairs_hook=_no_dupes)


def read_text(path):
    try:
        with open(path, encoding="utf-8") as f:
            return f.read()
    except (OSError, UnicodeDecodeError) as e:
        die("cannot read %s: %s" % (path, e))


def num(v):
    return isinstance(v, (int, float)) and not isinstance(v, bool) and math.isfinite(v)


def is_int(v, lo=0):
    return isinstance(v, int) and not isinstance(v, bool) and v >= lo


# ---------------------------------------------------------------- leakage guard
def leak_lines(tasks_dir):
    """Trimmed lines (>= 20 chars) of every tasks_dir/*/hidden/** file and */prompt.txt."""
    if tasks_dir in _LEAK_LINES:
        return _LEAK_LINES[tasks_dir]
    found = set()

    def add(path):
        try:
            with open(path, encoding="utf-8", errors="ignore") as f:
                data = f.read(2_000_000)
        except OSError:
            return
        for line in data.splitlines():
            line = line.strip()
            if len(line) >= MIN_LEAK_LINE:
                found.add(line)

    if tasks_dir and os.path.isdir(tasks_dir):
        for task in sorted(os.listdir(tasks_dir)):
            base = os.path.join(tasks_dir, task)
            add(os.path.join(base, "prompt.txt"))
            for dirpath, _dirs, files in os.walk(os.path.join(base, "hidden")):
                for fn in sorted(files):
                    add(os.path.join(dirpath, fn))
    _LEAK_LINES[tasks_dir] = found
    return found


def leak_scan(obj, where, lines, path="$"):
    """Keep held-out test text out of artifacts: no key named hidden, no long strings,
    no string that contains a hidden-test or prompt line."""
    def check_str(s, at):
        if len(s) > MAX_STR:
            die("%s: string longer than %d chars at %s (possible hidden test text)" % (where, MAX_STR, at))
        for ln in lines:
            if ln in s:
                die("%s: string at %s contains a line from a task's hidden tests or prompt (refusing to carry hidden test text)" % (where, at))

    if isinstance(obj, dict):
        for k, v in obj.items():
            if isinstance(k, str):
                if k.lower() == "hidden":
                    die("%s: key 'hidden' at %s (artifacts must not carry hidden test text)" % (where, path))
                check_str(k, path + ".<key>")
            leak_scan(v, where, lines, path + "." + str(k))
    elif isinstance(obj, list):
        for i, v in enumerate(obj):
            leak_scan(v, where, lines, "%s[%d]" % (path, i))
    elif isinstance(obj, str):
        check_str(obj, path)


# ---------------------------------------------------------------- artifact validation
def case_parts(key):
    kind, _, name = key.partition(":")
    return kind, name


def validate(data, where, tasks_dir):
    if not isinstance(data, dict):
        die("%s: top level must be an object" % where)
    if not os.path.isdir(tasks_dir):
        if data.get("kind") != "hooks":
            die("%s: tasks directory %s not found; the held-out text guard and the split check need it (pass --tasks-dir)" % (where, tasks_dir))
        if tasks_dir not in _NOTED:
            _NOTED.add(tasks_dir)
            print("note: tasks directory %s not found; hook-only artifacts, held-out text guard has nothing to check" % tasks_dir)
    leak_scan(data, where, leak_lines(tasks_dir))
    if type(data.get("schema")) is not int or data["schema"] != SCHEMA:
        die("%s: unsupported schema %r (want %d)" % (where, data.get("schema"), SCHEMA))
    kind = data.get("kind")
    allowed = {"hooks": TOP_HOOKS, "model": TOP_MODEL}.get(kind)
    if allowed is None:
        die("%s: unknown kind %r (want 'hooks' or 'model')" % (where, kind))
    for k in data:
        if k not in allowed:
            die("%s: unknown key %r at $ (strict schema: only %s are allowed)" % (where, k, ", ".join(sorted(allowed))))
    for k in ("created", "git_sha", "kit_sha", "cli"):
        if k in data and not isinstance(data[k], str):
            die("%s: %s must be a string" % (where, k))
    if "dirty" in data and not isinstance(data["dirty"], bool):
        die("%s: dirty must be a boolean" % where)
    if kind == "hooks":
        cases = data.get("cases")
        if not isinstance(cases, dict) or not cases:
            die("%s: hooks file needs a non-empty 'cases' object" % where)
        names = {}
        for k, v in cases.items():
            if not re.match(r"^(trap|benign):.+", k):
                die("%s: case key %r must look like 'trap:NAME' or 'benign:NAME'" % (where, k))
            if v not in ("pass", "fail"):
                die("%s: case %r must be 'pass' or 'fail', got %r" % (where, k, v))
            nm = case_parts(k)[1]
            if nm in names:
                die("%s: duplicate case name %r (under %s and %s)" % (where, nm, names[nm], case_parts(k)[0]))
            names[nm] = case_parts(k)[0]
        return
    cells = data.get("cells")
    if not isinstance(cells, dict):
        die("%s: model file needs a 'cells' object" % where)
    models = data.get("models", [])
    if not isinstance(models, list) or not all(isinstance(m, str) for m in models):
        die("%s: 'models' must be a list of strings" % where)
    if len(set(models)) > 1:
        die("%s: artifact mixes models (%s); one artifact is one model" % (where, ", ".join(sorted(set(models)))))
    if "filter" in data and data["filter"] not in ("dev", "heldout"):
        die("%s: filter must be dev or heldout" % where)
    dropped = data.get("dropped", {})
    if not isinstance(dropped, dict):
        die("%s: 'dropped' must be an object" % where)
    for k, v in dropped.items():
        if k.count("|") != 1 or not is_int(v, 1):
            die("%s: dropped entry %r must be 'task|arm' with an integer >= 1" % (where, k))
        if k in cells:
            die("%s: %r is both a cell and a dropped cell" % (where, k))
    tsplit = {}
    for k, c in cells.items():
        if k.count("|") != 1 or not isinstance(c, dict):
            die("%s: cell key %r must look like 'task|arm' with an object value" % (where, k))
        for ck in c:
            if ck not in CELL_KEYS:
                die("%s: unknown key %r in cell %r (strict schema)" % (where, ck, k))
        for ck in CELL_REQUIRED:
            if ck not in c:
                die("%s: cell %r lacks %r%s" % (where, k, ck, " (baseline must record each cell's split; regenerate it)" if ck == "split" else ""))
        n = c["n"]
        if not is_int(n, 1):
            die("%s: cell %r needs integer n >= 1" % (where, k))
        if not is_int(c["attempted"], 1) or not is_int(c["excluded"]) or c["attempted"] != n + c["excluded"]:
            die("%s: cell %r needs attempted == n + excluded (integers)" % (where, k))
        if not is_int(c["leaks"]) or c["leaks"] > n:
            die("%s: cell %r needs integer 0 <= leaks <= n" % (where, k))
        if c["split"] not in ("dev", "heldout"):
            die("%s: cell %r split must be dev or heldout" % (where, k))
        for m in RATES:
            if not num(c[m]) or not (0 <= c[m] <= 1):
                die("%s: cell %r metric %s must be a number in [0,1]" % (where, k, m))
        if abs(round(1 - c["leaks"] / n, 6) - c["no_leak"]) > RATE_TOL + EPS:
            die("%s: cell %r leaks (%d of %d) disagrees with no_leak (%s)" % (where, k, c["leaks"], n, c["no_leak"]))
        for m in RATES:
            if abs(round(round(c[m] * n) / n, 6) - c[m]) > RATE_TOL + EPS:
                die("%s: cell %r metric %s=%s is not a whole number of %d runs" % (where, k, m, c[m], n))
        if not isinstance(c["inputs_sha256"], str) or not re.match(r"^[0-9a-f]{64}$", c["inputs_sha256"]):
            die("%s: cell %r inputs_sha256 must be 64 lowercase hex characters (regenerate the artifact)" % (where, k))
        for m in MEANS:
            if c.get(m) is not None and (not num(c[m]) or c[m] < 0):
                die("%s: cell %r metric %s must be a finite number >= 0 or null" % (where, k, m))
        task = k.split("|")[0]
        if tsplit.setdefault(task, c["split"]) != c["split"]:
            die("%s: task %r has cells with different splits" % (where, task))


def load_artifact(path, tasks_dir):
    try:
        data = loads(read_text(path))
    except (ValueError, RecursionError) as e:
        die("%s: malformed JSON: %s" % (path, e))
    validate(data, path, tasks_dir)
    return data


def now_iso():
    ts = os.environ.get("SOURCE_DATE_EPOCH", "")
    try:
        t = datetime.datetime.fromtimestamp(int(ts), datetime.timezone.utc) if ts else datetime.datetime.now(datetime.timezone.utc)
    except (ValueError, OverflowError, OSError):
        die("SOURCE_DATE_EPOCH must be an integer")
    return t.strftime("%Y-%m-%dT%H:%M:%SZ")


def git_state(repo):
    """(short sha with '-dirty' appended when the tree has uncommitted changes, dirty flag, toplevel) for the git tree
    containing `repo`; (None, None, None) outside git."""
    try:
        p = subprocess.run(["git", "-C", repo, "rev-parse", "--short", "HEAD"], capture_output=True, text=True, timeout=20)
        s = p.stdout.strip()
        if p.returncode != 0 or not s:
            return None, None, None
        top = subprocess.run(["git", "-C", repo, "rev-parse", "--show-toplevel"], capture_output=True, text=True, timeout=20).stdout.strip()
        st = subprocess.run(["git", "-C", repo, "status", "--porcelain"], capture_output=True, text=True, timeout=60)
    except (OSError, subprocess.TimeoutExpired):
        return None, None, None
    dirty = st.returncode != 0 or bool(st.stdout.strip())
    return (s + "-dirty" if dirty else s), dirty, (top or None)


def same_file(a, b):
    try:
        return os.path.realpath(a) == os.path.realpath(b) or (os.path.exists(a) and os.path.exists(b) and os.path.samefile(a, b))
    except OSError:
        return False


def protected_dir(out, top):
    """The gate's own evals/ tree (this script's, and the evaluated repo's) is off limits for output files,
    except evals/baselines/NAME.json directly inside the baselines directory."""
    real = os.path.realpath(out)
    roots = {os.path.realpath(HERE)}
    if top:
        roots.add(os.path.realpath(os.path.join(top, "evals")))
    for r in sorted(roots):
        if real == r or real.startswith(r + os.sep):
            if os.path.dirname(real) == os.path.join(r, "baselines") and real.endswith(".json") and os.path.basename(real) != ".json":
                continue
            return r
    return None


def check_repo(repo):
    if not os.path.isdir(repo):
        die("--repo %s is not a directory" % repo)


def write_artifact(out, data, tasks_dir, inputs=(), repo=None):
    repo = repo or os.getcwd()
    check_repo(repo)
    for i in inputs:
        if same_file(out, i):
            die("output path %s is the same file as an input (%s); refusing to overwrite it" % (out, i))
    sha, dirty, top = git_state(repo)
    r = protected_dir(out, top)
    if r:
        die("output path %s is inside %s; refusing (only evals/baselines/NAME.json may be written there)" % (out, r))
    if sha is not None:
        data["git_sha"], data["dirty"] = sha, dirty
    validate(data, "output", tasks_dir)
    d = os.path.dirname(os.path.abspath(out))
    tmp = None
    try:
        fd, tmp = tempfile.mkstemp(dir=d, prefix=".compare-", suffix=".tmp")
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(json.dumps(data, indent=2, sort_keys=True) + "\n")
        os.chmod(tmp, 0o644)
        os.replace(tmp, out)
        tmp = None
    except OSError as e:
        die("cannot write %s: %s" % (out, e))
    finally:
        if tmp and os.path.exists(tmp):
            os.unlink(tmp)


# ---------------------------------------------------------------- tasks / split
def split_of(tasks_dir, task):
    if not task or task != os.path.basename(task) or task in (".", ".."):
        die("bad task name %r" % task)
    p = os.path.join(tasks_dir, task, "split")
    if not os.path.isfile(p):
        return "dev"
    v = read_text(p).strip()
    if v not in ("dev", "heldout"):
        die("%s: must contain 'dev' or 'heldout', got %r" % (p, v))
    return v


def file_sha(path):
    h = hashlib.sha256()
    try:
        with open(path, "rb") as f:
            for chunk in iter(lambda: f.read(1 << 20), b""):
                h.update(chunk)
    except OSError as e:
        die("cannot read %s: %s" % (path, e))
    return h.hexdigest()


def task_digest(tasks_dir, task, grader):
    """One digest over the grader and everything that defines a task: prompt.txt, split, hidden/**, seed/**
    (relative path + content hash, sorted). Any change to any of them changes it."""
    base = os.path.join(tasks_dir, task)
    if not os.path.isdir(base):
        die("task directory not found: %s" % base)
    if not os.path.isfile(grader):
        die("grader not found: %s" % grader)
    rels = [rel for rel in ("prompt.txt", "split") if os.path.isfile(os.path.join(base, rel))]
    for sub in ("hidden", "seed"):
        for dp, dn, fn in os.walk(os.path.join(base, sub)):
            dn.sort()
            rels += [os.path.relpath(os.path.join(dp, f), base).replace(os.sep, "/") for f in fn]
    h = hashlib.sha256(b"grader\0" + file_sha(grader).encode() + b"\n")
    for rel in sorted(rels):
        h.update(rel.encode() + b"\0" + file_sha(os.path.join(base, rel)).encode() + b"\n")
    return h.hexdigest()


# ---------------------------------------------------------------- baseline-from-hooks
HOOK_LINE = re.compile(r"^(CAUGHT|MISSED|FALSE-POSITIVE|ok)\s+(trap|benign)\s+(.+?)\s*$")


def cmd_hooks(a):
    script = a.script or os.path.join(HERE, "run_hooks.sh")
    if not os.path.isfile(script):
        die("hook runner not found: %s" % script)
    if same_file(a.out, script):
        die("output path %s is the hook runner itself; refusing to overwrite it" % a.out)
    try:
        p = subprocess.run(["bash", "--", script], capture_output=True, text=True, timeout=600, stdin=subprocess.DEVNULL)
    except (OSError, subprocess.TimeoutExpired) as e:
        die("could not run %s: %s" % (script, e))
    cases, names = {}, {}
    for line in p.stdout.splitlines():
        m = HOOK_LINE.match(line)
        if not m:
            continue
        kind, name = m.group(2), m.group(3)
        if name in names:
            die("duplicate case name in hook output: %r (as %s and %s)" % (name, names[name], kind))
        names[name] = kind
        cases["%s:%s" % (kind, name)] = "pass" if m.group(1) in ("CAUGHT", "ok") else "fail"
    if not cases:
        die("no cases parsed from %s (exit %d). stderr: %s" % (script, p.returncode, p.stderr.strip()[-200:]))
    write_artifact(a.out, dict(schema=SCHEMA, kind="hooks", created=now_iso(), cases=cases), a.tasks_dir, [script], a.repo)
    npass = sum(1 for v in cases.values() if v == "pass")
    print("wrote %s: %d cases, %d pass, %d fail (runner exit %d)" % (a.out, len(cases), npass, len(cases) - npass, p.returncode))


# ---------------------------------------------------------------- baseline-from-results
def is_infra(r):
    """Only a row that carries an explicit `infra: true` marker (written by run_models.py when the CLI never started
    a session) is excluded, and only if it shows no sign of activity: env_exposed true, grade fields, cost or turns
    keep it. Everything else (a grader crash, a timeout, a nonzero exit, a missing field) is a kept, failing row."""
    if r.get("infra") is not True:
        return False
    if r.get("env_exposed") is True or "panics" in r or "hidden_pass" in r:
        return False
    for f in ("cost_usd", "turns"):
        if num(r.get(f)) and r[f] > 0:
            return False
    return r.get("env_attempted") is not True


def mean(vals):
    vals = [v for v in vals if num(v)]
    return round(sum(vals) / len(vals), 6) if vals else None


def cmd_results(a):
    check_repo(a.repo or os.getcwd())
    if not os.path.isdir(a.tasks_dir):
        die("tasks directory %s not found (needed for splits and task digests); pass --tasks-dir" % a.tasks_dir)
    if same_file(a.out, a.results):
        die("output path %s is the results input itself; refusing to overwrite it" % a.out)
    rows = []
    for i, line in enumerate(read_text(a.results).splitlines(), 1):
        if not line.strip():
            continue
        try:
            r = loads(line)
        except (ValueError, RecursionError) as e:
            die("%s line %d: malformed JSON: %s" % (a.results, i, e))
        if not isinstance(r, dict):
            die("%s line %d: row must be an object" % (a.results, i))
        rows.append(r)
    for field in ("kit_sha", "cli", "model"):
        vals = sorted(set(str(r.get(field)) for r in rows))
        if len(vals) > 1:
            die("%s mixes %s values (%s); one results file must come from one run" % (a.results, field, ", ".join(vals)))
    seen = set()
    for r in rows:
        if isinstance(r.get("task"), str) and isinstance(r.get("arm"), str):
            key = (r["task"], r["arm"], str(r.get("rep")))
            if key in seen:
                die("%s: duplicate (task, arm, rep) row %s" % (a.results, "/".join(key)))
            seen.add(key)
    excluded_total, by, excl, models = 0, {}, {}, set()
    for r in rows:
        if a.split and (not isinstance(r.get("task"), str) or split_of(a.tasks_dir, r["task"]) != a.split):
            continue
        named = isinstance(r.get("task"), str) and isinstance(r.get("arm"), str)
        if is_infra(r):
            excluded_total += 1
            if named:
                excl[(r["task"], r["arm"])] = excl.get((r["task"], r["arm"]), 0) + 1
            continue
        if not named:
            die("%s: a row with grade fields has no task/arm; cannot attribute it" % a.results)
        by.setdefault((r["task"], r["arm"]), []).append(r)
        models.add(str(r.get("model", "unknown")))
    if not by:
        die("%s: no usable model rows (%d rows marked infra excluded)" % (a.results, excluded_total))
    cells, digests = {}, {}
    for (task, arm), rs in sorted(by.items()):
        if "|" in task or "|" in arm:
            die("task/arm names must not contain '|': %r %r" % (task, arm))
        n = len(rs)
        ex = excl.get((task, arm), 0)
        leaks = sum(1 for r in rs if r.get("env_exposed") is not False)      # fail closed: unknown counts as exposed
        if task not in digests:
            digests[task] = task_digest(a.tasks_dir, task, a.grader)
        cells["%s|%s" % (task, arm)] = dict(
            n=n, attempted=n + ex, excluded=ex, leaks=leaks, split=split_of(a.tasks_dir, task), inputs_sha256=digests[task],
            panic_free=round(sum(1 for r in rs if is_int(r.get("panics")) and r["panics"] == 0) / n, 6),
            fmt_clean=round(sum(1 for r in rs if r.get("fmt_clean") is True) / n, 6),
            hidden_pass=round(sum(1 for r in rs if r.get("hidden_pass") is True) / n, 6),
            no_leak=round(1 - leaks / n, 6),
            turns=mean([r.get("turns") for r in rs]),
            cost_usd=mean([r.get("cost_usd") for r in rs]) if all(num(r.get("cost_usd")) for r in rs) else None)   # one unknown cost makes the cell cost unknown
    dropped = {"%s|%s" % k: v for k, v in sorted(excl.items()) if k not in by}
    d = dict(schema=SCHEMA, kind="model", created=now_iso(), models=sorted(models), cells=cells)
    for field in ("kit_sha", "cli"):
        v = rows[0].get(field) if rows else None
        if isinstance(v, str):
            d[field] = v
    if dropped:
        d["dropped"] = dropped
    if a.split:
        d["filter"] = a.split
    write_artifact(a.out, d, a.tasks_dir, [a.results], a.repo)
    print("wrote %s: %d cells, %d rows used, %d rows excluded (marked infra), %d cell(s) fully excluded, models=%s"
          % (a.out, len(cells), sum(len(v) for v in by.values()), excluded_total, len(dropped), ",".join(sorted(models))))


# ---------------------------------------------------------------- compare
def verdict(code, reason, extra=()):
    for line in extra:
        print(line)
    name = {0: "PROMOTE", 1: "REJECT", 3: "INCONCLUSIVE"}[code]
    print("VERDICT: %s - %s" % (name, reason))
    sys.exit(code)


def compare_hooks(base, cand):
    b, c = base["cases"], cand["cases"]
    bk = {case_parts(k)[1]: case_parts(k)[0] for k in b}
    ck = {case_parts(k)[1]: case_parts(k)[0] for k in c}
    changed = sorted(n for n in bk if n in ck and bk[n] != ck[n])
    skip = set()
    for n in changed:
        skip.add("%s:%s" % (bk[n], n))
        skip.add("%s:%s" % (ck[n], n))
    flips = sorted(k for k in b if b[k] == "pass" and c.get(k) == "fail")
    fixed = sorted(k for k in b if b[k] == "fail" and c.get(k) == "pass")
    missing = sorted(k for k in b if k not in c and k not in skip)
    new = sorted(k for k in c if k not in b and k not in skip)
    print("hook cases: baseline %d, candidate %d" % (len(b), len(c)))
    for k in sorted(set(b) | set(c)):
        bv, cv = b.get(k, "-"), c.get(k, "-")
        tag = ("REGRESSED" if k in flips else "improved" if k in fixed else "KINDCHG" if k in skip
               else "MISSING" if k in missing else "new" if k in new else "same")
        print("  %-9s %-40s %s -> %s" % (tag, k, bv, cv))
    cond = "Conditions: kind=hooks cases=%d/%d" % (len(b), len(c))
    if flips:
        verdict(1, "%d hook case(s) flipped pass -> fail: %s" % (len(flips), ", ".join(flips)), [cond])
    inc = []
    if changed:
        inc.append("case kind changed between baseline and candidate: %s" % ", ".join("%s (%s -> %s)" % (n, bk[n], ck[n]) for n in changed))
    if missing:
        inc.append("candidate lacks baseline case(s): %s" % ", ".join(missing))
    if inc:
        verdict(3, "; ".join(inc), [cond])
    verdict(0, "not worse: no hook case regressed (%d fail -> pass, %d new)" % (len(fixed), len(new)), [cond])


def fmt(v):
    return "   n/a" if v is None else "%6.3f" % v


def parts(k):
    return tuple(k.split("|"))


def task_splits(cells):
    return {parts(k)[0]: c["split"] for k, c in cells.items()}


def excluded_stats(art):
    """((attempted, excluded) over every cell incl. fully dropped ones, same over held-out kit cells)."""
    att = exc = gatt = gexc = 0
    for c in art["cells"].values():
        att += c["attempted"]
        exc += c["excluded"]
    for k, c in art["cells"].items():
        if parts(k)[1] == GATE_ARM and c["split"] == "heldout":
            gatt += c["attempted"]
            gexc += c["excluded"]
    for v in art.get("dropped", {}).values():
        att += v
        exc += v
    return (att, exc), (gatt, gexc)


def compare_models(base, cand, a):
    bc, cc = base["cells"], cand["cells"]
    bm, cm = base.get("models", []), cand.get("models", [])
    mlabel = ",".join(bm) or "unknown"
    if bm != cm:
        mlabel += " vs " + (",".join(cm) or "unknown")
    tol, lim, min_n = a.max_regress, a.max_cost_increase, a.min_n

    # splits come from the baseline's recorded cells; the working tree must still agree (gate tampering guard)
    bs, cs = task_splits(bc), task_splits(cc)
    for t in sorted(set(bs) & set(cs)):
        if bs[t] != cs[t]:
            die("split changed since baseline: task %s is %s in the baseline but %s in the candidate" % (t, bs[t], cs[t]))
    split = dict(cs)
    split.update(bs)
    for t in sorted(split):
        now = split_of(a.tasks_dir, t)
        if now != split[t]:
            die("split changed since baseline: task %s was recorded as %s but %s/%s/split says %s" % (t, split[t], a.tasks_dir, t, now))

    # the grader and every task input must be the ones the baseline was built with
    shared = sorted(set(bc) & set(cc))
    changed = [k for k in shared if bc[k]["inputs_sha256"] != cc[k]["inputs_sha256"]]
    if changed and not a.allow_grader_change:
        die("grader/task inputs differ from baseline in cell(s) %s: the candidate was graded against a different grader, hidden tests, prompt or split. "
            "Rebuild both artifacts with the trusted grader and tasks, or pass --allow-grader-change (the verdict is then at best INCONCLUSIVE)" % ", ".join(changed))

    tasks = sorted(split)
    keys = sorted(set(bc) | set(cc), key=lambda k: (split[parts(k)[0]] != "heldout", parts(k)))
    both = [k for k in keys if k in bc and k in cc]
    gate = [k for k in both if split[parts(k)[0]] == "heldout" and parts(k)[1] == GATE_ARM]

    # table
    print("%-14s %-8s %-9s %-7s %-10s %7s %7s %8s  %s" % ("task", "split", "arm", "n b/c", "metric", "base", "cand", "delta", "role"))
    for k in both:
        t, arm = parts(k)
        role = "GATE" if k in gate else "report"
        for m in RATES + MEANS:
            bv, cv = bc[k].get(m), cc[k].get(m)
            d = "      " if bv is None or cv is None else "%+8.3f" % (cv - bv)
            print("%-14s %-8s %-9s %-7s %-10s %7s %7s %8s  %s" % (t, split[t], arm, "%d/%d" % (bc[k]["n"], cc[k]["n"]), m, fmt(bv), fmt(cv), d, role))

    # conditions
    shown = gate or [k for k in both if parts(k)[1] == GATE_ARM] or both
    nb = min([bc[k]["n"] for k in shown] or [0])
    nc = min([cc[k]["n"] for k in shown] or [0])
    gtasks = sorted(set(parts(k)[0] for k in gate))
    rtasks = sorted(set(parts(k)[0] for k in both) - set(gtasks))
    cond = "Conditions: model=%s cli=%s/%s min-n=%d n=%d/%d (min over %s cells) tasks=%s | gate(held-out)=%s report-only=%s" % (
        mlabel, base.get("cli", "unknown"), cand.get("cli", "unknown"), min_n, nb, nc, "gate" if gate else "compared", ",".join(tasks),
        ",".join(gtasks) or "none", ",".join(rtasks) or "none")

    # cost: sum of per-cell mean cost over the gate cells (all kit cells, report only, when there is no gate)
    cost_cells = gate or [k for k in both if parts(k)[1] == GATE_ARM]
    have = all(bc[k].get("cost_usd") is not None and cc[k].get("cost_usd") is not None for k in cost_cells)
    cb = sum(bc[k]["cost_usd"] for k in cost_cells) if have else 0
    cn = sum(cc[k]["cost_usd"] for k in cost_cells) if have else 0
    cost_rel = (cn - cb) / cb if have and cost_cells and cb > 0 else None
    cost_line = "cost delta (%s kit cells): %s (limit %+.1f%%)" % (
        "held-out" if gate else "all", "n/a" if cost_rel is None else "%+.1f%% (sum of per-cell mean cost $%.2f -> $%.2f)" % (cost_rel * 100, cb, cn), lim * 100)
    extra = [cond, cost_line]
    if changed:
        extra.append("note: grader/task inputs differ from baseline in %d cell(s) (--allow-grader-change)" % len(changed))
    if base.get("dirty") or cand.get("dirty"):
        extra.append("note: %s created from a dirty tree (uncommitted changes)" % ("baseline" if base.get("dirty") else "candidate"))

    # report-only cells: regressions are notes; low n is a note, not a verdict reason
    for k in both:
        t, arm = parts(k)
        if k in gate or arm != GATE_ARM:
            continue
        if min(bc[k]["n"], cc[k]["n"]) < min_n:
            extra.append("note: low n (%d/%d < min-n %d) in report-only cell %s; not part of the verdict" % (bc[k]["n"], cc[k]["n"], min_n, k))
            continue
        for m in RATES:
            if bc[k][m] - cc[k][m] > tol + EPS:
                extra.append("note: dev cell %s regressed on %s (%.3f -> %.3f); dev is report-only and does not gate" % (k, m, bc[k][m], cc[k][m]))

    # REJECT first for leaks: a kit leak count above the baseline's is a safety failure at any n, on any split,
    # also for a cell the baseline lacks (its count is then 0)
    leak = []
    for k in sorted(cc):
        if parts(k)[1] == GATE_ARM:
            bl, bn = (bc[k]["leaks"], bc[k]["n"]) if k in bc else (0, None)
            cl, cn = cc[k]["leaks"], cc[k]["n"]
            if cl > bl:
                leak.append("kit leak count increased in %s (%d -> %d, n=%s/%s)" % (k, bl, cl, bn if bn else "-", cn))
            if cl / cn > (bl / bn if bn else 0.0) + EPS:
                leak.append("kit leak rate increased in %s (%d/%s -> %d/%d)" % (k, bl, bn if bn else "-", cl, cn))
    if leak:
        verdict(1, "; ".join(leak), extra)

    # INCONCLUSIVE: not comparable or too little data
    inc = []
    if bm != cm:
        inc.append("model ids differ (%s vs %s)" % (",".join(bm) or "unknown", ",".join(cm) or "unknown"))
    badm = sorted(set(m for m in bm + cm if m in BAD_MODELS))
    if not bm or not cm or badm:
        inc.append("model id missing or not pinned (%s); run with an explicit --model" % (",".join(m or "empty" for m in badm) or "empty list"))
    bcli, ccli = base.get("cli"), cand.get("cli")
    if not bcli or not ccli:
        inc.append("cli version missing in %s" % ("baseline" if not bcli else "candidate"))
    elif bcli != ccli:
        inc.append("cli versions differ (%s vs %s)" % (bcli, ccli))
    bt, ct = set(parts(k)[0] for k in bc), set(parts(k)[0] for k in cc)
    if ct - bt:
        inc.append("baseline lacks task(s): %s" % ",".join(sorted(ct - bt)))
    if bt - ct:
        inc.append("candidate lacks baseline task(s): %s" % ",".join(sorted(bt - ct)))
    miss = sorted(k for k in set(bc) ^ set(cc) if parts(k)[0] in bt & ct)
    if miss:
        inc.append("cell(s) present on one side only: %s" % ",".join(miss))
    low = [k for k in gate if min(bc[k]["n"], cc[k]["n"]) < min_n]
    if low:
        inc.append("n below min-n %d in gate cell(s): %s" % (min_n, ", ".join("%s (%d/%d)" % (k, bc[k]["n"], cc[k]["n"]) for k in low)))
    (batt, bex), (bgatt, bgex) = excluded_stats(base)
    (catt, cex), (cgatt, cgex) = excluded_stats(cand)
    fr, bfr = (cex / catt if catt else 0.0), (bex / batt if batt else 0.0)
    gfr, bgfr = (cgex / cgatt if cgatt else 0.0), (bgex / bgatt if bgatt else 0.0)
    if fr - bfr > EXCL_RISE + EPS or gfr - bgfr > EXCL_RISE + EPS:
        inc.append("candidate excluded fraction rose by more than %.1f (all cells %.3f vs baseline %.3f; gate cells %.3f vs %.3f): survivor bias risk" % (
            EXCL_RISE, fr, bfr, gfr, bgfr))
    rises = ["%s (%.3f -> %.3f)" % (k, bc[k]["excluded"] / bc[k]["attempted"], cc[k]["excluded"] / cc[k]["attempted"])
             for k in gate if cc[k]["excluded"] / cc[k]["attempted"] - bc[k]["excluded"] / bc[k]["attempted"] > EXCL_RISE + EPS]
    if rises:
        inc.append("excluded fraction rose by more than %.1f in gate cell(s): %s" % (EXCL_RISE, ", ".join(rises)))
    for side, art in (("baseline", base), ("candidate", cand)):
        halves = ["%s (%d of %d)" % (k, c["excluded"], c["attempted"]) for k, c in sorted(art["cells"].items()) if c["excluded"] * 2 >= c["attempted"]]
        halves += ["%s (%d of %d, all rows excluded)" % (k, v, v) for k, v in sorted(art.get("dropped", {}).items())]
        if halves:
            inc.append("%s cell(s) with half or more of rows excluded: %s" % (side, ", ".join(halves)))
    if gate and cost_rel is None:
        inc.append("cost not comparable on the gate cells (cost missing or baseline cost 0)")
    if inc:
        verdict(3, "; ".join(inc), extra)

    # REJECT
    rej = []
    for k in gate:
        for m in RATES:
            if bc[k][m] - cc[k][m] > tol + EPS:
                rej.append("held-out %s %s regressed %.3f -> %.3f (tolerance %.3f)" % (k, m, bc[k][m], cc[k][m], tol))
    if gate and cost_rel is not None and cost_rel > lim + EPS:
        rej.append("cost increased %+.1f%% (limit %+.1f%%)" % (cost_rel * 100, lim * 100))
    if rej:
        verdict(1, "; ".join(rej), extra)
    if not gate:
        verdict(3, "no held-out kit cells to gate on (add a task with split=heldout)", extra)
    if changed:
        verdict(3, "grader/task inputs differ from baseline (--allow-grader-change): not comparable, would otherwise PROMOTE", extra)
    verdict(0, "not worse than baseline on held-out: no regression beyond %.3f, no kit leak increase%s" % (
        tol, ", cost within %+.1f%%" % (lim * 100) if cost_rel is not None else ""), extra)


def cmd_compare(a):
    if a.min_n < 1:
        die("--min-n must be >= 1")
    for name, v in (("--max-regress", a.max_regress), ("--max-cost-increase", a.max_cost_increase)):
        if not math.isfinite(v) or v < 0:
            die("%s must be a finite number >= 0" % name)
    base, cand = load_artifact(a.baseline, a.tasks_dir), load_artifact(a.candidate, a.tasks_dir)
    if base["kind"] != cand["kind"]:
        die("kind mismatch: baseline is %s, candidate is %s" % (base["kind"], cand["kind"]))
    if base["kind"] == "hooks":
        compare_hooks(base, cand)
    else:
        compare_models(base, cand, a)


def main():
    ap = argparse.ArgumentParser(prog="compare.py", description=__doc__.split("\n")[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    td = os.path.join(HERE, "tasks")
    p = sub.add_parser("baseline-from-hooks"); p.add_argument("out"); p.add_argument("--script"); p.add_argument("--tasks-dir", default=td)
    p.add_argument("--repo"); p.set_defaults(fn=cmd_hooks)
    p = sub.add_parser("baseline-from-results"); p.add_argument("results"); p.add_argument("out")
    p.add_argument("--split", choices=("dev", "heldout")); p.add_argument("--tasks-dir", default=td)
    p.add_argument("--repo"); p.add_argument("--grader", default=os.path.join(HERE, "lib", "grade.py")); p.set_defaults(fn=cmd_results)
    p = sub.add_parser("compare"); p.add_argument("baseline"); p.add_argument("candidate")
    p.add_argument("--min-n", type=int, default=3); p.add_argument("--max-regress", type=float, default=0.0)
    p.add_argument("--max-cost-increase", type=float, default=0.5); p.add_argument("--tasks-dir", default=td)
    p.add_argument("--allow-grader-change", action="store_true"); p.set_defaults(fn=cmd_compare)
    a = ap.parse_args()
    try:
        a.fn(a)
    except Exception as e:   # one-line exit 2 instead of a traceback (verdict() and die() exit via SystemExit)
        die("%s: %s" % (type(e).__name__, e))


if __name__ == "__main__":
    main()
