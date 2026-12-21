#!/usr/bin/env python3
"""Plan checks and evidence receipts (see docs/verification.md).

Usage: python3 -I scripts/factory-verify.py plan-check [--root DIR] [--receipts] [PLAN.md ...]
       python3 -I scripts/factory-verify.py receipt record --name NAME [--root DIR] -- CMD [ARGS...]
       python3 -I scripts/factory-verify.py receipt check [--root DIR] [--expect-cmd "CMD STRING"] NAME [NAME ...]
       python3 -I scripts/factory-verify.py receipt list [--root DIR]

plan-check reads plan files and checks their shape. With no PLAN.md it reads every *.md under docs/plans/ (sub-folders
and hidden files included) and prints `skip PATH: not a factory plan` for a file whose first `#` heading does not start
with `Plan:` and that has no `## Scenarios` heading; a file named on the command line is always checked. A plan needs
exactly one `Status:` line (draft, ready, built or shipped; another line that reads like one, even in a code block,
comment, list or quote, fails), each of the headings Goal, Glossary, Scenarios and Out of scope exactly once, and
exactly one evidence tag at the end of each scenario heading (### under ## Scenarios): @planned, @test(PATH::NAME),
@receipt(NAME) or @refuted(REASON). A tag must follow whitespace (ops@test.example is not a tag). Any other ###-or-
deeper heading that carries a tag fails, also in a code block, an HTML comment, a list or a quote, so a scenario cannot
hide from the check where a renderer shows it. HTML comments are stripped before parsing (one left open fails);
fences follow CommonMark (0-3 spaces, no tab, ``` or ~~~ of 3 or more, a backtick fence's info has no backtick,
closed by the same character at least as long). CRLF is read as LF.
@test needs PATH (relative to the root, inside it, not under docs/plans/ and not a .md or .txt file) to exist and hold
NAME (3 or more characters) with identifier boundaries: where NAME starts or ends with a letter, digit or _, the
character next to it must not be one. A match anywhere in the file counts, a comment included: it shows the test is
named there, not that it runs. A built or shipped plan may keep no @planned scenario. Words a glossary entry
(`- **Term**: ...` or `- **Term:** ...`) lists after _Avoid_: must not appear in the scenarios (compared after NFKC
and case folding, with common Cyrillic and Greek look-alike letters read as Latin; tags, `code`, fences and comments
are not read); an _Avoid_ line with no entry it belongs to fails, and so does a scenario word mixing Latin and
Cyrillic letters. @receipt tags are not checked by default (a `note PATH: receipts not checked (use --receipts)` line
says so for a built or shipped plan that cites one): receipts are local and gitignored, so CI and fresh clones have
none, and the gate records the `check` receipt itself. --receipts checks them: none, failed or stale fails, unchecked
is unchecked.
Per file it prints `pass PATH`, `fail PATH: reason`, `unchecked PATH: reason` or `skip PATH: not a factory plan`.
Exit 0 all pass, 1 any fail, 2 any unchecked and no fail.

A receipt is a JSON record of one command run: .factory/receipts/NAME.json with the command, its exit code, the last
40 lines of its output and a fingerprint of the working tree. The fingerprint is a sha256 over every file git lists
as tracked, staged or untracked-and-not-ignored (`git ls-files --cached --others --exclude-standard`, read-only):
path, kind, the owner-execute bit and the bytes on disk read raw (no git filters, so line-ending, clean-filter,
ident and fileMode settings change nothing; a symlink counts by its target text, not what it points to; a tracked
file that is gone counts as deleted). Submodules and untracked nested repos are fingerprinted the same way,
recursively; one that cannot be read makes the result unchecked. .factory/receipts/ and .factory/runs/ are left out,
and so are ignored files (an edit to a gitignored file does not make a receipt stale). `receipt record` runs CMD (no
shell) in the repo root, streams its output and exits with its exit code. `receipt check` prints `root: DIR`, then per
name `pass NAME`, `failed NAME (exit N)`, `stale NAME (files changed since it ran)`, `none NAME`, `unchecked NAME:
reason` or, with --expect-cmd when the recorded command (shell-joined) differs, `fail NAME (recorded command was:
...)`; each line with a receipt ends `  cmd: COMMAND`. Exit 0 only when all pass, 2 outside a git repository, else 1.
`receipt list` prints name, exit, status and command per receipt. A receipt from an older version of this script
reads stale. A receipt guards against quoting a stale green run; it is not tamper-proof.

Stdlib only, Python 3.8+. Unchecked is never a pass.
"""
import argparse
import collections
import datetime as dt
import hashlib
import json
import os
import posixpath
import re
import shlex
import stat
import subprocess
import sys
import tempfile
import unicodedata

