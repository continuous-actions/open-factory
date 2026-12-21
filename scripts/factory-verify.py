#!/usr/bin/env python3
"""Plan checks and evidence receipts (see docs/verification.md).

Usage: python3 -I scripts/factory-verify.py plan-check [--root DIR] [--receipts] [PLAN.md ...]
       python3 -I scripts/factory-verify.py receipt record --name NAME [--root DIR] -- CMD [ARGS...]
       python3 -I scripts/factory-verify.py receipt check [--root DIR] [--expect-cmd "CMD STRING"] NAME [NAME ...]
       python3 -I scripts/factory-verify.py receipt list [--root DIR]

Project root (--root DIR, else found the way scripts/factory-check.sh finds it): walking up from the current folder
to the git top level, the first folder that is the kit's own parent or holds scripts/factory-check.sh or
scripts/factory-verify.py; none found: the git top level; outside a git repo: the current folder. The project root is
where `receipt record` runs CMD, where receipts live (.factory/receipts/), where plan-check finds docs/plans/ and
resolves @test paths. The git top level is used only to list the files of the fingerprint, so a kit installed in a
sub-folder of a bigger repo (mono/svc) works from svc and its sub-folders.

plan-check reads plan files and checks their shape. With no PLAN.md it reads every *.md and *.markdown (any case)
under docs/plans/ (sub-folders and hidden files included) and prints `skip PATH: not a factory plan` for a file with
no Scenarios heading (in any form: ATX at any level, in a list or quote, HTML or setext) and no heading-like line with
an evidence tag; a `# Plan:` title alone does not opt in. When such a file fails, its first failure says why it was
checked (`checked as a factory plan (Scenarios heading at line N; move the file out of docs/plans to skip it): ...`).
A file named on the command line is always checked. When docs, docs/plans or anything under it is a symlink, it fails
(`fail docs/plans: ...`) and reads nothing.
A plan holds plain Markdown in a strict line grammar. A leading BOM is dropped and CRLF reads as LF; a lone CR,
U+2028, U+2029 or U+0085 is read as a line break (so the other checks see those lines) and fails. A format character
(Unicode category Cf: zero-width, bidi, soft hyphen, a BOM past the start) or a control character other than tab fails
outside code spans and fences. Fences (``` or ~~~) and headings (# to ######) start at column 0: one indented, or
after list or quote markers, fails, tagged or not (a fence's closing line too). Under `## Scenarios` (to the next
`## ` heading) only three kinds of line are allowed: blank, a `### ` scenario heading, and a prose line starting at
column 0 with a letter (after NFKC), a digit not followed by `.` or `)`, a backtick (not a fence) or emphasis (`*` or
`_`, not a list marker or thematic break); anything else (indented lines, list items, quotes, tables, HTML or
comments, fences, setext underlines, other heading levels, link reference definitions) fails naming the line, and each
scenario needs at least one prose line. It also fails on constructs a renderer and this checker could read
differently: raw HTML (a line or an inline tag outside code spans, autolinks like <https://x> excepted), `<!--` or
`-->` that is not part of a whole-line comment (an opener starting its line, a closer ending its line), link reference
definitions, setext heading underlines (a line of only - or = right under text), character references (&amp;, &#64;
...) outside code spans, and the look-alikes &#64;, &#x40;, &commat;, U+FF20 and U+FE6B for @ anywhere.
A plan needs exactly one line `Status: VALUE` (draft, ready, built or shipped; one space, nothing after) at column 0,
before the first `## ` heading and as its own paragraph: a blank line (or the `# ` title) right before it and a blank
line (or the end) right after it. Any other line that reads like a Status label (**Status:**, Status :, _Status_:,
# Status, | Status |, in a code block, comment, list, quote or table; compared after NFKC, case folding, dropping
format characters and reading common Cyrillic and Greek look-alike letters as Latin; a `- **Status**:` entry under
## Glossary excepted) fails. It needs each of the headings Goal, Glossary, Scenarios and Out of scope exactly once,
and exactly one evidence tag at the end of each scenario heading (### under ## Scenarios): @planned,
@test(PATH::NAME), @receipt(NAME) or @refuted(REASON). A tag must follow whitespace (ops@test.example is not a tag).
Any other heading-like line (# to ######, also in a code block, an HTML comment, a list or a quote) that carries a tag
fails. A fence is ``` or ~~~ of 3 or more (a backtick fence's info has no backtick), closed by the same character at
least as long.
@test needs PATH (relative to the project root, inside it, not under docs/plans/ and not a .md or .txt file) to exist
and hold NAME (3 or more characters) with identifier boundaries: where NAME starts or ends with a letter, digit or _,
the character next to it must not be one. A match anywhere in the file counts, a comment included: it shows the test
is named there, not that it runs. A built or shipped plan may keep no @planned scenario. Words a glossary entry
(`- **Term**: ...` or `- **Term:** ...`) lists after _Avoid_: (any case, also **Avoid**: or Avoid:; items split
on , and ;, quotes and backticks around them dropped) must not appear in the scenarios, nor their plurals with s or es
(compared after NFKC and case folding, with common Cyrillic and Greek look-alike letters read as Latin; tags, `code`,
fences and comments are not read); an empty _Avoid_ item fails, an _Avoid_ line with no entry it belongs to fails, and
so does a scenario word mixing Latin and Cyrillic letters. @receipt tags are not checked by default (a
`note PATH: receipts not checked (use --receipts)` line says so for a built or shipped plan that cites one): receipts
are local and gitignored, so CI and fresh clones have none, and the gate records the `check` receipt itself.
--receipts checks them: none, failed or stale fails, unchecked is unchecked, and each that passes prints
`pass PATH: receipt NAME ok  cmd: COMMAND`.
Per file it prints `pass PATH`, `fail PATH: reason`, `unchecked PATH: reason` or `skip PATH: not a factory plan`.
Exit 0 all pass, 1 any fail, 2 any unchecked and no fail.

A receipt is a JSON record of one command run: .factory/receipts/NAME.json under the project root with the command,
its exit code, the last 40 lines of its output and a fingerprint of the working tree. The fingerprint is a sha256 over
every file git lists in the repo at the git top level as tracked, staged or untracked-and-not-ignored (`git ls-files
--cached --others --exclude-standard`, read-only): path, kind, the owner-execute bit and the bytes on disk read raw
(no git filters, so line-ending, clean-filter, ident and fileMode settings change nothing; a symlink counts by its
target text, not what it points to; a tracked file that is gone counts as deleted), and the index is compared with
HEAD: when anything is staged away from HEAD with content (or mode, or submodule commit) other than what is on disk,
including a staged deletion of a file still on disk, or the index holds a merge conflict, the fingerprint is
unchecked, because a commit would ship bytes no check ran on (record refuses to run; check never passes). An ordinary
unstaged edit, staging the checked bytes and committing them leave the fingerprint alone. Every git call runs with core.ignorecase=false,
so a repo setting cannot hide an untracked file that differs from a tracked one only in case. Submodules and untracked nested
repos are fingerprinted recursively, honouring only their .gitignore files (their own info/exclude and
core.excludesFile are not read). The result is unchecked when a repo cannot be read, when a nested repo shares its
git folder with the parent or another repo here, past 200000 listed files, or when one file is over 512 MiB.
.factory/receipts/ and .factory/runs/ (at the top level and in the project root) are left out, and so are ignored
files (an edit to a gitignored file does not make a receipt stale). `receipt record` runs CMD (no shell) in the
project root, streams its output and exits with its exit code. `receipt check` prints `root: DIR` (and `git: DIR`
when the git top level differs), then per name `pass NAME`, `failed NAME (exit N)`, `stale NAME (files changed since
it ran)`, `none NAME`, `unchecked NAME: reason` or, with --expect-cmd when the recorded command (shell-joined)
differs, `fail NAME (recorded command was: ...)`; each line with a receipt ends `  cmd: COMMAND`. Exit 0 when all
pass; 1 if any is failed, stale, none or fails --expect-cmd; else 2 if any is unchecked (also outside a git
repository, or when the tree cannot be fingerprinted). `receipt list` prints name, exit, status and command per
receipt. A receipt from an older version of this script (receipt version 1 or 2) reads stale. A receipt guards against quoting a stale green
run; it is not tamper-proof.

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

VERSION = 3
STATUSES = ("draft", "ready", "built", "shipped")
DONE = ("built", "shipped")
REQUIRED = ("Goal", "Glossary", "Scenarios", "Out of scope")
NAME_RE = re.compile(r"[A-Za-z0-9._-]{1,100}\Z")
TAG_TOKEN_RE = re.compile(r"(?<!\S)@(?:planned|test|receipt|refuted)(?![A-Za-z0-9_])")
END_TAG_RE = re.compile(r"(?<!\S)@(planned|test|receipt|refuted)(?:\((.*)\))?[ \t]*\Z")
TAG_SPAN_RE = re.compile(r"(?<!\S)@(?:planned|test|receipt|refuted)(?:\([^\n]*\))?")
STATUS_RE = re.compile(r"Status:[ \t]*(.*?)[ \t]*\Z")
STATUS_EXACT_RE = re.compile(r"Status: (draft|ready|built|shipped)\Z")
# a Status label after its leading | # - > * _ [ and whitespace are removed: Status: or a table cell | Status |
STATUS_LABEL_RE = re.compile(r"status[*_\] \t]*[:|]")
# list markers, quote markers and indentation before a block (stripped repeatedly)
CONTAINERS_RE = re.compile(r"[ \t]*(?:(?:[-+*]|\d{1,9}[.)]|>)[ \t]*)*")
THEMATIC_RE = re.compile(r" {0,3}([-*_])(?:[ \t]*\1){2,}[ \t]*\Z")
ODD_BREAK_RE = re.compile("[\r\u2028\u2029\x85]")
# a line a reader may take for a Status line: in a list, a quote or a heading, in any block
# a line a reader may take for a Status label, in any form: in a list, quote or heading, emphasised, bracketed, with a
# space before the colon or no colon at all (matched after NFKC and case folding, so fullwidth letters count too)
STATUS_ANY_RE = re.compile(r"[ \t>]*(?:(?:[-*+]|\d{1,9}[.)])[ \t]+[ \t>]*)*[#*_~`\[(|\\ \t]*status[*_~`\])|\\ \t]*(?::|\Z)")
# container prefix: blockquote markers, list markers, indentation
CONTAINER = r"[ \t>]*(?:(?:[-*+]|\d{1,9}[.)])[ \t]+[ \t>]*)*"
LINKDEF_RE = re.compile(CONTAINER + r"\[(?:[^\]\\]|\\.)+\]:")
OPEN_BRACKET_RE = re.compile(CONTAINER + r"\[(?:[^\]\\]|\\.)*\Z")
SETEXT_RE = re.compile(r"[ \t>]*(?:=+|-+|(?:[=-][ \t]*){2,})[ \t]*\Z")
AT_LOOKALIKE_RE = re.compile(r"&#0*64;|&#[xX]0*40;|&commat;|\uff20|\ufe6b", re.I)
ENTITY_RE = re.compile(r"&(?:#[0-9]{1,9}|#[xX][0-9A-Fa-f]{1,8}|[A-Za-z][A-Za-z0-9]{0,47});")
AUTOLINK_RE = re.compile(r"<(?:[A-Za-z][A-Za-z0-9+.-]{1,31}:[^\x00-\x20<>]*|[A-Za-z0-9.!#$%&'*+/=?^_`{|}~-]+@[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?)*)>")
SCEN_HEAD_RES = (re.compile(CONTAINER + r"#{1,6}[ \t]+scenarios[ \t#]*\Z"),
                 re.compile(r"<h[1-6](?:[ \t][^>]*)?>[ \t]*scenarios[ \t]*(?:</h[1-6]>.*)?\Z"))
ATX_RE = re.compile(r" {0,3}(#{1,6})(?=[ \t]|\Z)(.*)\Z")
# a line that may render as a heading (any level) somewhere (top level, a list item, a quote, indented)
HEADINGISH_RE = re.compile(r"[ \t>]*(?:(?:[-*+]|\d{1,9}[.)])[ \t]+[ \t>]*)*#{1,6}(?:[ \t]|\Z)")
FENCE_OPEN_RE = re.compile(r"( {0,3})(`{3,}|~{3,})(.*)\Z")
FENCE_CLOSE_RE = re.compile(r" {0,3}(`{3,}|~{3,})[ \t]*\Z")
GLOSS_RES = (re.compile(r"[ \t]*[-*+][ \t]+\*\*(.+?)\*\*[ \t]*:(.*)\Z"),   # - **Term**: ...
             re.compile(r"[ \t]*[-*+][ \t]+\*\*([^*]+?):\*\*(.*)\Z"))       # - **Term:** ...
BULLET_RE = re.compile(r"[ \t]*(?:[-*+]|\d{1,9}[.)])[ \t]+")
AVOID_MARK_RE = re.compile(r"_avoid_|\*\*avoid\*\*|\*avoid\*|(?<![A-Za-z])avoid[ \t]*:", re.I)
AVOID_RE = re.compile(r"(?:_avoid_|\*\*avoid\*\*|\*avoid\*|avoid)[ \t]*:?(.*)\Z", re.I)
AVOID_WRAP = " \t_*`\"'\u201c\u201d\u2018\u2019\u00ab\u00bb"
CODE_SPAN_RE = re.compile(r"(`+)(?:(?!\1).)+?\1(?!`)")
INLINE_COMMENT_RE = re.compile(r"<!--.*?-->")
IDENT = frozenset(b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_")
TAIL_LINES, TAIL_CHARS = 40, 2000
MAX_PLAN, MAX_RECEIPT = 2 * 1024 * 1024, 1024 * 1024
EXCLUDES = (b".factory/receipts", b".factory/runs")
MAX_DEPTH = 8
MAX_ENTRIES = 200000
MAX_FILE = 512 * 1024 * 1024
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
    cmd = ["git", "-c", "core.fsmonitor=false", "-c", "core.untrackedCache=false", "-c", "core.ignorecase=false",
           "-c", "core.hooksPath=" + os.devnull] + args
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


def project_root(start=None):
    """The project root, chosen as scripts/factory-check.sh chooses it: walking up from START (default: the current
    folder) to the git top level, the first folder that is the kit's own parent or holds scripts/factory-check.sh or
    scripts/factory-verify.py; none: the git top level. Outside a git repo, or when START is not physically inside
    the top level, START itself."""
    cwd = os.path.realpath(start or os.getcwd())
    try:
        top = os.path.realpath(git_root(cwd))
    except Unchecked:
        return cwd
    if cwd != top and not cwd.startswith(top.rstrip(os.sep) + os.sep):
        return cwd
    kit = os.path.dirname(os.path.dirname(os.path.realpath(__file__)))
    wd = cwd
    while True:
        if wd == kit or any(os.path.isfile(os.path.join(wd, "scripts", f)) for f in ("factory-check.sh", "factory-verify.py")):
            return wd
        up = os.path.dirname(wd)
        if wd == top or up == wd:
            return top
        wd = up


def _excluded(rel, extra=()):
    return any(rel == e or rel.startswith(e + b"/") for e in EXCLUDES + tuple(extra))


def _file_digest(full, shown):
    h = hashlib.sha256()
    try:
        with open(full, "rb") as f:
            for chunk in iter(lambda: f.read(1024 * 1024), b""):
                h.update(chunk)
    except OSError as ex:
        raise Unchecked("could not read %s (%s)" % (shown, ex.strerror or ex))
    return h.hexdigest().encode("ascii")


class _Walk:
    """State shared across nested repositories: git folders seen, entries listed, paths excluded from the top."""

    def __init__(self, extra):
        self.seen, self.count, self.extra = set(), 0, tuple(extra)


def _common_dir(root, where):
    r = _git(root, ["rev-parse", "--git-common-dir"])
    out = r.stdout.decode("utf-8", "replace").strip()
    if r.returncode != 0 or not out:
        raise Unchecked("could not read the repository %s: %s" % (where, _err(r)))
    return os.path.realpath(os.path.join(root, out))


def _staged_matches_disk(root, rel, meta, prefix):
    """True when the index entry META (mode, blob id, stage) for REL holds exactly what is on disk, so staging or
    committing unchanged content leaves the fingerprint alone, while a staged copy that differs from the file on
    disk (it would be committed in place of what was checked) changes it. Submodule entries are left to the walk."""
    parts = meta.split()
    if len(parts) != 3:
        return False
    mode, oid, stage = parts
    if stage != b"0":
        return False
    if mode == b"160000":
        r = _git(os.path.join(root, os.fsdecode(rel)), ["rev-parse", "-q", "--verify", "HEAD"])
        return r.returncode == 0 and r.stdout.strip() == oid
    full = os.path.join(root, os.fsdecode(rel))
    try:
        st = os.lstat(full)
        if mode == b"120000":
            if not stat.S_ISLNK(st.st_mode):
                return False
            data = os.readlink(os.fsencode(full))
        else:
            if not stat.S_ISREG(st.st_mode) or bool(st.st_mode & stat.S_IXUSR) != (mode == b"100755"):
                return False
            if st.st_size > MAX_FILE:
                raise Unchecked("%s is larger than %d MiB" % (os.fsdecode(prefix + rel), MAX_FILE // (1024 * 1024)))
            with open(full, "rb") as f:
                data = f.read()
    except OSError:
        return False
    algo = {40: hashlib.sha1, 64: hashlib.sha256}.get(len(oid))
    if algo is None:
        return False
    return algo(b"blob %d\0" % len(data) + data).hexdigest().encode("ascii") == oid


def _collect(root, prefix, depth, out, walk):
    """Add (path, kind, meta) for every file git lists in the repo at ROOT (read-only) to OUT; recurse into nested repos."""
    where = os.fsdecode(prefix.rstrip(b"/")) or "."
    if depth > MAX_DEPTH:
        raise Unchecked("nested repositories deeper than %d at %s" % (MAX_DEPTH, where))
    if depth:
        r = _git(root, ["rev-parse", "--show-toplevel"])
        top = r.stdout.decode("utf-8", "replace").strip()
        if r.returncode != 0 or not top or os.path.realpath(top) != os.path.realpath(root):
            raise Unchecked("could not read the nested repository %s" % where)
    common = _common_dir(root, where)
    if common in walk.seen:
        raise Unchecked("the nested repository %s shares its git folder with another repository here" % where)
    walk.seen.add(common)
    if depth:
        # a nested repo's own info/exclude and core.excludesFile could hide its files: only .gitignore files count
        args = ["-c", "core.excludesFile=" + os.devnull, "ls-files", "-z", "--cached", "--others",
                "--exclude-per-directory=.gitignore"]
    else:
        args = ["ls-files", "-z", "--cached", "--others", "--exclude-standard"]
    r = _git(root, args)
    if r.returncode != 0:
        raise Unchecked("could not list the files in %s: %s" % (where, _err(r)))
    listed = r.stdout.split(b"\0")
    # the index (staged content): mode, blob id and stage of every entry, so staging other content than is on disk
    # changes the fingerprint
    r = _git(root, ["ls-files", "-s", "-z"])
    if r.returncode != 0:
        raise Unchecked("could not read the index of %s: %s" % (where, _err(r)))
    staged = [e for e in r.stdout.split(b"\0") if e]
    walk.count += len(listed) + len(staged)
    if walk.count > MAX_ENTRIES:
        raise Unchecked("more than %d files to fingerprint" % MAX_ENTRIES)
    # only entries staged away from HEAD matter: an ordinary unstaged edit (index equals HEAD) is what the check ran
    # on and what `git add` would stage, so it must not count, and staging or committing it must not either
    r = _git(root, ["rev-parse", "-q", "--verify", "HEAD^{tree}"])
    if r.returncode == 0:
        r = _git(root, ["diff-index", "--cached", "-z", "--name-only", "--no-renames", "HEAD"])
        if r.returncode != 0:
            raise Unchecked("could not compare the index of %s with HEAD: %s" % (where, _err(r)))
        moved = set(x for x in r.stdout.split(b"\0") if x)
        moved_all = set(moved)
    else:
        moved = None  # no commit yet: every staged entry is staged away from HEAD
    for e in staged:
        meta, tab, rel = e.partition(b"\t")
        if not tab:
            raise Unchecked("could not read the index of %s" % where)
        if _excluded(rel) or (not depth and _excluded(rel, walk.extra)):
            continue
        conflict = meta.split()[-1:] != [b"0"]
        if conflict:
            raise Unchecked("%s has a merge conflict in the index; resolve it first" % os.fsdecode(prefix + rel))
        if moved is not None:
            moved.discard(rel)
            if rel not in moved_all:
                continue
        if not _staged_matches_disk(root, rel, meta, prefix):
            raise Unchecked("the staged copy of %s differs from the file on disk, so a commit would ship bytes no "
                            "check ran on; stage or restore it, then record again" % os.fsdecode(prefix + rel))
    # paths staged for deletion (no index entry left) while the file is still on disk
    for rel in sorted(moved or ()):
        if _excluded(rel) or (not depth and _excluded(rel, walk.extra)):
            continue
        if os.path.lexists(os.path.join(root, os.fsdecode(rel))):
            raise Unchecked("%s is staged for deletion but still on disk, so a commit would ship something no check "
                            "ran on; stage or restore it, then record again" % os.fsdecode(prefix + rel))
    parents = set()
    for rel in listed:
        rel = rel.rstrip(b"/")
        while b"/" in rel:
            rel = rel.rsplit(b"/", 1)[0]
            parents.add(rel)
    seen = set()
    for rel in listed:
        rel = rel.rstrip(b"/")
        if not rel or rel in seen or _excluded(rel) or (not depth and _excluded(rel, walk.extra)):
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
            if st.st_size > MAX_FILE:
                raise Unchecked("%s is larger than %d MiB" % (shown, MAX_FILE // (1024 * 1024)))
            out.append((path, b"file", (b"x:" if mode & stat.S_IXUSR else b"-:") + _file_digest(full, shown)))
        elif stat.S_ISDIR(mode):
            if os.path.lexists(os.path.join(full, ".git")):
                out.append((path, b"repo", b""))
                _collect(full, path + b"/", depth + 1, out, walk)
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


def fingerprint(gitroot, project=None):
    """sha256 over every tracked, staged and untracked-not-ignored file's path, kind, exec bit and raw bytes on disk
    in the repo at GITROOT. Never writes the index and runs no git filter; .factory/receipts/ and .factory/runs/ (at
    the top and in PROJECT, the project root) are left out."""
    extra = []
    if project:
        rel = os.path.relpath(os.path.realpath(project), os.path.realpath(gitroot))
        if rel != "." and not rel.startswith(".."):
            pre = os.fsencode(rel.replace(os.sep, "/"))
            extra = [pre + b"/" + e for e in EXCLUDES]
    entries = []
    _collect(gitroot, b"", 0, entries, _Walk(extra))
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
    if rc.get("version") in (1, 2):
        return "old", "recorded by an older factory-verify (receipt version %d); record it again" % rc["version"], rc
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
        root = os.path.abspath(root_arg) if root_arg else project_root()
        gtop = git_root(root)
        before = fingerprint(gtop, root)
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
        after = fingerprint(gtop, root)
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


def _roots(root_arg):
    """(project root, git top level); raises Unchecked outside a git repo."""
    root = os.path.abspath(root_arg) if root_arg else project_root()
    return root, git_root(root)


def cmd_receipt_check(names, root_arg, expect=None):
    """Exit 1 if any receipt is failed, stale, none or fails --expect-cmd; else 2 if any is unchecked; else 0."""
    try:
        root, gtop = _roots(root_arg)
    except Unchecked as ex:
        for n in names:
            say("unchecked %s: %s" % (n, ex))
        return 2
    say("root: %s" % root)
    if os.path.realpath(gtop) != os.path.realpath(root):
        say("git: %s" % gtop)
    try:
        tree = fingerprint(gtop, root)
    except Unchecked as ex:
        tree, why = None, str(ex)
    anyfail = anyunch = False
    for n in names:
        st, line, rc = receipt_status(root, n, tree, expect)
        if tree is None and st == "unchecked" and rc is not None:
            line = "unchecked %s: could not fingerprint the working tree: %s" % (n, why)
        say(_with_cmd(line, st, rc))
        anyfail = anyfail or st not in ("pass", "unchecked")
        anyunch = anyunch or st == "unchecked"
    return 1 if anyfail else 2 if anyunch else 0


def cmd_receipt_list(root_arg):
    try:
        root, gtop = _roots(root_arg)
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
        tree = fingerprint(gtop, root)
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


def _inline_bad(s):
    """The first raw-HTML tag or character reference outside code spans on one line, as text, else None.

    Reads left to right like CommonMark: a backslash escapes the next character, a run of backticks opens a code span
    only when a run of the same length closes it on this line, and whichever starts first wins."""
    i, n = 0, len(s)
    while i < n:
        c = s[i]
        if c == "\\":
            i += 2
            continue
        if c == "`":
            j = i
            while j < n and s[j] == "`":
                j += 1
            k, end = j, -1
            while k < n:
                if s[k] == "`":
                    m = k
                    while m < n and s[m] == "`":
                        m += 1
                    if m - k == j - i:
                        end = m
                        break
                    k = m
                else:
                    k += 1
            i = end if end >= 0 else j
            continue
        if c == "<" and i + 1 < n and (s[i + 1].isalpha() or s[i + 1] in "/!?") and not s.startswith("<!--", i):
            m = AUTOLINK_RE.match(s, i)
            if m:
                i = m.end()
                continue
            return "raw HTML %r" % s[i:i + 20]
        if c == "&":
            m = ENTITY_RE.match(s, i)
            if m and not AT_LOOKALIKE_RE.fullmatch(m.group(0)):
                return "the character reference %s" % m.group(0)
        i += 1
    return None


def grammar(text):
    """Reasons a plan uses a construct it has no need for and that a renderer and this checker may read differently:
    raw HTML, an HTML comment that is not whole lines, a link reference definition, a setext heading underline, a
    character reference or look-alike for @, or a tagged heading that is not a scenario heading (checked elsewhere)."""
    out, fence, comment, prev_para, bracket = [], None, None, False, None
    for no, raw in enumerate(text.split("\n"), 1):
        if len(out) >= 20:
            out.append("more problems not shown")
            break
        if AT_LOOKALIKE_RE.search(raw):
            out.append("line %d: a character reference or look-alike for '@' (write a plain @, or leave it out)" % no)
        if fence is not None:
            m = FENCE_CLOSE_RE.match(raw)
            if m and m.group(1)[0] == fence[0] and len(m.group(1)) >= fence[1]:
                fence = None
            prev_para = False
            continue
        if comment is not None:
            k = raw.find("-->")
            if k < 0:
                if "<!--" in raw:
                    out.append("line %d: '<!--' inside an HTML comment" % no)
            else:
                comment = None
                if raw.rstrip(" \t") != raw[:k + 3] or "<!--" in raw:
                    out.append("line %d: an HTML comment must end its line ('-->' last, nothing after it)" % no)
            prev_para = False
            continue
        stripped = raw.strip(" \t")
        if not stripped:
            prev_para, bracket = False, None
            continue
        m = FENCE_OPEN_RE.match(raw)
        if m and not (m.group(2)[0] == "`" and "`" in m.group(3)):
            fence, prev_para, bracket = (m.group(2)[0], len(m.group(2))), False, None
            continue
        indent = len(raw) - len(raw.lstrip(" "))
        if raw.startswith("<!--", indent) and indent <= 3:
            k0, k = raw.find("-->", indent + 2), raw.find("-->", indent + 4)
            if 0 <= k0 < indent + 4:
                out.append("line %d: '<!-->' or '<!--->' (renderers disagree on where it ends); write '<!-- text -->'" % no)
            elif "<!--" in raw[indent + 4:]:
                out.append("line %d: two HTML comments on one line" % no)
            elif k < 0:
                comment = no
            elif raw.rstrip(" \t") != raw[:k + 3]:
                out.append("line %d: text after an HTML comment on the same line (a comment must be whole lines)" % no)
            prev_para = False
            continue
        if "<!--" in raw or "-->" in raw:
            out.append("line %d: '<!--' or '-->' that is not part of a whole-line HTML comment" % no)
        if SETEXT_RE.match(raw) and prev_para:
            out.append("line %d: a line of only '-' or '=' right under text turns that text into a heading; "
                       "leave a blank line before a rule, and write headings with #" % no)
        if LINKDEF_RE.match(raw):
            out.append("line %d: a link reference definition (it renders nothing); write the link inline" % no)
        elif bracket is not None and "]:" in raw:
            out.append("line %d: a link reference definition (it renders nothing); write the link inline" % bracket)
        if OPEN_BRACKET_RE.match(raw):
            bracket = no
        bad = _inline_bad(raw)
        if bad:
            out.append("line %d: %s; a plan holds no raw HTML or character references (put code in backticks)" % (no, bad))
        prev_para = not (_atx(raw) or SETEXT_RE.match(raw))
    if comment is not None:
        out.append("an HTML comment opened on line %d never closes" % comment)
    return out


def _code_mask(s):
    """S with the contents of its code spans blanked, read left to right as _inline_bad reads it."""
    out, i, n = list(s), 0, len(s)
    while i < n:
        c = s[i]
        if c == "\\":
            i += 2
            continue
        if c == "`":
            j = i
            while j < n and s[j] == "`":
                j += 1
            k, end = j, -1
            while k < n:
                if s[k] == "`":
                    m = k
                    while m < n and s[m] == "`":
                        m += 1
                    if m - k == j - i:
                        end = m
                        break
                    k = m
                else:
                    k += 1
            if end >= 0:
                for x in range(j, end - (j - i)):
                    out[x] = " "
                i = end
            else:
                i = j
            continue
        i += 1
    return "".join(out)


def _uncontain(raw):
    """RAW without its leading list markers, quote markers and indentation."""
    m = CONTAINERS_RE.match(raw)
    return raw[m.end():] if m else raw


def _kind(raw):
    """A short name for a line that is not allowed under ## Scenarios."""
    core = raw.lstrip(" \t")
    if raw[:1] in " \t":
        return "an indented line"
    if THEMATIC_RE.match(raw):
        return "a thematic break (---, ***, ___)"
    if core[:1] == ">":
        return "a quote"
    if re.match(r"(?:[-+*]|\d{1,9}[.)])(?:[ \t]|\Z)", core):
        return "a list item"
    if re.match(r"\d+[.)]", core):
        return "a line starting like a numbered list item"
    if core[:1] == "|" or re.match(r":?-+:?[ \t]*\|", core):
        return "a table row"
    if core[:1] == "<":
        return "HTML"
    if core[:3] in ("```", "~~~"):
        return "a code fence"
    if SETEXT_RE.match(core):
        return "a setext heading underline"
    if core[:1] == "[":
        return "a line starting with '[' (a link reference definition or footnote)"
    if core[:1] == "#":
        return "a line starting with '#'"
    return "a line that is not a '### ' heading or a prose line"


