#!/usr/bin/env python3
"""Mine .factory/runs/*.json run records for recurring problems.

Usage: python3 -I scripts/factory-insights.py [--runs DIR] [--lessons DIR] [--json] [report|suggest]

Read-only. `suggest` only PRINTS candidate `factory-memory.py add` commands; it never runs them.
Every value taken from a record is untrusted: secrets are redacted, output is escaped and truncated,
and proposals are reduced to a fixed safe alphabet and pre-checked with factory-memory.py's own validators.
Default directories are <root>/.factory/runs and <root>/.factory/memory/lessons, where <root> is
$FACTORY_MEMORY_ROOT or the current directory (the same root factory-memory.py uses).
"""
import argparse
import datetime as dt
import hashlib
import importlib.util
import json
import math
import os
import re
import stat
import sys
import unicodedata
from collections import Counter

MAX_FILE = 64 * 1024
MAX_FILES = 2000
MAX_TOTAL = 16 * 1024 * 1024
MAX_NUM = 1e15
SHOW = 120
MIN_RUNS = 2
MAX_EVIDENCE_NAMES = 6
SAFE = re.compile(r"[^a-z0-9 .,:_/-]+")
EVIDENCE_NAME = re.compile(r"\d{8}-\d{4}-[a-z0-9-]+\.json\Z")
O_NOFOLLOW = getattr(os, "O_NOFOLLOW", 0)
O_BINARY = getattr(os, "O_BINARY", 0)
O_NONBLOCK = getattr(os, "O_NONBLOCK", 0)
FALLBACK_SECRET = re.compile(
    r"(?:AKIA|ASIA)[0-9A-Z]{16}|AIza[0-9A-Za-z_-]{30,}|gh[pousr]_[A-Za-z0-9]{20,}|github_pat_|xox[baprs]-[A-Za-z0-9-]{10,}"
    r"|sk-ant-|(?:^|[^A-Za-z0-9])sk-(?:proj-)?[A-Za-z0-9_-]{20,}|-----BEGIN [A-Z ]*PRIVATE KEY|npm_[A-Za-z0-9]{20,}")


def load_fm():
    """Import factory-memory.py (next to this script) for its validators; None when unavailable."""
    keep = sys.dont_write_bytecode
    sys.dont_write_bytecode = True  # a read-only tool must not write __pycache__
    try:
        path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "factory-memory.py")
        spec = importlib.util.spec_from_file_location("factory_memory", path)
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        for need in ("scan", "check_store", "header_text", "load_store", "HYPOTHESIS_DAYS", "SECRET_RE", "id_problem"):
            getattr(mod, need)
        return mod
    except Exception:
        return None
    finally:
        sys.dont_write_bytecode = keep


FM = load_fm()
SECRET = FM.SECRET_RE if FM else FALLBACK_SECRET


# ---------- sanitising ----------
def redact(s):
    """Replace secret-looking strings in the ORIGINAL text (before any lowercasing)."""
    s = SECRET.sub("[redacted]", s)
    n = unicodedata.normalize("NFKC", s)
    if n != s and SECRET.search(n):
        return "[redacted]"
    return s


def esc(s, limit=SHOW):
    """Printable, single-line, length-bounded form of untrusted text (display only)."""
    s = redact(str(s))
    cut = len(s) > limit
    s = s[:limit]
    out = []
    for i, ch in enumerate(s):
        o = ord(ch)
        if ch == "\\":
            out.append("\\\\")
        elif ch == "`" or (ch == "$" and s[i + 1:i + 2] == "("):  # inert when pasted into a shell
            out.append("\\u%04x" % o)
        elif unicodedata.category(ch) in ("Cc", "Cf", "Cs", "Co", "Cn", "Zl", "Zp") or (ch != " " and ch.isspace()):
            out.append("\\u%04x" % o if o <= 0xFFFF else "\\U%08x" % o)
        else:
            out.append(ch)
    return "".join(out) + ("..." if cut else "")


def gkey(s):
    """Grouping key: NFKC, whitespace collapsed, casefolded, edge punctuation trimmed. Never truncated and no
    alphabet stripping, so non-Latin text and long texts keep their identity."""
    return re.sub(r"\s+", " ", unicodedata.normalize("NFKC", s)).strip(" .,:;!?").casefold()


def safe_text(s, limit):
    """Reduce to [a-z0-9 .,:_/-] for use inside a proposal (display-side truncation only)."""
    s = SAFE.sub(" ", gkey(s))
    s = re.sub(r"\s+", " ", s).strip(" .,:")
    return s[:limit].strip(" .,:")