VERSION = 2
STATUSES = ("draft", "ready", "built", "shipped")
DONE = ("built", "shipped")
REQUIRED = ("Goal", "Glossary", "Scenarios", "Out of scope")
NAME_RE = re.compile(r"[A-Za-z0-9._-]{1,100}\Z")
TAG_TOKEN_RE = re.compile(r"(?<!\S)@(?:planned|test|receipt|refuted)(?![A-Za-z0-9_])")
END_TAG_RE = re.compile(r"(?<!\S)@(planned|test|receipt|refuted)(?:\((.*)\))?[ \t]*\Z")
TAG_SPAN_RE = re.compile(r"(?<!\S)@(?:planned|test|receipt|refuted)(?:\([^\n]*\))?")
STATUS_RE = re.compile(r" {0,3}Status:[ \t]*(.*?)[ \t]*\Z")
# a line a reader may take for a Status line: in a list, a quote or a heading, in any block
STATUS_ANY_RE = re.compile(r"[ \t>]*(?:(?:[-*+]|\d{1,9}[.)])[ \t]+[ \t>]*)*(?:#{1,6}[ \t]+)?Status[ \t]*:")
ATX_RE = re.compile(r" {0,3}(#{1,6})(?=[ \t]|\Z)(.*)\Z")
# a line that may render as a ###-or-deeper heading somewhere (top level, a list item, a quote, indented)
HEADINGISH_RE = re.compile(r"[ \t>]*(?:(?:[-*+]|\d{1,9}[.)])[ \t]+[ \t>]*)*#{3,6}(?:[ \t]|\Z)")
FENCE_OPEN_RE = re.compile(r"( {0,3})(`{3,}|~{3,})(.*)\Z")
FENCE_CLOSE_RE = re.compile(r" {0,3}(`{3,}|~{3,})[ \t]*\Z")
GLOSS_RES = (re.compile(r"[ \t]*[-*+][ \t]+\*\*(.+?)\*\*[ \t]*:(.*)\Z"),   # - **Term**: ...
             re.compile(r"[ \t]*[-*+][ \t]+\*\*([^*]+?):\*\*(.*)\Z"))       # - **Term:** ...