def _prose(raw):
    """True for a plain prose line under ## Scenarios: column 0, starting with a letter (after NFKC), a digit not
    followed by '.' or ')', a backtick (not a fence) or emphasis (* or _, not a list marker or thematic break)."""
    if not raw or raw[0] in " \t" or THEMATIC_RE.match(raw):
        return False
    c = unicodedata.normalize("NFKC", raw)[:1]
    if c.isalpha():
        return True
    if c.isdigit():
        return not re.match(r"\d+[.)]", unicodedata.normalize("NFKC", raw))
    if c == "`":
        return not raw.startswith("```")
    if c == "*":
        return not re.match(r"\*(?:[ \t]|\Z)", raw)
    return c == "_"


def strict(p):
    """Reasons the plan breaks the strict line grammar: format or control characters outside code, a fence or a
    heading that does not start at column 0 or sits in a list or quote, and anything under ## Scenarios that is not a
    blank line, a '### ' scenario heading or a plain prose line (each scenario needs at least one prose line)."""
    out, flagged, openers = [], set(), set()

    def add(no, why):
        if len(out) < 20:
            out.append("line %d: %s" % (no, why))
        elif len(out) == 20:
            out.append("more problems not shown")
        flagged.add(no)

    fence = None
    for ln in p["lines"]:
        raw = ln.raw
        if fence is not None:
            m = FENCE_CLOSE_RE.match(raw)
            if m and m.group(1)[0] == fence[0] and len(m.group(1)) >= fence[1]:
                fence = None
                if raw[:1] == " ":
                    add(ln.no, "a code fence must start at column 0 (closing fence indented)")
            continue
        bad = [c for c in _code_mask(raw) if unicodedata.category(c) == "Cf" or (unicodedata.category(c) == "Cc" and c != "\t")]
        if bad:
            add(ln.no, "an invisible format or control character (%s) outside code; zero-width, bidi, soft-hyphen and "
                       "control characters are not allowed in a plan" % ", ".join("U+%04X" % ord(c) for c in sorted(set(bad))))
        if ln.state == "fence":
            m = FENCE_OPEN_RE.match(raw)
            if m:
                fence = (m.group(2)[0], len(m.group(2)))
                openers.add(ln.no)
                if m.group(1):
                    add(ln.no, "fences must start at column 0, outside lists and quotes")
            continue
        if ln.state != "text":
            continue
        core = _uncontain(raw)
        if core != raw:
            if core[:3] in ("```", "~~~"):
                add(ln.no, "fences must start at column 0, outside lists and quotes")
            elif re.match(r"#{1,6}(?:[ \t]|\Z)", core):
                add(ln.no, "headings must start at column 0, outside lists and quotes")
    # ## Scenarios: blank lines, ### scenario headings and prose lines only
    scen, open_head, comment_seen = False, None, False
    for ln in p["lines"]:
        raw = ln.raw
        h = _atx(ln.head) if ln.state == "text" and raw[:1] == "#" else None
        if h and h[0] == 2:
            if open_head is not None:
                add(open_head.no, "empty scenario (a '### ' heading needs at least one prose line before the next heading)")
            scen, open_head = h[1].lower() == "scenarios", None
            continue
        if not scen:
            continue
        if ln.state == "fence":
            if ln.no in openers and ln.no not in flagged:
                add(ln.no, "a code block under '## Scenarios' (write only '### ' headings and prose lines there)")
            continue
        if ln.state == "comment" or (ln.state == "text" and "<!--" in raw and ln.vis.strip() == ""):
            if not comment_seen and ln.no not in flagged:
                add(ln.no, "an HTML comment under '## Scenarios' (write only '### ' headings and prose lines there)")
            comment_seen = True
            continue
        comment_seen = False
        if not raw.strip(" \t"):
            continue
        if h and h[0] == 3:
            if open_head is not None:
                add(open_head.no, "empty scenario (a '### ' heading needs at least one prose line before the next heading)")
            open_head = ln
            continue
        if h:
            if ln.no not in flagged:
                add(ln.no, "a level-%d heading under '## Scenarios' (scenarios are '### ' headings)" % h[0])
            continue
        if _prose(raw):
            open_head = None
            continue
        if ln.no not in flagged:
            add(ln.no, "%s under '## Scenarios'; write only '### ' headings and plain prose lines starting at column 0 "
                       "with a letter, a backtick or emphasis there" % _kind(raw))
    if scen and open_head is not None:
        add(open_head.no, "empty scenario (a '### ' heading needs at least one prose line before the next heading)")
    return out