def text(v):
    return redact(v) if isinstance(v, str) else None


def num(v):
    """A finite number 0 <= v <= 1e15 as a float, else None. Never raises."""
    if isinstance(v, bool) or not isinstance(v, (int, float)):
        return None
    try:
        f = float(v)
        if not math.isfinite(f) or v < 0 or v > MAX_NUM:
            return None
        return f
    except (ValueError, OverflowError):
        return None


def whole(f):
    return int(f) if f is not None and f == int(f) else f


# ---------- loading ----------
class NotRegular(Exception):
    pass


class Oversize(Exception):
    pass


def safe_read(path, limit):
    """Read at most `limit` bytes of a regular, non-symlink file without ever blocking on a FIFO."""
    st = os.lstat(path)
    if not stat.S_ISREG(st.st_mode) or getattr(st, "st_reparse_tag", 0) in (0xA000000C, 0xA0000003):
        raise NotRegular()
    if st.st_size > limit:
        raise Oversize()
    fd = os.open(path, os.O_RDONLY | O_NOFOLLOW | O_BINARY | O_NONBLOCK)
    with os.fdopen(fd, "rb") as fh:
        if not stat.S_ISREG(os.fstat(fh.fileno()).st_mode):
            raise NotRegular()
        raw = fh.read(limit + 1)
    if len(raw) > limit:
        raise Oversize()
    return raw[3:] if raw.startswith(b"\xef\xbb\xbf") else raw


def real_dir(p):
    try:
        st = os.lstat(p)
    except OSError:
        return False
    return stat.S_ISDIR(st.st_mode) and getattr(st, "st_reparse_tag", 0) not in (0xA000000C, 0xA0000003)


OUTCOME_STATES = ("merged", "closed", "open", "none")


def read_outcomes(d):
    """Count the states in <id>.outcome.json files (written by factory-outcomes.sh). Untrusted: only a fixed set of
    state words is counted, anything else is ignored; at most MAX_FILES files, each read through safe_read."""
    c = Counter()
    try:
        names = sorted(n for n in os.listdir(d) if n.endswith(".outcome.json"))[:MAX_FILES]
    except OSError:
        return c
    for name in names:
        try:
            v = json.loads(safe_read(os.path.join(d, name), MAX_FILE).decode("utf-8", "replace"))
        except Exception:  # deep nesting raises RecursionError; any unreadable file is just ignored
            continue
        if isinstance(v, dict) and isinstance(v.get("state"), str) and v["state"] in OUTCOME_STATES:
            c[v["state"]] += 1
    return c


def new_skipped():
    return {"malformed": 0, "oversize": 0, "nonregular": 0, "duplicate": 0, "capped": 0}


def iter_runs(d, sk):
    """Yield (name, record), newest names first, streaming; at most MAX_FILES files / MAX_TOTAL bytes."""
    names = sorted((n for n in os.listdir(d) if n.endswith(".json") and not n.endswith(".outcome.json")), reverse=True)
    if len(names) > MAX_FILES:
        sk["capped"] += len(names) - MAX_FILES
        names = names[:MAX_FILES]
    total, seen = 0, set()
    for i, name in enumerate(names):
        if total >= MAX_TOTAL:
            sk["capped"] += len(names) - i
            break
        p = os.path.join(d, name)
        try:
            raw = safe_read(p, MAX_FILE)
        except Oversize:
            sk["oversize"] += 1
            continue
        except NotRegular:
            sk["nonregular"] += 1
            continue
        except OSError:
            sk["nonregular"] += 1
            continue
        total += len(raw)
        try:
            rec = json.loads(raw.decode("utf-8"))
            if not isinstance(rec, dict):
                raise ValueError("not an object")
            h = hashlib.sha256(json.dumps(rec, sort_keys=True).encode("utf-8", "surrogatepass")).hexdigest()
        except Exception:  # bad UTF-8, bad JSON, huge ints, recursion
            sk["malformed"] += 1
            continue
        if h in seen:
            sk["duplicate"] += 1
            continue
        seen.add(h)
        yield name, rec


def as_list(v):
    return v if isinstance(v, list) else []


# ---------- analysis ----------
ORIG_CAP = 5


