#!/usr/bin/env python3
"""Plan checks and evidence receipts (see docs/plans/pdd-kit-verification.md).

Usage: python3 -I scripts/factory-verify.py plan-check [--root DIR] [PLAN.md ...]
       python3 -I scripts/factory-verify.py receipt record --name NAME [--root DIR] -- CMD [ARGS...]
       python3 -I scripts/factory-verify.py receipt check [--root DIR] NAME [NAME ...]
       python3 -I scripts/factory-verify.py receipt list [--root DIR]

plan-check reads plan files (default: docs/plans/*.md under the repo root) and checks their shape: a Status line
(draft, ready, built or shipped), the headings Goal, Glossary, Scenarios and Out of scope, exactly one evidence tag at
the end of each scenario heading (### under ## Scenarios): @planned, @test(PATH::NAME), @receipt(NAME) or
@refuted(REASON). @test needs PATH (relative to the root, inside it) to exist and contain NAME. A built or shipped
plan may keep no @planned scenario, and each of its @receipt tags must name a receipt that passes now. Words a
glossary entry lists after _Avoid_: must not appear in the scenarios (tags, `code` and fenced code are not read).
Per file it prints `pass PATH`, `fail PATH: reason` or `unchecked PATH: reason`.
Exit 0 all pass, 1 any fail, 2 any unchecked and no fail.

A receipt is a JSON record of one command run: .factory/receipts/NAME.json with the command, its exit code, the last
40 lines of its output and a fingerprint of the working tree (the git tree id of every file git would add, untracked
ones included, .gitignore respected, minus .factory/receipts/ and .factory/runs/). The fingerprint is taken with a
throwaway index, so the real index is never touched. `receipt record` runs CMD (no shell) in the repo root, streams
its output and exits with its exit code. `receipt check` prints, per name, `pass NAME`, `failed NAME (exit N)`,
`stale NAME (files changed since it ran)`, `none NAME` or `unchecked NAME: reason`; exit 0 only when all pass,
2 outside a git repository, else 1. A receipt guards against quoting a stale green run; it is not tamper-proof.

Stdlib only, Python 3.8+. Unchecked is never a pass.
"""
import argparse
import collections
import datetime as dt
import glob
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

STATUSES = ("draft", "ready", "built", "shipped")
DONE = ("built", "shipped")
REQUIRED = ("Goal", "Glossary", "Scenarios", "Out of scope")
NAME_RE = re.compile(r"[A-Za-z0-9._-]{1,100}\Z")
KNOWN_TAG_RE = re.compile(r"@(?:planned|test|receipt|refuted)\b")
END_TAG_RE = re.compile(r"\s@(planned|test|receipt|refuted)(?:\((.*)\))?\s*\Z")
STATUS_RE = re.compile(r"Status:\s*(.*?)\s*\Z")
FENCE_RE = re.compile(r"\s{0,3}(```|~~~)")
GLOSS_RE = re.compile(r"\s*[-*+]\s+\*\*(.+?)\*\*\s*:(.*)\Z")
AVOID_RE = re.compile(r"(?:_Avoid_|\*Avoid\*|Avoid)\s*:\s*(.*)\Z")
TAG_SPAN_RE = re.compile(r"@(?:planned|test|receipt|refuted)(?:\([^\n]*\))?")
CODE_SPAN_RE = re.compile(r"`[^`\n]*`")
TAIL_LINES, TAIL_CHARS = 40, 2000
MAX_PLAN, MAX_RECEIPT = 2 * 1024 * 1024, 1024 * 1024
EXCLUDES = (".factory/receipts", ".factory/runs")


class Unchecked(Exception):
    pass


# ---------------------------------------------------------------- git and the tree fingerprint

def _git_env(index=None):
    env = dict(os.environ)
    for k in ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_COMMON_DIR", "GIT_NAMESPACE", "GIT_PREFIX"):
        env.pop(k, None)
    env["GIT_OPTIONAL_LOCKS"] = "0"
    env["LC_ALL"] = "C"
    if index:
        env["GIT_INDEX_FILE"] = index
    return env