def opts_in(text):
    """True when a file under docs/plans/ is a factory plan: it has a Scenarios heading in any form a reader may see as
    one (ATX at any level, in a list or quote, an HTML heading or a setext heading), or a heading-like line with an
    evidence tag. A `# Plan:` title alone does not opt in. Returns why (naming the line), else None."""
    prev = ""
    for no, raw in enumerate(text.split("\n"), 1):
        f = _fold(raw)
        if any(rx.match(f) for rx in SCEN_HEAD_RES):
            return "Scenarios heading at line %d" % no
        if SETEXT_RE.match(f) and re.match(r"[ \t>]*scenarios[ \t]*\Z", prev):
            return "Scenarios heading at line %d" % (no - 1)
        if HEADINGISH_RE.match(raw) and TAG_TOKEN_RE.search(raw):
            return "a heading with an evidence tag at line %d" % no
        prev = f
    return None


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
        elif ln.raw.startswith("Status:"):
            statuses.append(ln)
        if cur is not None:
            secs[cur].append(ln)
    return {"lines": lines, "secs": secs, "counts": counts, "first_h1": first_h1, "statuses": statuses,
            "scen_heads": scen_heads}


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
        for w in re.split(r"[,;]", a.group(1) if a else ""):
            w = w.strip(AVOID_WRAP).rstrip(".").strip(AVOID_WRAP)
            if not w:
                fails.append("glossary line %d: an empty _Avoid_ item (list the words to avoid, separated by commas)" % ln.no)
                continue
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
    """Takes the git fingerprint once, on the first @receipt a built or shipped plan names (with --receipts).
    ROOT is the project root: the receipts folder is ROOT/.factory/receipts; the fingerprint covers ROOT's git repo."""

    def __init__(self, root):
        self.root, self.tree, self.err = root, None, None

    def status(self, name):
        if self.tree is None and self.err is None:
            try:
                self.tree = fingerprint(git_root(self.root), self.root)
            except Unchecked as ex:
                self.err = str(ex)
        if self.err:
            return "unchecked", "unchecked %s: %s" % (name, self.err), None
        st, line, rc = receipt_status(self.root, name, self.tree)
        return st, _with_cmd(line, st, rc), rc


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
    return text, None