def analyse(recs):
    by_status = Counter()
    checks, reviews, blocked = {}, {}, {}
    use = {"reviewers_started": 0, "tokens_total": 0.0, "tokens_reported_runs": 0,
           "cost_usd_total": 0.0, "cost_reported_runs": 0}
    pat = {"unverified": {}, "blocked": {}, "rejected": {}, "harness": {}}  # kind -> key -> {"runs", "label", "orig"}
    n = 0

    def note(kind, key, label, fname, origs):
        e = pat[kind].setdefault(key, {"runs": set(), "label": label, "orig": []})
        e["runs"].add(fname)
        for o in origs:
            if o not in e["orig"] and len(e["orig"]) < ORIG_CAP:
                e["orig"].append(o[:4000])

    for fname, rec in recs:
        n += 1
        st = text(rec.get("status"))
        by_status[st if st in ("built", "blocked") else "other"] += 1
        bo = text(rec.get("blocked_on"))
        if bo is not None and gkey(bo):
            k = gkey(bo)
            blocked.setdefault(k, set()).add(fname)
            note("blocked", k, k, fname, [bo])
        for hp in as_list(rec.get("harness_problems"))[:20]:
            ht = text(hp)
            hk = gkey(ht) if ht else ""
            if hk:
                note("harness", hk, hk, fname, [ht])
        seen_res, seen_why = set(), set()
        for c in as_list(rec.get("checks")):
            if not isinstance(c, dict):
                continue
            name, res = text(c.get("name")), text(c.get("result"))
            res = res.strip().upper() if res is not None else None
            if name is None or res not in ("FAIL", "UNVERIFIED"):
                continue
            nk = gkey(name) or "(unnamed)"
            e = checks.setdefault(nk, {"fail": 0, "unverified": 0, "whys": Counter()})
            if (nk, res) not in seen_res:
                seen_res.add((nk, res))
                e["fail" if res == "FAIL" else "unverified"] += 1
            why_raw = text(c.get("why")) or ""
            why = gkey(why_raw)
            if (nk, res, why) not in seen_why:
                seen_why.add((nk, res, why))
                e["whys"][(res, why or "(no why given)")] += 1
            if res == "UNVERIFIED" and why:
                note("unverified", (nk, why), (nk, why), fname, [name, why_raw])
        for r in as_list(rec.get("reviews")):
            if not isinstance(r, dict):
                continue
            ag = text(r.get("agent")) or "(unknown)"
            e = reviews.setdefault(ag, {"runs": set(), "verdicts": Counter(), "accepted": 0, "rejected": 0, "acc_runs": set()})
            e["runs"].add(fname)
            e["verdicts"][text(r.get("verdict")) or "(none)"] += 1
            acc = len(as_list(r.get("accepted")))
            e["accepted"] += acc
            if acc:
                e["acc_runs"].add(fname)
            for rj in as_list(r.get("rejected")):
                e["rejected"] += 1
                why_raw = (text(rj.get("why")) or "") if isinstance(rj, dict) else ""
                why = gkey(why_raw)
                if why:
                    note("rejected", why, why, fname, [why_raw])
        u = rec.get("usage")
        if isinstance(u, dict):
            rs = num(u.get("reviewers_started"))
            if rs is not None and rs == int(rs):
                use["reviewers_started"] += int(rs)
            t, c = num(u.get("tokens")), num(u.get("cost_usd"))
            if t is not None:
                use["tokens_total"] += t
                use["tokens_reported_runs"] += 1
            if c is not None:
                use["cost_usd_total"] += c
                use["cost_reported_runs"] += 1
    use["tokens_total"] = whole(use["tokens_total"]) if math.isfinite(use["tokens_total"]) else None
    use["cost_usd_total"] = round(use["cost_usd_total"], 6) if math.isfinite(use["cost_usd_total"]) else None
    use["tokens_not_reported"] = n - use["tokens_reported_runs"]
    use["cost_not_reported"] = n - use["cost_reported_runs"]

    def uniq(d, k):
        k0, i = k, 1
        while k in d:
            i += 1
            k = "%s #%d" % (k0, i)
        return k

    check_rows = sorted(checks.items(), key=lambda kv: (-kv[1]["fail"], -kv[1]["unverified"], kv[0]))
    rev_out = {}
    for a, v in sorted(reviews.items()):
        verd = {}
        for k, c in sorted(v["verdicts"].items()):
            verd[uniq(verd, esc(k))] = c
        tot = v["accepted"] + v["rejected"]
        rev_out[uniq(rev_out, esc(a))] = {
            "runs_reviewed": len(v["runs"]), "verdicts": verd, "accepted": v["accepted"], "rejected": v["rejected"],
            "rejected_ratio": round(v["rejected"] / tot, 2) if tot else None, "runs_with_accepted": len(v["acc_runs"])}
    rep = {
        "runs": {"total": n, "by_status": dict(sorted(by_status.items()))},
        "checks": [{"name": esc(k), "fail": v["fail"], "unverified": v["unverified"],
                    "whys": [{"result": r, "why": esc(w), "count": c}
                             for (r, w), c in sorted(v["whys"].items(), key=lambda x: (-x[1], x[0]))]}
                   for k, v in check_rows],
        "reviews": rev_out,
        "blocked_on": [{"text": esc(k), "count": len(r)}
                       for k, r in sorted(blocked.items(), key=lambda x: (-len(x[1]), x[0])) if len(r) >= MIN_RUNS],
        "usage": use,
    }
    return rep, pat