def _git(root, args, index=None):
    cmd = ["git", "-c", "core.fsmonitor=false", "-c", "core.untrackedCache=false", "-c", "core.hooksPath=" + os.devnull] + args
    try:
        return subprocess.run(cmd, cwd=root, env=_git_env(index), stdin=subprocess.DEVNULL,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    except OSError as ex:
        raise Unchecked("git could not run (%s)" % (ex.strerror or ex))


def _err(r):
    s = r.stderr.decode("utf-8", "replace").strip().splitlines()
    return s[-1][:200] if s else "git exited %d" % r.returncode


def git_root(start):
    """Top level of the git work tree holding START, or raise Unchecked."""
    if not os.path.isdir(start):
        raise Unchecked("%s is not a directory" % start)
    r = _git(start, ["rev-parse", "--show-toplevel"])
    out = r.stdout.decode("utf-8", "replace").strip()
    if r.returncode != 0 or not out:
        raise Unchecked("not a git repository")
    return out


def fingerprint(root):
    """Git tree id of the working tree (tracked and untracked, .gitignore respected), minus receipts and runs.

    Built in a throwaway index seeded from HEAD (so a tracked file that matches .gitignore still counts); the real
    index is never read or written."""
    td = tempfile.mkdtemp(prefix="factory-verify-")
    try:
        idx = os.path.join(td, "index")
        if _git(root, ["rev-parse", "--verify", "-q", "HEAD^{tree}"]).returncode == 0:
            r = _git(root, ["read-tree", "HEAD"], idx)
            if r.returncode != 0:
                raise Unchecked("could not read HEAD: %s" % _err(r))
        r = _git(root, ["add", "-A", "--", "."] + [":(exclude)%s" % e for e in EXCLUDES], idx)
        if r.returncode != 0:
            raise Unchecked("could not fingerprint the working tree: %s" % _err(r))
        r = _git(root, ["rm", "-r", "-q", "--cached", "--ignore-unmatch", "--"] + list(EXCLUDES), idx)
        if r.returncode != 0:
            raise Unchecked("could not fingerprint the working tree: %s" % _err(r))
        r = _git(root, ["write-tree"], idx)
        tree = r.stdout.decode("ascii", "replace").strip()
        if r.returncode != 0 or not re.match(r"[0-9a-f]{40,64}\Z", tree):
            raise Unchecked("could not fingerprint the working tree: %s" % _err(r))
        return tree
    finally:
        shutil.rmtree(td, ignore_errors=True)


# ---------------------------------------------------------------- receipts

def _receipts_dir(root, make):
    """The receipts folder (None when absent and not made); refuses a .factory or receipts that is a symlink."""
    cur = root
    for part in (".factory", "receipts"):
        cur = os.path.join(cur, part)
        if os.path.islink(cur):
            raise Unchecked("%s is a symlink" % os.path.relpath(cur, root))
        if not os.path.isdir(cur):
            if os.path.lexists(cur):
                raise Unchecked("%s is not a directory" % os.path.relpath(cur, root))
            if not make:
                return None
            os.mkdir(cur)
    return cur


def read_receipt(root, name):
    """(status, detail, receipt) with status none, unchecked, failed or ok (the tree is still to compare)."""
    if not NAME_RE.match(name):
        return "unchecked", "invalid name (use letters, digits, '.', '_' or '-')", None
    try:
        d = _receipts_dir(root, False)
    except Unchecked as ex:
        return "unchecked", str(ex), None
    p = os.path.join(d, name + ".json") if d else None
    if not p or not os.path.lexists(p):
        return "none", "", None
    if os.path.islink(p) or not os.path.isfile(p):
        return "unchecked", "the receipt is not a regular file", None
    try:
        with open(p, "rb") as f:
            raw = f.read(MAX_RECEIPT + 1)
        if len(raw) > MAX_RECEIPT:
            raise ValueError("too large")
        rc = json.loads(raw.decode("utf-8"))
    except (OSError, ValueError) as ex:
        return "unchecked", "unreadable receipt (%s)" % ex, None
    if (not isinstance(rc, dict) or rc.get("version") != 1 or rc.get("name") != name
            or not isinstance(rc.get("exit"), int) or isinstance(rc.get("exit"), bool)
            or not isinstance(rc.get("tree"), str) or not isinstance(rc.get("command"), list)):
        return "unchecked", "malformed receipt", None
    if rc["exit"] != 0:
        return "failed", "exit %d" % rc["exit"], rc
    return "ok", "", rc


def receipt_status(root, name, tree):
    """(status, line) for one receipt against the current tree; tree None means it could not be taken."""
    st, why, rc = read_receipt(root, name)
    if st == "none":
        return "none", "none %s" % name
    if st == "unchecked":
        return "unchecked", "unchecked %s: %s" % (name, why)
    if st == "failed":
        return "failed", "failed %s (%s)" % (name, why)
    if tree is None:
        return "unchecked", "unchecked %s: the working tree could not be fingerprinted" % name
    if rc["tree"] != tree:
        return "stale", "stale %s (files changed since it ran)" % name
    return "pass", "pass %s" % name


def cmd_receipt_record(name, root_arg, command):
    if not NAME_RE.match(name or ""):
        print("factory-verify: invalid receipt name %r (use letters, digits, '.', '_' or '-')" % name, file=sys.stderr)
        return 2
    if not command:
        print("factory-verify: give the command after --", file=sys.stderr)
        return 2
    try:
        root = git_root(root_arg or os.getcwd())
        before = fingerprint(root)
        d = _receipts_dir(root, True)
    except (Unchecked, OSError) as ex:
        print("unchecked %s: %s (the command was not run)" % (name, ex), file=sys.stderr)
        return 2
    tail = collections.deque(maxlen=TAIL_LINES)
    try:
        p = subprocess.Popen(command, cwd=root, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    except OSError as ex:
        code = 127 if isinstance(ex, FileNotFoundError) else 126
        msg = "factory-verify: could not run %s: %s" % (command[0], ex.strerror or ex)
        print(msg, file=sys.stderr)
        tail.append(msg)
    else:
        out = getattr(sys.stdout, "buffer", None)
        try:
            for line in iter(p.stdout.readline, b""):
                if out is not None:
                    out.write(line)
                    out.flush()
                tail.append(line.decode("utf-8", "replace").rstrip("\r\n")[:TAIL_CHARS])
        except KeyboardInterrupt:
            p.terminate()
            p.wait()
            raise
        p.stdout.close()
        code = p.wait()
        if code < 0:
            code = 128 - code
    try:
        after = fingerprint(root)
    except Unchecked:
        after = None
    rec = {
        "version": 1,
        "name": name,
        "command": list(command),
        "exit": code,
        "output_tail": list(tail),
        "tree": before,
        "recorded_at": dt.datetime.now(dt.timezone.utc).replace(microsecond=0).isoformat().replace("+00:00", "Z"),
    }
    try:
        fd, tmp = tempfile.mkstemp(prefix=".%s." % name, suffix=".tmp", dir=d)
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as f:
                json.dump(rec, f, indent=2)
                f.write("\n")
            os.replace(tmp, os.path.join(d, name + ".json"))
        except BaseException:
            if os.path.exists(tmp):
                os.unlink(tmp)
            raise
    except OSError as ex:
        print("factory-verify: could not write the receipt: %s" % ex, file=sys.stderr)
        return code if code else 2
    note = "" if after == before else "; files changed while it ran, so the receipt already reads stale"
    print("factory-verify: receipt %s recorded (exit %d)%s" % (name, code, note), file=sys.stderr)
    return code


def cmd_receipt_check(names, root_arg):
    try:
        root = git_root(root_arg or os.getcwd())
        tree = fingerprint(root)
    except Unchecked as ex:
        for n in names:
            print("unchecked %s: %s" % (n, ex))
        return 2
    ok = True
    for n in names:
        st, line = receipt_status(root, n, tree)
        print(line)
        ok = ok and st == "pass"
    return 0 if ok else 1


def cmd_receipt_list(root_arg):
    try:
        root = git_root(root_arg or os.getcwd())
        d = _receipts_dir(root, False)
    except Unchecked as ex:
        print("unchecked: %s" % ex)
        return 2
    names = sorted(os.path.basename(p)[:-5] for p in glob.glob(os.path.join(glob.escape(d), "*.json"))) if d else []
    names = [n for n in names if NAME_RE.match(n)]
    if not names:
        print("no receipts")
        return 0
    try:
        tree = fingerprint(root)
    except Unchecked:
        tree = None
    for n in names:
        st, _ = receipt_status(root, n, tree)
        rc = read_receipt(root, n)[2]
        print("%s\t%s\t%s" % (n, rc["exit"] if rc else "-", st))
    return 0


# ---------------------------------------------------------------- plans

def _sections(lines):
    """({'## heading': [(lineno, text, in_code)]}, status): headings and the Status line inside fenced code are ignored.

    A repeated '## ' heading starts a section of its own that the required-heading lookup does not see."""
    secs, cur, status, fence = {}, None, None, None
    for i, ln in enumerate(lines, 1):
        m = FENCE_RE.match(ln)
        if m and (fence is None or ln.lstrip().startswith(fence)):
            fence = m.group(1) if fence is None else None
            if cur is not None:
                secs[cur].append((i, ln, True))
            continue
        if fence is None:
            if ln.startswith("## ") or ln.rstrip() == "##":
                cur = ln[2:].strip().rstrip("#").strip()
                if cur in secs:
                    cur = "%s\0%d" % (cur, i)
                secs[cur] = []
                continue
            if ln.startswith("# "):
                cur = None
                continue
            if status is None:
                m = STATUS_RE.match(ln)
                if m:
                    status = m.group(1)
        if cur is not None:
            secs[cur].append((i, ln, fence is not None))
    return secs, status


def _find(secs, want):
    for k in secs:
        if "\0" not in k and k.lower() == want.lower():
            return k
    return None


def _avoid_words(gloss):
    out = []
    for _, ln, code in gloss:
        m = None if code else GLOSS_RE.match(ln)
        a = AVOID_RE.search(m.group(2)) if m else None
        if not a:
            continue
        for w in a.group(1).split(","):
            w = w.strip().strip("_*`").strip().rstrip(".;").strip()
            if w:
                out.append((m.group(1).strip(), w))
    return out


def _check_test(root, arg):
    """None when the @test target exists inside the root and holds NAME, else the reason."""
    path, sep, name = arg.partition("::")
    path = path.strip()
    if not sep or not path or not name:
        return "@test(%s) needs PATH::NAME" % arg
    norm = path.replace("\\", "/")
    if norm.startswith("/") or re.match(r"[A-Za-z]:", norm) or ".." in norm.split("/"):
        return "@test path %s must be relative to the root and stay inside it" % path
    rroot = os.path.realpath(root)
    full = os.path.realpath(os.path.join(rroot, *norm.split("/")))
    try:
        inside = os.path.commonpath([rroot, full]) == rroot
    except ValueError:
        inside = False
    if not inside:
        return "@test path %s leaves the root" % path
    if not os.path.isfile(full):
        return "@test path %s does not exist" % path
    try:
        with open(full, "rb") as f:
            data = f.read(16 * 1024 * 1024)
    except OSError as ex:
        return "@test path %s is unreadable (%s)" % (path, ex.strerror or ex)
    if name.encode("utf-8") not in data:
        return "@test name %s is not in %s" % (name, path)
    return None


class Receipts:
    """Takes the git fingerprint once, on the first @receipt a built or shipped plan names."""

    def __init__(self, root):
        self.root, self.tree, self.gitroot, self.err = root, None, None, None

    def status(self, name):
        if self.tree is None and self.err is None:
            try:
                self.gitroot = git_root(self.root)
                self.tree = fingerprint(self.gitroot)
            except Unchecked as ex:
                self.err = str(ex)
        if self.err:
            return "unchecked", "unchecked %s: %s" % (name, self.err)
        return receipt_status(self.gitroot, name, self.tree)


def check_plan(path, root, receipts):
    """('pass'|'fail'|'unchecked', [reasons])."""
    try:
        if os.path.isdir(path):
            return "unchecked", ["is a directory"]
        with open(path, "rb") as f:
            raw = f.read(MAX_PLAN + 1)
        if len(raw) > MAX_PLAN:
            return "unchecked", ["larger than %d bytes" % MAX_PLAN]
        text = raw.decode("utf-8")
    except OSError as ex:
        return "unchecked", ["unreadable (%s)" % (ex.strerror or ex)]
    except UnicodeDecodeError:
        return "unchecked", ["not UTF-8"]
    if text.startswith("\ufeff"):
        text = text[1:]
    secs, status = _sections([ln.rstrip("\r") for ln in text.split("\n")])
    fails, unchecked = [], []
    if status is None:
        fails.append("no 'Status:' line")
    elif status not in STATUSES:
        fails.append("Status %r is not one of %s" % (status, ", ".join(STATUSES)))
    for h in REQUIRED:
        if _find(secs, h) is None:
            fails.append("missing heading '## %s'" % h)
    sk = _find(secs, "Scenarios")
    scen = secs[sk] if sk else []
    nscen = 0
    for no, ln, code in scen:
        if code or not ln.startswith("### "):
            continue
        nscen += 1
        head = " " + ln[4:].strip()
        label = "scenario '%s' (line %d)" % (TAG_SPAN_RE.sub("", head).strip()[:80], no)
        tags = len(KNOWN_TAG_RE.findall(head))
        if tags != 1:
            fails.append("%s has %d evidence tags, needs exactly one" % (label, tags))
            continue
        m = END_TAG_RE.search(head)
        if not m:
            fails.append("%s: the evidence tag must end the heading: @planned, @test(PATH::NAME), @receipt(NAME) or @refuted(REASON)" % label)
            continue
        kind, arg = m.group(1), m.group(2)
        if not head[:m.start()].strip():
            fails.append("%s has no title before its tag" % label)
        if kind == "planned":
            if arg is not None:
                fails.append("%s: @planned takes no argument" % label)
            elif status in DONE:
                fails.append("%s is still @planned but Status is %s" % (label, status))
        elif arg is None or not arg.strip():
            fails.append("%s: @%s needs an argument" % (label, kind))
        elif kind == "test":
            why = _check_test(root, arg.strip())
            if why:
                fails.append("%s: %s" % (label, why))
        elif kind == "receipt":
            name = arg.strip()
            if not NAME_RE.match(name):
                fails.append("%s: invalid receipt name %r" % (label, name))
            elif status in DONE:
                st, line = receipts.status(name)
                if st != "pass":
                    (unchecked if st == "unchecked" else fails).append("%s: receipt %s" % (label, line))
    if sk is not None and nscen == 0:
        fails.append("no scenarios ('### ' headings under '## Scenarios')")
    gk = _find(secs, "Glossary")
    if gk and sk:
        body = "\n".join(CODE_SPAN_RE.sub(" ", TAG_SPAN_RE.sub(" ", ln)) for _, ln, code in scen if not code)
        for term, w in _avoid_words(secs[gk]):
            pat = r"(?<![A-Za-z0-9_])" + r"\s+".join(re.escape(p) for p in w.split()) + r"(?![A-Za-z0-9_])"
            if re.search(pat, body, re.I):
                fails.append("Scenarios use %r, which the glossary entry %s says to avoid" % (w, term))
    if fails:
        return "fail", fails
    if unchecked:
        return "unchecked", unchecked
    return "pass", []


def cmd_plan_check(files, root_arg):
    if root_arg:
        root = os.path.abspath(root_arg)
    else:
        try:
            root = git_root(os.getcwd())
        except Unchecked:
            root = os.getcwd()
    if files:
        shown = list(files)
    else:
        files = sorted(glob.glob(os.path.join(glob.escape(root), "docs", "plans", "*.md")))
        if not files:
            print("no plans")
            return 0
        shown = [os.path.relpath(f, root) for f in files]
    receipts = Receipts(root)
    anyfail = anyunch = False
    for f, s in zip(files, shown):
        st, why = check_plan(f, root, receipts)
        if st == "pass":
            print("pass %s" % s)
            continue
        for w in why:
            print("%s %s: %s" % (st, s, w))
        anyfail = anyfail or st == "fail"
        anyunch = anyunch or st == "unchecked"
    return 1 if anyfail else 2 if anyunch else 0


# ---------------------------------------------------------------- CLI

def main(argv):
    command = None
    if "--" in argv:
        i = argv.index("--")
        argv, command = argv[:i], argv[i + 1:]
    ap = argparse.ArgumentParser(prog="factory-verify.py", description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd")
    pc = sub.add_parser("plan-check", help="check plan files (default docs/plans/*.md under the root)")
    pc.add_argument("--root", help="repo root (default: the git top level, else the current folder)")
    pc.add_argument("plans", nargs="*", metavar="PLAN.md")
    rp = sub.add_parser("receipt", help="record, check or list evidence receipts in .factory/receipts/")
    rs = rp.add_subparsers(dest="rcmd")
    rr = rs.add_parser("record", help="run CMD (after --, no shell) in the repo root and record a receipt")
    rr.add_argument("--name", required=True)
    rr.add_argument("--root", help="a folder in the git repo (default: the current folder)")
    rc = rs.add_parser("check", help="check receipts against the current files")
    rc.add_argument("--root", help="a folder in the git repo (default: the current folder)")
    rc.add_argument("names", nargs="+", metavar="NAME")
    rl = rs.add_parser("list", help="list receipts: name, exit, status")
    rl.add_argument("--root", help="a folder in the git repo (default: the current folder)")
    a = ap.parse_args(argv)
    if command is not None and not (a.cmd == "receipt" and a.rcmd == "record"):
        ap.error("'--' is only for receipt record")
    if a.cmd == "plan-check":
        return cmd_plan_check(a.plans, a.root)
    if a.cmd == "receipt" and a.rcmd == "record":
        return cmd_receipt_record(a.name, a.root, command or [])
    if a.cmd == "receipt" and a.rcmd == "check":
        return cmd_receipt_check(a.names, a.root)
    if a.cmd == "receipt" and a.rcmd == "list":
        return cmd_receipt_list(a.root)
    (rp if a.cmd == "receipt" else ap).print_help(sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