def normalise(text):
    """(text with LF line breaks, [reasons]). CRLF reads as LF. A lone CR, U+2028, U+2029 or U+0085 is read as a line
    break too (so the other checks see the lines a renderer may see) and fails the plan."""
    text = text.replace("\r\n", "\n")
    fails, no = [], 1
    for line in text.split("\n"):
        for m in ODD_BREAK_RE.finditer(line):
            if len(fails) < 5:
                fails.append("line %d: a line break other than LF or CRLF (%s); save the plan with LF line endings"
                             % (no, "CR" if m.group(0) == "\r" else "U+%04X" % ord(m.group(0))))
            no += 1
        no += 1
    return ODD_BREAK_RE.sub("\n", text), fails


def check_plan(p, root, receipts, check_receipts):
    """('pass'|'fail'|'unchecked', [reasons], [notes]) for a parsed plan."""
    fails, unchecked, notes = list(p.get("grammar", [])) + strict(p), [], []
    status = None
    lines = p["lines"]
    if not p["statuses"]:
        fails.append("no 'Status:' line")
    elif len(p["statuses"]) > 1:
        fails.append("%d 'Status:' lines (lines %s); keep exactly one" % (len(p["statuses"]), ", ".join(str(s.no) for s in p["statuses"])))
    else:
        ln = p["statuses"][0]
        status = STATUS_RE.match(ln.raw).group(1)
        if status not in STATUSES:
            fails.append("Status %r is not one of %s" % (status, ", ".join(STATUSES)))
        elif not STATUS_EXACT_RE.match(ln.raw):
            fails.append("line %d: write the Status line exactly 'Status: %s' (one space, nothing after it)" % (ln.no, status))
        first_h2 = next((x.no for x in lines if x.state == "text" and x.raw[:1] == "#" and (_atx(x.head) or (0,))[0] == 2), None)
        if first_h2 is not None and ln.no > first_h2:
            fails.append("line %d: the Status line must come before the first '## ' heading" % ln.no)
        prev = lines[ln.no - 2] if ln.no >= 2 else None
        nxt = lines[ln.no] if ln.no < len(lines) else None
        prev_ok = prev is None or not prev.raw.strip(" \t") or (
            prev.state == "text" and prev.raw[:1] == "#" and (_atx(prev.head) or (0,))[0] == 1)
        if not prev_ok or (nxt is not None and nxt.raw.strip(" \t")):
            fails.append("line %d: the Status line must be its own paragraph: a blank line (or the '# ' title) right "
                         "before it and a blank line right after it" % ln.no)
    known = set(id(s) for s in p["statuses"])
    gloss = set(id(ln) for ln in p["secs"].get("glossary", []) if any(rx.match(ln.vis) for rx in GLOSS_RES))
    for ln in lines:
        if id(ln) in known or id(ln) in gloss:
            continue
        f = "".join(c for c in _fold(ln.raw) if unicodedata.category(c) != "Cf").translate(SKELETON)
        if STATUS_ANY_RE.match(f) or STATUS_LABEL_RE.match(f.lstrip("|#->*_[ \t")):
            fails.append("line %d reads like another Status line (only one line of the exact form 'Status: VALUE' may "
                         "name it, not in a code block, comment, list, quote, table, heading or emphasis); keep exactly one" % ln.no)
    for h in REQUIRED:
        n = p["counts"].get(h.lower(), 0)
        if n == 0:
            fails.append("missing heading '## %s'" % h)
        elif n > 1:
            fails.append("heading '## %s' appears %d times; keep exactly one" % (h, n))
    # heading layout: one '# ' title, '### ' and deeper only under '## Scenarios', and no other heading that reads
    # as Scenarios (emphasis, links, code spans, escapes or odd spaces could make a second one render as "Scenarios")
    h1_seen, cur = False, None
    for ln in lines:
        if ln.state != "text" or ln.raw[:1] != "#":
            continue
        h = _atx(ln.head)
        if not h:
            continue
        level, content = h
        if level == 1:
            if h1_seen:
                fails.append("line %d: a second '# ' heading; a plan has one '# ' title and '## ' sections" % ln.no)
            h1_seen, cur = True, None
            continue
        if level == 2:
            cur = content
            flat = re.sub(r"\]\([^)]*\)", "", unicodedata.normalize("NFKC", content)).casefold()
            flat = "".join(c for c in flat if not c.isspace() and c not in "*_`[]()\\#~" and unicodedata.category(c) != "Cf")
            if "scenario" in flat and content != "Scenarios":
                fails.append("line %d: heading %r reads like Scenarios; write it exactly '## Scenarios', once" % (ln.no, content))
            continue
        if cur != "Scenarios":
            fails.append("line %d: a level-%d heading outside '## Scenarios'; '### ' headings are scenarios and belong "
                         "only there (use bold text or a list elsewhere)" % (ln.no, level))
    # every line that could render as a heading (any level) and carries a tag must be a scenario heading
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
                    st, line, rc = receipts.status(name)
                    if st != "pass":
                        (unchecked if st == "unchecked" else fails).append("%s: receipt %s" % (label, line))
                    else:
                        notes.append("receipt %s ok  cmd: %s" % (name, cmd_text(rc)))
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
        pat = r"(?<!\w)" + r"\s+".join(re.escape(x) for x in fw.split()) + r"(?:e?s)?(?!\w)"
        if re.search(pat, skel):
            fails.append("Scenarios use %r, which the glossary entry %s says to avoid" % (w, term))
    if fails:
        return "fail", fails, notes
    if unchecked:
        return "unchecked", unchecked, notes
    return "pass", [], notes