def lesson_ids(d):
    """Ids of existing lessons (file stem or `id:` header). Only regular, non-symlink files are opened."""
    ids = set()
    if not real_dir(d):
        return ids
    try:
        names = sorted(os.listdir(d))
    except OSError:
        return ids
    for n in names:
        if not n.endswith(".md"):
            continue
        p = os.path.join(d, n)
        try:
            st = os.lstat(p)
        except OSError:
            continue
        if not stat.S_ISREG(st.st_mode):
            continue
        ids.add(n[:-3])
        try:
            raw = safe_read(p, 4096)
        except (OSError, NotRegular, Oversize):
            continue
        for ln in raw.decode("utf-8", "replace").split("\n"):
            if ln.startswith("id:"):
                ids.add(ln[3:].strip())
            if ln.strip() == "---":
                break
    return ids


KIND_TEXT = {"unverified": "check %s unverified: %s", "blocked": "blocked on: %s",
             "rejected": "review finding rejected: %s", "harness": "harness problem reported by the agent: %s"}


def proposal_body(kind, label):
    if kind == "unverified":
        name, why = safe_text(label[0], 80), safe_text(label[1], 160)
        return KIND_TEXT[kind] % (name, why) if name and why else ""
    t = safe_text(label, 200)
    return KIND_TEXT[kind] % t if t else ""


def candidate(kind, key, e, existing):
    """Build a proposal dict or None when its id already exists; reason set when it cannot be proposed."""
    runs = sorted(e["runs"])
    sid = "insight-%s-%s" % (kind, hashlib.sha256(("%s|%r" % (kind, key)).encode("utf-8", "surrogatepass")).hexdigest()[:10])
    if sid in existing:
        return "suppressed", sid
    good = [r for r in runs if EVIDENCE_NAME.match(r) and len(r) <= 60]
    return {"id": sid, "kind": kind, "runs": len(runs), "all_names": runs, "names": good[:MAX_EVIDENCE_NAMES],
            "bad_names": len(runs) - len(good), "body": proposal_body(kind, e["label"]), "orig": e["orig"]}, sid


def build_lesson(fm, p, today):
    fields = {"id": p["id"], "kind": "hypothesis", "status": "candidate", "source": "agent-observation",
              "evidence": p["evidence"], "scope": "*", "tags": p["tags"], "confidence": "low", "created": str(today),
              "expires": str(today + dt.timedelta(days=fm.HYPOTHESIS_DAYS))}
    txt = fm.header_text(fields) + "---\n" + p["body"] + "\n"
    return {"stem": p["id"], "f": fields, "body": p["body"], "text": txt, "path": "", "scan": fm.scan(txt)}


