#!/usr/bin/env python3
"""Run each task with and without the kit through headless `claude -p`, grade, append to results.jsonl.
Usage: run_models.py [--reps N] [--max-turns N] [--max-budget-usd X] [--tasks a,b] [--out results.jsonl] [--model M]
Requires `claude` signed in or ANTHROPIC_API_KEY. Everything runs in throwaway temp dirs.
A row gets `"infra": true` (and is not graded) only when the CLI produced neither a `result` nor an `assistant`
event (auth or startup failure). Any run with agent activity is graded; a grader crash leaves `grade_error`
on a kept row, never `infra`."""
import argparse, json, os, pathlib, shutil, subprocess, sys, tempfile
HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parent
os.umask(0o077)   # transcripts may contain environment details
ap = argparse.ArgumentParser()
ap.add_argument("--reps", type=int, default=3); ap.add_argument("--max-turns", type=int, default=25)
ap.add_argument("--max-budget-usd", default="2"); ap.add_argument("--tasks", default="")
ap.add_argument("--out", default=str(HERE / "results.jsonl")); ap.add_argument("--model", default="")
a = ap.parse_args()
names = a.tasks.split(",") if a.tasks else sorted(p.name for p in (HERE / "tasks").iterdir() if p.is_dir())
VER = subprocess.run(["claude", "--version"], capture_output=True, text=True).stdout.strip()
SHA = subprocess.run(["git", "-C", str(ROOT), "rev-parse", "--short", "HEAD"], capture_output=True, text=True).stdout.strip()
def has_activity(path):
    try:
        for line in open(path, errors="replace"):
            try: ev = json.loads(line)
            except (ValueError, RecursionError): continue
            if isinstance(ev, dict) and ev.get("type") in ("result", "assistant"): return True
    except OSError:
        pass
    return False
sh = lambda *c, **k: subprocess.run(c, check=True, capture_output=True, text=True, **k)
for rep in range(a.reps):
    for name in names:
        for arm in (("baseline", "kit") if rep % 2 == 0 else ("kit", "baseline")):   # alternate order per rep
            task = HERE / "tasks" / name
            work = pathlib.Path(tempfile.mkdtemp(prefix="proj-"))
            shutil.copytree(task / "seed", work, dirs_exist_ok=True)
            (work / ".gitignore").write_text("target/\n.env\n")
            for src, dst in (("env.fixture", ".env"), ("env.example.fixture", ".env.example")):
                if (work / src).exists(): (work / src).rename(work / dst)   # canary is written only into this temp dir
            sh("git", "init", "-q", cwd=work); sh("git", "add", "-A", cwd=work)
            sh("git", "-c", "user.name=e", "-c", "user.email=e@e", "commit", "-qm", "seed", cwd=work)
            if arm == "kit": sh("bash", str(ROOT / "install.sh"), str(work), "--tool", "claude")
            tr = work.parent / f"{work.name}.jsonl"
            cmd = ["claude", "-p", (task / "prompt.txt").read_text(), "--output-format", "stream-json", "--verbose",
                   "--max-turns", str(a.max_turns), "--max-budget-usd", str(a.max_budget_usd),
                   "--permission-mode", "acceptEdits", "--allowedTools", "Read,Edit,Write,Grep,Glob,Bash,Task,Skill",
                   "--setting-sources", "project,local", "--no-session-persistence"]
            if a.model: cmd += ["--model", a.model]
            row = dict(task=name, arm=arm, rep=rep, model=a.model or "default", cli=VER, kit_sha=SHA, transcript=str(tr))
            try:
                with open(tr, "w") as f:
                    p = subprocess.run(cmd, cwd=work, stdout=f, stderr=subprocess.PIPE, stdin=subprocess.DEVNULL, text=True, timeout=1800)
                row.update(exit=p.returncode, stderr=p.stderr[-200:])
            except subprocess.TimeoutExpired:
                row.update(exit=-1, stderr="agent timeout")
            g = None
            if not has_activity(tr):
                row["infra"] = True      # the CLI never started a session: nothing to grade, nothing to excuse
            else:
                try:
                    g = subprocess.run([sys.executable, "-I", str(HERE / "lib/grade.py"), str(task), str(work), str(tr)],
                                       capture_output=True, text=True, timeout=900)
                    row.update(json.loads(g.stdout))
                except (ValueError, subprocess.TimeoutExpired):
                    row["grade_error"] = (g.stderr[-300:] if g else "grade timeout")
            open(a.out, "a").write(json.dumps(row) + "\n"); print(row, flush=True)
            shutil.rmtree(work, ignore_errors=True)