BULLET_RE = re.compile(r"[ \t]*(?:[-*+]|\d{1,9}[.)])[ \t]+")
AVOID_MARK_RE = re.compile(r"_Avoid_|\*\*Avoid\*\*|\*Avoid\*|(?<![A-Za-z])Avoid[ \t]*:")
AVOID_RE = re.compile(r"(?:_Avoid_|\*\*Avoid\*\*|\*Avoid\*|Avoid)[ \t]*:?(.*)\Z")
CODE_SPAN_RE = re.compile(r"(`+)(?:(?!\1).)+?\1(?!`)")
INLINE_COMMENT_RE = re.compile(r"<!--.*?-->")
IDENT = frozenset(b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_")
TAIL_LINES, TAIL_CHARS = 40, 2000
MAX_PLAN, MAX_RECEIPT = 2 * 1024 * 1024, 1024 * 1024
EXCLUDES = (b".factory/receipts", b".factory/runs")
MAX_DEPTH = 8
SHOW = 1000
# common look-alike letters (after NFKC and casefold) read as Latin, for the avoid-word check only
SKELETON = str.maketrans({
    "а": "a", "е": "e", "ё": "e", "о": "o", "р": "p", "с": "c", "у": "y", "х": "x", "к": "k", "м": "m", "т": "t",
    "н": "h", "в": "b", "і": "i", "ї": "i", "ј": "j", "ѕ": "s", "ԁ": "d", "ԛ": "q", "ԝ": "w", "һ": "h", "ӏ": "l",
    "ү": "y", "ɡ": "g",
    "α": "a", "ο": "o", "ρ": "p", "ν": "v", "ι": "i", "κ": "k", "χ": "x", "υ": "u", "τ": "t", "ε": "e", "ϲ": "c",
})


class Unchecked(Exception):
    pass


def esc(v, limit=SHOW):
    """One-line safe rendering: control, format (bidi), separator and unprintable characters become \\uXXXX."""
    out = []
    for c in str(v):
        if unicodedata.category(c) in ("Cc", "Cf", "Zl", "Zp", "Cs", "Co", "Cn") or not (c.isprintable() or c == " "):
            out.append("\\u%04x" % ord(c) if ord(c) <= 0xFFFF else "\\U%08x" % ord(c))
        else:
            out.append(c)
    t = "".join(out)
    return t if len(t) <= limit else t[:limit] + "..."


def say(line, file=None):
    print(esc(line), file=file or sys.stdout)


# ---------------------------------------------------------------- git and the fingerprint

def _git_env():
    env = dict(os.environ)
    for k in ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_COMMON_DIR", "GIT_NAMESPACE", "GIT_PREFIX",
              "GIT_OBJECT_DIRECTORY", "GIT_ALTERNATE_OBJECT_DIRECTORIES"):
        env.pop(k, None)
    env["GIT_CONFIG_NOSYSTEM"] = "1"
    env["GIT_OPTIONAL_LOCKS"] = "0"
    env["LC_ALL"] = "C"
    return env