def suggestions(pat, existing, fm, store, today):
    """Return (proposals, skipped [(id, reason)], suppressed count, evidence names skipped)."""
    cands, skipped, suppressed, bad_names = [], [], 0, 0
    for kind in ("unverified", "blocked", "rejected", "harness"):
        for key, e in pat[kind].items():
            if len(e["runs"]) < MIN_RUNS:
                continue
            c, sid = candidate(kind, key, e, existing)
            if c == "suppressed":
                suppressed += 1
                continue
            cands.append(c)
    cands.sort(key=lambda c: (-c["runs"], c["kind"], c["id"]))
    lessons = dict(store)
    out = []
    for c in cands:
        bad_names += c["bad_names"]
        c["evidence"] = ", ".join(c["names"])
        c["tags"] = "insight,%s" % c["kind"]
        reason = None
        if not c["body"]:
            reason = "no text left after reducing to safe characters"
        elif not c["names"]:
            reason = "no run file name is a valid evidence name"
        elif fm is not None:
            for o in c["orig"]:
                errs = fm.scan(o)
                if errs:
                    reason = "source text rejected by factory-memory screen: " + errs[0]
                    break
            if reason is None:
                prob = fm.id_problem(c["id"])
                if prob:
                    reason = "id " + prob
            if reason is None:
                les = build_lesson(fm, c, today)
                trial = dict(lessons)
                trial[c["id"]] = les
                errs, _ = fm.check_store(trial, [], today)
                mine = [m for ids, m, _t in errs if c["id"] in ids]
                if mine:
                    reason = mine[0]
                    kept = [o["id"] for o in out if o["id"] in reason]
                    if kept:
                        reason += " (kept the higher-count pattern %s)" % kept[0]
                else:
                    lessons[c["id"]] = les
        if reason:
            skipped.append((c["id"], reason))
            continue
        c["command"] = (
            "python3 -I scripts/factory-memory.py add --id %s --kind hypothesis --source agent-observation "
            "--confidence low --evidence=\"%s\" --scope \"*\" --tags \"%s\" --body-file - <<'EOF'\n%s\nEOF"
            % (c["id"], c["evidence"], c["tags"], c["body"]))
        out.append(c)
    out.sort(key=lambda s: (s["kind"], s["id"]))
    skipped.sort()
    for o in out:
        for k in ("all_names", "names", "bad_names", "orig"):
            o.pop(k, None)
    return out, skipped, suppressed, bad_names


# ---------- rendering ----------
def skipped_line(sk):
    return ("skipped: %d malformed, %d oversize, %d non-regular, %d duplicate, %d beyond caps"
            % (sk["malformed"], sk["oversize"], sk["nonregular"], sk["duplicate"], sk["capped"]))


def render_report(rep, sk):
    L = ["== Runs =="]
    L.append("total: %d" % rep["runs"]["total"])
    for k, v in rep["runs"]["by_status"].items():
        L.append("  %s: %d" % (k, v))
    L.append(skipped_line(sk))
    L.append("")
    L.append("== Checks by FAIL / UNVERIFIED (each counted once per run) ==")
    if not rep["checks"]:
        L.append("  (none)")
    for c in rep["checks"]:
        L.append("  %s: FAIL %d, UNVERIFIED %d" % (c["name"], c["fail"], c["unverified"]))
        for w in c["whys"]:
            L.append("      %dx [%s] %s" % (w["count"], w["result"], w["why"]))
    L.append("")
    L.append("== Reviews per agent ==")
    if not rep["reviews"]:
        L.append("  (none)")
    for a, v in rep["reviews"].items():
        ratio = "n/a" if v["rejected_ratio"] is None else "%.2f" % v["rejected_ratio"]
        vd = ", ".join("%s %d" % kv for kv in v["verdicts"].items())
        L.append("  %s: runs reviewed %d; verdicts: %s" % (a, v["runs_reviewed"], vd))
        L.append("      accepted %d, rejected %d, rejected ratio %s; review caught something in %d runs"
                 % (v["accepted"], v["rejected"], ratio, v["runs_with_accepted"]))
    L.append("")
    L.append("== Repeated blocked_on ==")
    if not rep["blocked_on"]:
        L.append("  (none)")
    for b in rep["blocked_on"]:
        L.append("  %dx %s" % (b["count"], b["text"]))
    L.append("")
    oc = rep.get("outcomes")
    if oc:
        L.append("== Outcomes (what happened to completed runs' pull requests; from factory-outcomes.sh) ==")
        L.append("  " + ", ".join("%s %d" % (k, oc.get(k, 0)) for k in OUTCOME_STATES))
        L.append("")
    u = rep["usage"]
    L.append("== Usage ==")
    L.append("  reviewers_started: %d" % u["reviewers_started"])
    L.append("  tokens: %s total (%d runs reported, %d not reported)" % (u["tokens_total"], u["tokens_reported_runs"], u["tokens_not_reported"]))
    L.append("  cost_usd: %s total (%d runs reported, %d not reported)" % (u["cost_usd_total"], u["cost_reported_runs"], u["cost_not_reported"]))
    return "\n".join(L)