PLAN_SUFFIXES = (".md", ".markdown")


def _walk_plans(root):
    """(plan files, None) under ROOT/docs/plans (sub-folders and hidden files included, .md and .markdown in any case),
    or (None, path) when docs, docs/plans or anything under it is a symlink: nothing outside the repo is read."""
    base = os.path.join(root, "docs", "plans")
    for p in (os.path.join(root, "docs"), base):
        if os.path.islink(p):
            return None, p
    found = []
    for d, dirs, files in os.walk(base):
        dirs.sort()
        for x in sorted(dirs) + sorted(files):
            if os.path.islink(os.path.join(d, x)):
                return None, os.path.join(d, x)
        found.extend(os.path.join(d, f) for f in files if f.lower().endswith(PLAN_SUFFIXES))
    return sorted(found), None


def _ignored_plans(root, files):
    """The plan files git ignores (they would be outside every receipt's fingerprint); [] outside git."""
    if not files:
        return []
    rels = [os.path.relpath(f, root) for f in files]
    try:
        r = subprocess.run(["git", "-c", "core.fsmonitor=false", "-c", "core.ignorecase=false", "check-ignore", "-z",
                            "--stdin"], cwd=root, env=_git_env(), input="\0".join(rels).encode() + b"\0",
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    except OSError:
        return []
    if r.returncode not in (0, 1):
        return []
    hit = set(x for x in r.stdout.decode("utf-8", "replace").split("\0") if x)
    return [rel for rel in rels if rel in hit]


def cmd_plan_check(files, root_arg, check_receipts=False):
    root = os.path.abspath(root_arg) if root_arg else project_root()
    explicit = bool(files)
    if explicit:
        shown = list(files)
    else:
        files, link = _walk_plans(root)
        if files is None:
            say("fail docs/plans: %s is a symlink; plans are read only from real folders inside the project"
                % os.path.relpath(link, root))
            return 1
        if not files:
            print("no plans")
            return 0
        shown = [os.path.relpath(f, root) for f in files]
        ign = _ignored_plans(root, files)
        if ign:
            for rel in ign:
                say("fail %s: this plan is ignored by git, so no receipt can cover it; un-ignore it or move it out of "
                    "docs/plans" % rel)
            return 1
    receipts = Receipts(root)
    anyfail = anyunch = False
    for f, s in zip(files, shown):
        text, why = read_plan(f)
        if text is None:
            say("unchecked %s: %s" % (s, why))
            anyunch = True
            continue
        text, breaks = normalise(text)
        why_in = None if explicit else opts_in(text)
        if not explicit and not why_in:
            say("skip %s: not a factory plan" % s)
            continue
        pre = ("checked as a factory plan (%s; move the file out of docs/plans to skip it): " % why_in) if why_in else ""
        gram = breaks + grammar(text)
        try:
            p = parse_plan(text)
        except ValueError as ex:
            for i, w in enumerate(gram or [str(ex)]):
                say("fail %s: %s%s" % (s, pre if i == 0 else "", w))
            anyfail = True
            continue
        p["grammar"] = gram
        st, why, notes = check_plan(p, root, receipts, check_receipts)
        if st == "fail" and why:
            why[0] = pre + why[0]
        if st == "pass":
            say("pass %s" % s)
        for w in why:
            say("%s %s: %s" % (st, s, w))
        for n in notes:
            say("%s %s: %s" % ("pass" if st == "pass" and n.startswith("receipt ") else "note", s, n))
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
    pc.add_argument("--root", help="project root: @test paths, docs/plans/ and .factory/receipts/ are read from it (default: found as "
                                   "scripts/factory-check.sh finds it, see above)")
    pc.add_argument("--receipts", action="store_true", help="also check the @receipt tags of built and shipped plans")
    pc.add_argument("plans", nargs="*", metavar="PLAN.md")
    rp = sub.add_parser("receipt", help="record, check or list evidence receipts in .factory/receipts/")
    rs = rp.add_subparsers(dest="rcmd")
    root_help = "project root: CMD runs here and receipts live in its .factory/receipts/ (default: found as scripts/factory-check.sh finds it)"
    rr = rs.add_parser("record", help="run CMD (after --, no shell) in the project root and record a receipt")
    rr.add_argument("--name", required=True)
    rr.add_argument("--root", help=root_help)
    rc = rs.add_parser("check", help="check receipts against the current files",
                       description="Exit 0 when every receipt passes; 1 if any is failed, stale, none or fails --expect-cmd; "
                                   "else 2 if any is unchecked (also outside a git repository, or when the tree cannot be "
                                   "fingerprinted). Unchecked is never a pass.")
    rc.add_argument("--root", help=root_help)
    rc.add_argument("--expect-cmd", metavar="CMD", help="fail unless the recorded command, shell-joined, is CMD")
    rc.add_argument("names", nargs="+", metavar="NAME")
    rl = rs.add_parser("list", help="list receipts: name, exit, status, command")
    rl.add_argument("--root", help=root_help)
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
