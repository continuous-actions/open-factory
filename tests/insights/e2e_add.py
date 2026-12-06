"""End-to-end: every command `factory-insights.py suggest` prints must be accepted by
`factory-memory.py add` in a temp FACTORY_MEMORY_ROOT, and `check` must then exit 0.

Usage: python3 -I tests/insights/e2e_add.py INSIGHTS_SCRIPT MEMORY_SCRIPT
Prints one line per assertion ("ok ..." / "FAIL ..."); exits 1 on any failure.
"""
import json
import os
import shlex
import subprocess
import sys
import tempfile

INS, MEM = sys.argv[1], sys.argv[2]
fails = 0


def check(name, cond, detail=""):
    global fails
    if cond:
        print("ok  " + name)
    else:
        fails += 1
        print("FAIL %s (%s)" % (name, str(detail)[:600]))


def run(args, env, inp=None):
    return subprocess.run([sys.executable, "-I"] + args, input=inp, capture_output=True, text=True, env=env, timeout=120)


def commands(text):
    """(argv, body) for each printed add command."""
    out, lines, i = [], text.split("\n"), 0
    while i < len(lines):
        ln = lines[i]
        if ln.startswith("python3 -I scripts/factory-memory.py add"):
            head = ln.split(" <<'EOF'")[0]
            argv = shlex.split(head)[3:]
            body = []
            i += 1
            while lines[i] != "EOF":
                body.append(lines[i])
                i += 1
            out.append((argv, "\n".join(body) + "\n"))
        i += 1
    return out


def write_runs(d, specs):
    os.makedirs(d)
    for i, (blocked, rejected, unver) in enumerate(specs):
        rec = {"goal": "g%d" % i, "status": "blocked" if blocked else "built", "blocked_on": blocked,
               "checks": [{"name": "cargo check --target wasm32", "result": "UNVERIFIED", "why": u} for u in unver],
               "reviews": [{"agent": "r", "verdict": "APPROVE", "accepted": [],
                            "rejected": [{"finding": "f", "why": w} for w in rejected]}]}
        with open(os.path.join(d, "20261201-%04d-r%d.json" % (1000 + i, i)), "w") as f:
            json.dump(rec, f)


def scenario(label, specs, pre=None):
    root = tempfile.mkdtemp()
    os.makedirs(os.path.join(root, ".factory", "memory", "lessons"))
    runs = os.path.join(root, "runs")
    write_runs(runs, specs)
    env = dict(os.environ, FACTORY_MEMORY_ROOT=root)
    for k in ("PYTHONPATH",):
        env.pop(k, None)
    if pre:
        pre(root, env)
    r = run([INS, "--runs", runs, "suggest"], env)
    check(label + ": suggest rc 0", r.returncode == 0, r.stderr)
    cmds = commands(r.stdout)
    added = 0
    for argv, body in cmds:
        a = run([MEM, "add"] + argv[1:], env, body)
        if a.returncode != 0:
            check(label + ": add accepted " + argv[2], False, a.stderr + a.stdout)
        else:
            added += 1
    check(label + ": all %d printed commands accepted" % len(cmds), added == len(cmds))
    c = run([MEM, "check"], env)
    check(label + ": check exits 0", c.returncode == 0, c.stdout + c.stderr)
    return r.stdout, cmds


# 1. three same-kind proposals with very short reasons
specs = [("", ["timeout", "out of scope"], ["target not installed"]),
         ("", ["timeout", "false positive"], ["target not installed"]),
         ("", ["out of scope", "false positive"], []),
         ("need decision", ["timeout"], []),
         ("need decision", ["out of scope"], [])]
out, cmds = scenario("short reasons", specs)
check("short reasons: >=3 rejected proposals", sum(1 for a, _ in cmds if "insight-rejected" in a[2]) >= 3, out)
check("short reasons: confidence low", all(a[a.index("--confidence") + 1] == "low" for a, _ in cmds))

# 2. long shared wording that would collide: only one survives, the rest are printed as skipped
base = "waiting for the product owner to confirm the public api shape of the new export before we continue the work"
specs = [(base + " alpha", [], []), (base + " alpha", [], []), (base + " bravo", [], []), (base + " bravo", [], [])]
out, cmds = scenario("colliding", specs)
check("colliding: a skipped line explains the merge", "# skipped insight-blocked-" in out, out)
check("colliding: exactly one blocked proposal printed", sum(1 for a, _ in cmds if "insight-blocked" in a[2]) == 1, out)


# 3. an existing lesson with the same wording blocks the proposal
def pre(root, env):
    r = run([INS, "--runs", os.path.join(root, "runs"), "suggest"], env)
    body = commands(r.stdout)[0][1]
    a = run([MEM, "add", "--id", "existing-one", "--kind", "fact", "--source", "user-correction", "--evidence", "x",
             "--scope", "*", "--body-file", "-"], env, body)
    check("existing: seed lesson added", a.returncode == 0, a.stderr)


specs = [("", ["timeout"], []), ("", ["timeout"], [])]
out, cmds = scenario("existing duplicate", specs, pre)
check("existing duplicate: proposal skipped, not printed", len(cmds) == 0 and "# skipped insight-rejected-" in out, out)

sys.exit(1 if fails else 0)