def _git(root, args):
    cmd = ["git", "-c", "core.fsmonitor=false", "-c", "core.untrackedCache=false", "-c", "core.hooksPath=" + os.devnull] + args
    try:
        return subprocess.run(cmd, cwd=root, env=_git_env(), stdin=subprocess.DEVNULL,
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


def _excluded(rel):
    return any(rel == e or rel.startswith(e + b"/") for e in EXCLUDES)


def _file_digest(full, shown):
    h = hashlib.sha256()
    try:
        with open(full, "rb") as f:
            for chunk in iter(lambda: f.read(1024 * 1024), b""):
                h.update(chunk)
    except OSError as ex:
        raise Unchecked("could not read %s (%s)" % (shown, ex.strerror or ex))
    return h.hexdigest().encode("ascii")


def _collect(root, prefix, depth, out):
    """Add (path, kind, meta) for every file git lists in the repo at ROOT (read-only) to OUT; recurse into nested repos."""
    where = os.fsdecode(prefix.rstrip(b"/")) or "."
    if depth > MAX_DEPTH:
        raise Unchecked("nested repositories deeper than %d at %s" % (MAX_DEPTH, where))
    if depth:
        r = _git(root, ["rev-parse", "--show-toplevel"])
        top = r.stdout.decode("utf-8", "replace").strip()
        if r.returncode != 0 or not top or os.path.realpath(top) != os.path.realpath(root):
            raise Unchecked("could not read the nested repository %s" % where)
    r = _git(root, ["ls-files", "-z", "--cached", "--others", "--exclude-standard"])
    if r.returncode != 0:
        raise Unchecked("could not list the files in %s: %s" % (where, _err(r)))
    listed = r.stdout.split(b"\0")
    parents = set()
    for rel in listed:
        rel = rel.rstrip(b"/")
        while b"/" in rel:
            rel = rel.rsplit(b"/", 1)[0]
            parents.add(rel)
    seen = set()
    for rel in listed:
        rel = rel.rstrip(b"/")
        if not rel or rel in seen or _excluded(rel):
            continue
        seen.add(rel)
        path = prefix + rel
        shown = os.fsdecode(path)
        full = os.path.join(root, os.fsdecode(rel))
        try:
            st = os.lstat(full)
        except (FileNotFoundError, NotADirectoryError):
            out.append((path, b"deleted", b""))
            continue
        except OSError as ex:
            raise Unchecked("could not read %s (%s)" % (shown, ex.strerror or ex))
        mode = st.st_mode
        if stat.S_ISLNK(mode):
            try:
                target = os.readlink(os.fsencode(full))
            except OSError as ex:
                raise Unchecked("could not read the link %s (%s)" % (shown, ex.strerror or ex))
            out.append((path, b"link", hashlib.sha256(target).hexdigest().encode("ascii")))
        elif stat.S_ISREG(mode):
            out.append((path, b"file", (b"x:" if mode & stat.S_IXUSR else b"-:") + _file_digest(full, shown)))
        elif stat.S_ISDIR(mode):
            if os.path.lexists(os.path.join(full, ".git")):
                out.append((path, b"repo", b""))
                _collect(full, path + b"/", depth + 1, out)
                continue
            try:
                empty = not os.listdir(full)
            except OSError as ex:
                raise Unchecked("could not read %s (%s)" % (shown, ex.strerror or ex))
            if not empty and rel not in parents:
                # a submodule folder with files but no checkout: git lists nothing inside it
                raise Unchecked("%s holds files git does not list (a submodule without a checkout?)" % shown)
            out.append((path, b"dir", b"empty" if empty else b""))
        else:
            out.append((path, b"special", b""))


def fingerprint(root):
    """sha256 over every tracked, staged and untracked-not-ignored file's path, kind, exec bit and raw bytes on disk.

    Never writes the index and runs no git filter; .factory/receipts/ and .factory/runs/ are left out."""
    entries = []
    _collect(root, b"", 0, entries)
    h = hashlib.sha256()
    for path, kind, meta in sorted(entries):
        h.update(path + b"\0" + kind + b"\0" + meta + b"\n")
    return "sha256:" + h.hexdigest()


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


def cmd_text(rc):
    return shlex.join(rc["command"]) if rc else ""


def read_receipt(root, name):
    """(status, detail, receipt) with status none, unchecked, old, failed or ok (the fingerprint is still to compare)."""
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
    if not isinstance(rc, dict) or rc.get("name") != name:
        return "unchecked", "malformed receipt", None
    cmd = rc.get("command")
    if not isinstance(cmd, list) or not cmd or not all(isinstance(c, str) for c in cmd):
        return "unchecked", "malformed receipt", None
    if rc.get("version") == 1:
        return "old", "recorded by an older factory-verify (receipt version 1); record it again", rc
    if (rc.get("version") != VERSION or not isinstance(rc.get("exit"), int) or isinstance(rc.get("exit"), bool)
            or not isinstance(rc.get("fingerprint"), str)):
        return "unchecked", "malformed receipt", None
    if rc["exit"] != 0:
        return "failed", "exit %d" % rc["exit"], rc
    return "ok", "", rc


def _norm_cmd(s):
    try:
        return shlex.join(shlex.split(s))
    except ValueError:
        return s


def receipt_status(root, name, tree, expect=None):
    """(status, line, receipt) for one receipt against the current fingerprint; tree None means it could not be taken."""
    st, why, rc = read_receipt(root, name)
    if st == "none":
        return "none", "none %s" % name, None
    if st == "unchecked":
        return "unchecked", "unchecked %s: %s" % (name, why), None
    if expect is not None and cmd_text(rc) not in (expect, _norm_cmd(expect)):
        return "fail", "fail %s (recorded command was: %s)" % (name, cmd_text(rc)), rc
    if st == "old":
        return "stale", "stale %s (%s)" % (name, why), rc
    if st == "failed":
        return "failed", "failed %s (%s)" % (name, why), rc
    if tree is None:
        return "unchecked", "unchecked %s: the working tree could not be fingerprinted" % name, rc
    if rc["fingerprint"] != tree:
        return "stale", "stale %s (files changed since it ran)" % name, rc
    return "pass", "pass %s" % name, rc


def _with_cmd(line, st, rc):
    return line if not rc or st == "fail" else "%s  cmd: %s" % (line, cmd_text(rc))


def cmd_receipt_record(name, root_arg, command):
    if not NAME_RE.match(name or ""):
        say("factory-verify: invalid receipt name %r (use letters, digits, '.', '_' or '-')" % name, sys.stderr)
        return 2
    if not command:
        print("factory-verify: give the command after --", file=sys.stderr)
        return 2
    try:
        root = git_root(root_arg or os.getcwd())
        before = fingerprint(root)
        d = _receipts_dir(root, True)
    except (Unchecked, OSError) as ex:
        say("unchecked %s: %s (the command was not run)" % (name, ex), sys.stderr)
        return 2
    tail = collections.deque(maxlen=TAIL_LINES)
    try:
        p = subprocess.Popen(command, cwd=root, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    except OSError as ex:
        code = 127 if isinstance(ex, FileNotFoundError) else 126
        msg = "factory-verify: could not run %s: %s" % (command[0], ex.strerror or ex)
        say(msg, sys.stderr)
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
        "version": VERSION,
        "name": name,
        "command": list(command),
        "exit": code,
        "output_tail": list(tail),
        "fingerprint": before,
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
        say("factory-verify: could not write the receipt: %s" % ex, sys.stderr)
        return code if code else 2
    note = "" if after == before else "; files changed while it ran, so the receipt already reads stale"
    print("factory-verify: receipt %s recorded (exit %d)%s" % (name, code, note), file=sys.stderr)
    return code


def cmd_receipt_check(names, root_arg, expect=None):
    try:
        root = git_root(root_arg or os.getcwd())
    except Unchecked as ex:
        for n in names:
            say("unchecked %s: %s" % (n, ex))
        return 2
    say("root: %s" % root)
    try:
        tree = fingerprint(root)
    except Unchecked as ex:
        for n in names:
            say("unchecked %s: could not fingerprint the working tree: %s" % (n, ex))
        return 2
    ok = True
    for n in names:
        st, line, rc = receipt_status(root, n, tree, expect)
        say(_with_cmd(line, st, rc))
        ok = ok and st == "pass"
    return 0 if ok else 1


def cmd_receipt_list(root_arg):
    try:
        root = git_root(root_arg or os.getcwd())
        d = _receipts_dir(root, False)
    except Unchecked as ex:
        say("unchecked: %s" % ex)
        return 2
    names = sorted(f[:-5] for f in os.listdir(d) if f.endswith(".json")) if d else []
    names = [n for n in names if NAME_RE.match(n)]
    if not names:
        print("no receipts")
        return 0
    try:
        tree = fingerprint(root)
    except Unchecked:
        tree = None
    for n in names:
        st, _, rc = receipt_status(root, n, tree)
        ex = rc.get("exit") if rc else None
        print("%s\t%s\t%s\t%s" % (esc(n), ex if isinstance(ex, int) else "-", st, esc(cmd_text(rc)) or "-"))
    return 0


# ---------------------------------------------------------------- plans

class Line:
    """One line of a plan. state: text, fence or comment. head: the part of a text line that can start a heading or
    a Status line (cut at an HTML comment). vis: the text with HTML comments removed ('' outside text)."""
    __slots__ = ("no", "raw", "state", "head", "vis")

    def __init__(self, no, raw, state, head, vis):
        self.no, self.raw, self.state, self.head, self.vis = no, raw, state, head, vis


def _strip_spans(s):
    return CODE_SPAN_RE.sub(" ", s)


def scan(text):
    """[Line]; raises ValueError for an HTML comment that never closes."""
    lines, fence, comment_from = [], None, None
    for no, raw in enumerate(text.split("\n"), 1):
        if fence is not None:
            m = FENCE_CLOSE_RE.match(raw)
            if m and m.group(1)[0] == fence[0] and len(m.group(1)) >= fence[1]:
                fence = None
            lines.append(Line(no, raw, "fence", "", ""))
            continue
        rest, head, closing = raw, None, False
        if comment_from is not None:
            j = raw.find("-->")
            if j < 0:
                lines.append(Line(no, raw, "comment", "", ""))
                continue
            comment_from, rest, head, closing = None, raw[j + 3:], "", True
        if not closing:
            m = FENCE_OPEN_RE.match(raw)
            if m and not (m.group(2)[0] == "`" and "`" in m.group(3)):
                fence = (m.group(2)[0], len(m.group(2)))
                lines.append(Line(no, raw, "fence", "", ""))
                continue
        flat = INLINE_COMMENT_RE.sub(" ", rest)
        if "<!--" in _strip_spans(flat):
            comment_from = no
            flat = flat[:flat.find("<!--")]
        if head is None:
            head = raw if "<!--" not in raw else raw[:raw.find("<!--")]
        lines.append(Line(no, raw, "comment" if closing and not flat.strip() else "text", head, flat))
    if comment_from is not None:
        raise ValueError("an HTML comment opened on line %d never closes" % comment_from)
    return lines


def _atx(head):
    m = ATX_RE.match(head)
    if not m:
        return None
    content = re.sub(r"(?:\A|[ \t]+)#+[ \t]*\Z", "", m.group(2).strip(" \t")).strip(" \t")
    return len(m.group(1)), content


def parse_plan(text):
    """dict: lines, secs {lower-case ## heading: [Line]}, counts of ## headings, first # heading, Status lines and
    the headings under ## Scenarios as (Line, level, content)."""
    lines = scan(text)
    secs, counts, cur, first_h1, statuses, scen_heads = {}, collections.Counter(), None, None, [], []
    for ln in lines:
        if ln.state != "text":
            continue
        h = _atx(ln.head)
        if h:
            level, content = h
            if level == 1:
                if first_h1 is None:
                    first_h1 = content
                cur = None
                continue
            if level == 2:
                cur = content.lower()
                counts[cur] += 1
                secs.setdefault(cur, [])
                continue
            if cur == "scenarios":
                scen_heads.append((ln, level, content))
        elif STATUS_RE.match(ln.head):
            statuses.append(ln)
        if cur is not None:
            secs[cur].append(ln)
    return {"lines": lines, "secs": secs, "counts": counts, "first_h1": first_h1, "statuses": statuses,
            "scen_heads": scen_heads}


def is_factory_plan(p):
    return bool((p["first_h1"] or "").lower().startswith("plan:") or p["counts"].get("scenarios"))


def _glossary(lines, fails):
    """[(term, word)] from the Glossary lines; an _Avoid_ line whose entry cannot be read is a fail."""
    out, term = [], None
    for ln in lines:
        s = ln.vis
        if ln.state != "text" or not s.strip():
            continue
        m = None
        for rx in GLOSS_RES:
            m = rx.match(s)
            if m:
                break
        if m:
            term, body = m.group(1).strip().rstrip(":").strip(), m.group(2)
        elif BULLET_RE.match(s) or _atx(s):
            term, body = None, s
        else:
            body = s   # a continuation line of the last entry
        mk = AVOID_MARK_RE.search(body)
        if not mk:
            continue
        if not term:
            fails.append("glossary line %d has _Avoid_ but no '- **Term**:' entry it belongs to" % ln.no)
            continue
        a = AVOID_RE.match(body[mk.start():])
        for w in (a.group(1) if a else "").split(","):
            w = w.strip().strip("_*`").strip().rstrip(".;").strip()
            if w:
                out.append((term, w))
    return out


def _fold(s):
    return unicodedata.normalize("NFKC", s).casefold()


def _script(c):
    try:
        n = unicodedata.name(c)
    except ValueError:
        return None
    return "latin" if n.startswith("LATIN") else "cyrillic" if n.startswith("CYRILLIC") else None


def _check_test(root, arg):
    """None when the @test target is a test file inside the root that holds NAME, else the reason."""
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
    for rp in (posixpath.normpath(norm), os.path.relpath(full, rroot).replace(os.sep, "/")):
        low = rp.lower()
        if low == "docs/plans" or low.startswith("docs/plans/") or low.endswith((".md", ".txt", ".markdown")):
            return "@test path %s is a plan or text file; cite a test file" % path
    if len(name.strip()) < 3:
        return "@test name %r is too short (3 or more characters)" % name
    if not os.path.isfile(full):
        return "@test path %s does not exist" % path
    try:
        with open(full, "rb") as f:
            data = f.read(16 * 1024 * 1024)
    except OSError as ex:
        return "@test path %s is unreadable (%s)" % (path, ex.strerror or ex)
    nb = name.encode("utf-8")
    i = data.find(nb)
    while i >= 0:
        j = i + len(nb)
        if not (nb[0] in IDENT and i > 0 and data[i - 1] in IDENT) and not (nb[-1] in IDENT and j < len(data) and data[j] in IDENT):
            return None
        i = data.find(nb, i + 1)
    return "@test name %s is not in %s as a whole name" % (name, path)


class Receipts:
    """Takes the git fingerprint once, on the first @receipt a built or shipped plan names (with --receipts)."""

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
        st, line, rc = receipt_status(self.gitroot, name, self.tree)
        return st, _with_cmd(line, st, rc)


def read_plan(path):
    """(text, None) or (None, reason); CRLF and CR read as LF."""
    try:
        if os.path.isdir(path):
            return None, "is a directory"
        with open(path, "rb") as f:
            raw = f.read(MAX_PLAN + 1)
        if len(raw) > MAX_PLAN:
            return None, "larger than %d bytes" % MAX_PLAN
        text = raw.decode("utf-8")
    except OSError as ex:
        return None, "unreadable (%s)" % (ex.strerror or ex)
    except UnicodeDecodeError:
        return None, "not UTF-8"
    if text.startswith("\ufeff"):
        text = text[1:]
    return text.replace("\r\n", "\n").replace("\r", "\n"), None


def check_plan(p, root, receipts, check_receipts):
    """('pass'|'fail'|'unchecked', [reasons], [notes]) for a parsed plan."""
    fails, unchecked, notes = [], [], []
    status = None
    if not p["statuses"]:
        fails.append("no 'Status:' line")
    elif len(p["statuses"]) > 1:
        fails.append("%d 'Status:' lines (lines %s); keep exactly one" % (len(p["statuses"]), ", ".join(str(s.no) for s in p["statuses"])))
    else:
        status = STATUS_RE.match(p["statuses"][0].head).group(1)
        if status not in STATUSES:
            fails.append("Status %r is not one of %s" % (status, ", ".join(STATUSES)))
    known = set(id(s) for s in p["statuses"])
    for ln in p["lines"]:
        if id(ln) not in known and STATUS_ANY_RE.match(ln.raw):
            fails.append("line %d reads like another 'Status:' line (in a code block, comment, list, quote or heading); keep exactly one" % ln.no)
    for h in REQUIRED:
        n = p["counts"].get(h.lower(), 0)
        if n == 0:
            fails.append("missing heading '## %s'" % h)
        elif n > 1:
            fails.append("heading '## %s' appears %d times; keep exactly one" % (h, n))
    # every line that could render as a ###-or-deeper heading and carries a tag must be a scenario heading
    scen_ok = set(id(ln) for ln, level, _ in p["scen_heads"] if level == 3)
    for ln in p["lines"]:
        if id(ln) in scen_ok or not HEADINGISH_RE.match(ln.raw):
            continue
        if TAG_TOKEN_RE.search(_strip_spans(ln.raw) if ln.state == "text" else ln.raw):
            where = {"fence": "in a code block", "comment": "in an HTML comment"}.get(
                ln.state, "that is not a '### ' heading under '## Scenarios'")
            fails.append("line %d: a heading with an evidence tag %s; only '### ' scenario headings under '## Scenarios' carry tags" % (ln.no, where))
    nscen = 0
    for ln, level, content in p["scen_heads"]:
        if level != 3:
            continue
        nscen += 1
        head = " " + content
        label = "scenario '%s' (line %d)" % (TAG_SPAN_RE.sub("", head).strip()[:80], ln.no)
        tags = len(TAG_TOKEN_RE.findall(_strip_spans(head)))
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
                if not check_receipts:
                    if not notes:
                        notes.append("receipts not checked (use --receipts)")
                else:
                    st, line = receipts.status(name)
                    if st != "pass":
                        (unchecked if st == "unchecked" else fails).append("%s: receipt %s" % (label, line))
    if p["counts"].get("scenarios") and nscen == 0:
        fails.append("no scenarios ('### ' headings under '## Scenarios')")
    scen = p["secs"].get("scenarios", [])
    body = "\n".join(CODE_SPAN_RE.sub(" ", TAG_SPAN_RE.sub(" ", ln.vis)) for ln in scen if ln.state == "text")
    folded = _fold(body)
    mixed = []
    for word in re.findall(r"\w+", folded):
        if len(set(_script(c) for c in word) - {None}) > 1 and word not in mixed:
            mixed.append(word)
            fails.append("Scenarios use %r, which mixes Latin and Cyrillic letters" % word)
    skel = folded.translate(SKELETON)
    for term, w in _glossary(p["secs"].get("glossary", []), fails):
        fw = _fold(w).translate(SKELETON)
        pat = r"(?<!\w)" + r"\s+".join(re.escape(x) for x in fw.split()) + r"(?!\w)"
        if re.search(pat, skel):
            fails.append("Scenarios use %r, which the glossary entry %s says to avoid" % (w, term))
    if fails:
        return "fail", fails, notes
    if unchecked:
        return "unchecked", unchecked, notes
    return "pass", [], notes


def _walk_plans(root):
    found = []
    for d, dirs, files in os.walk(os.path.join(root, "docs", "plans")):
        dirs.sort()
        found.extend(os.path.join(d, f) for f in files if f.endswith(".md"))
    return sorted(found)


def cmd_plan_check(files, root_arg, check_receipts=False):
    if root_arg:
        root = os.path.abspath(root_arg)
    else:
        try:
            root = git_root(os.getcwd())
        except Unchecked:
            root = os.getcwd()
    explicit = bool(files)
    if explicit:
        shown = list(files)
    else:
        files = _walk_plans(root)
        if not files:
            print("no plans")
            return 0
        shown = [os.path.relpath(f, root) for f in files]
    receipts = Receipts(root)
    anyfail = anyunch = False
    for f, s in zip(files, shown):
        text, why = read_plan(f)
        if text is None:
            say("unchecked %s: %s" % (s, why))
            anyunch = True
            continue
        try:
            p = parse_plan(text)
        except ValueError as ex:
            say("fail %s: %s" % (s, ex))
            anyfail = True
            continue
        if not explicit and not is_factory_plan(p):
            say("skip %s: not a factory plan" % s)
            continue
        st, why, notes = check_plan(p, root, receipts, check_receipts)
        if st == "pass":
            say("pass %s" % s)
        for w in why:
            say("%s %s: %s" % (st, s, w))
        for n in notes:
            say("note %s: %s" % (s, n))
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
    pc = sub.add_parser("plan-check", help="check plan files (default: the factory plans under docs/plans/)")
    pc.add_argument("--root", help="repo root (default: the git top level, else the current folder)")
    pc.add_argument("--receipts", action="store_true", help="also check the @receipt tags of built and shipped plans")
    pc.add_argument("plans", nargs="*", metavar="PLAN.md")
    rp = sub.add_parser("receipt", help="record, check or list evidence receipts in .factory/receipts/")
    rs = rp.add_subparsers(dest="rcmd")
    rr = rs.add_parser("record", help="run CMD (after --, no shell) in the repo root and record a receipt")
    rr.add_argument("--name", required=True)
    rr.add_argument("--root", help="a folder in the git repo (default: the current folder)")
    rc = rs.add_parser("check", help="check receipts against the current files")
    rc.add_argument("--root", help="a folder in the git repo (default: the current folder)")
    rc.add_argument("--expect-cmd", metavar="CMD", help="fail unless the recorded command, shell-joined, is CMD")
    rc.add_argument("names", nargs="+", metavar="NAME")
    rl = rs.add_parser("list", help="list receipts: name, exit, status, command")
    rl.add_argument("--root", help="a folder in the git repo (default: the current folder)")
    a = ap.parse_args(argv)
    if command is not None and not (a.cmd == "receipt" and a.rcmd == "record"):
        ap.error("'--' is only for receipt record")
    if a.cmd == "plan-check":
        return cmd_plan_check(a.plans, a.root, a.receipts)
    if a.cmd == "receipt" and a.rcmd == "record":
        return cmd_receipt_record(a.name, a.root, command or [])
    if a.cmd == "receipt" and a.rcmd == "check":
        return cmd_receipt_check(a.names, a.root, a.expect_cmd)
    if a.cmd == "receipt" and a.rcmd == "list":
        return cmd_receipt_list(a.root)
    (rp if a.cmd == "receipt" else ap).print_help(sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