def render_suggest(sug, skipped, suppressed, sk, n, bad_names, explicit_lessons):
    L = ["# Candidate lessons (hypotheses from %d run records; not executed, review before running)." % n,
         "# " + skipped_line(sk)]
    if FM is None:
        L.append("# warning: factory-memory.py could not be loaded; proposals were NOT pre-checked.")
    if explicit_lessons:
        L.append("# note: --lessons was given; the commands below add to $FACTORY_MEMORY_ROOT (or the current directory), not to it.")
    if suppressed:
        L.append("# %d proposal(s) suppressed: lesson id already exists." % suppressed)
    if bad_names:
        L.append("# %d run file name(s) not usable as evidence (expected YYYYMMDD-HHMM-name.json)." % bad_names)
    if not sug and not skipped:
        L.append("# No pattern recurs in >= %d distinct runs." % MIN_RUNS)
    for s in sug:
        L.append("")
        L.append("# %s (%d runs)" % (s["kind"], s["runs"]))
        L.append(s["command"])
    if skipped:
        L.append("")
    for sid, why in skipped:
        L.append("# skipped %s: %s" % (sid, esc(why, 240)))
    return "\n".join(L)


def memory_root():
    return os.environ.get("FACTORY_MEMORY_ROOT") or os.getcwd()


def run(a):
    root = memory_root()
    runs = a.runs or os.path.join(root, ".factory", "runs")
    sk = new_skipped()
    note = None
    if not os.path.lexists(runs):
        if a.runs:
            print("factory-insights: runs directory not found: %s" % esc(runs), file=sys.stderr)
            return 2
        recs = []
        note = "no run records: %s does not exist" % esc(runs)
    else:
        if os.path.islink(runs) or not real_dir(runs):
            what = "a symlink" if os.path.islink(runs) else "not a directory"
            print("factory-insights: runs directory is %s: %s" % (what, esc(runs)), file=sys.stderr)
            return 2
        try:
            recs = iter_runs(runs, sk)
        except OSError as e:
            print("factory-insights: cannot read %s: %s" % (esc(runs), esc(e.strerror or e)), file=sys.stderr)
            return 2
    try:
        rep, pat = analyse(recs)
    except OSError as e:
        print("factory-insights: cannot read %s: %s" % (esc(runs), esc(e.strerror or e)), file=sys.stderr)
        return 2
    n = rep["runs"]["total"]
    if os.path.lexists(runs) and not os.path.islink(runs) and real_dir(runs):
        oc = read_outcomes(runs)
        if oc:
            rep["outcomes"] = {k: oc.get(k, 0) for k in OUTCOME_STATES}
    if note is None and n == 0:
        note = "no run records found in %s" % esc(runs)
    if a.command == "report":
        if a.json:
            rep["skipped"] = sk
            print(json.dumps(rep, sort_keys=True, indent=2, allow_nan=False))
        else:
            print(note if note else render_report(rep, sk))
            if note:
                print(skipped_line(sk))
        return 0
    lessons_dir = a.lessons or os.path.join(root, ".factory", "memory", "lessons")
    existing = lesson_ids(lessons_dir)
    store = {}
    if FM is not None and real_dir(lessons_dir):
        try:
            store, _ = FM.load_store(lessons_dir)
        except Exception:
            store = {}
    sug, skipped, suppressed, bad_names = suggestions(pat, existing, FM, store, dt.date.today())
    if a.json:
        print(json.dumps({"suggestions": sug, "suppressed": suppressed, "skipped": sk, "runs": n,
                          "not_proposed": [{"id": i, "reason": esc(w, 240)} for i, w in skipped],
                          "evidence_names_skipped": bad_names}, sort_keys=True, indent=2, allow_nan=False))
    else:
        if note:
            print("# " + note)
        print(render_suggest(sug, skipped, suppressed, sk, n, bad_names, bool(a.lessons)))
    return 0


def main(argv):
    for stream in (sys.stdout, sys.stderr):
        try:
            stream.reconfigure(errors="backslashreplace")
        except (AttributeError, ValueError):
            pass
    ap = argparse.ArgumentParser(prog="factory-insights", description=__doc__.split("\n")[0])
    ap.add_argument("--runs", help="run records directory (default <root>/.factory/runs)")
    ap.add_argument("--lessons", help="lessons directory (default <root>/.factory/memory/lessons)")
    ap.add_argument("--json", action="store_true", help="machine-readable output")
    ap.add_argument("command", nargs="?", default="report", choices=("report", "suggest"))
    a = ap.parse_args(argv)
    try:
        return run(a)
    except Exception as e:  # never show a traceback for record content or filesystem oddities
        print("factory-insights: error: %s: %s" % (type(e).__name__, esc(e, 200)), file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
