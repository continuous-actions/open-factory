#!/usr/bin/env bash
# Parse check for install.ps1 (a syntax error once shipped unnoticed: an unescaped apostrophe in a single-quoted string).
# With pwsh/powershell available it uses the real PowerShell parser; otherwise a heuristic that flags lines with an
# odd number of single quotes outside comments, here-strings and double-quoted strings.
set -u
cd "$(dirname "$0")/.." || exit 1
f=install.ps1
ps=$(command -v pwsh || command -v powershell || true)
if [ -n "$ps" ]; then
  out=$("$ps" -NoProfile -Command '$e=$null; [void][System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path "'"$f"'").Path,[ref]$null,[ref]$e); if($e){$e|ForEach-Object{"$($_.Extent.StartLineNumber): $($_.Message)"}; exit 1}' 2>&1) \
    && { echo "ok   install.ps1 parses ($ps)"; exit 0; } || { echo "FAIL install.ps1 does not parse:"; echo "$out"; exit 1; }
fi
python3 -I - "$f" <<'PY'
import sys

def scan(src):
    """Tokenizer-based quote check. Returns a list of (line, message). Tracks line comments, <# #> block comments, here-strings
    (@' '@ and @" "@), single-quoted strings ('' escapes a quote), double-quoted strings (` escapes, "" escapes, $( ) nests).
    A string still open at end of input is the error: it names the line where that string started."""
    n = len(src); i = 0; line = 1; errs = []
    def dq(i, line, depth):
        # inside a double-quoted string (or here-string body when here=True is handled by caller); returns (i, line, closed)
        start = line
        while i < n:
            c = src[i]
            if c == '`': i += 2; continue
            if c == '\n': line += 1
            if c == '"':
                if src[i+1:i+2] == '"': i += 2; continue
                return i + 1, line, True
            if c == '$' and src[i+1:i+2] == '(':
                i, line, ok = code(i + 2, line, 1)
                if not ok: return i, line, False
                continue
            i += 1
        return i, line, False
    def code(i, line, paren):
        # code context; when paren > 0 returns after the matching ')'
        nonlocal errs
        while i < n:
            c = src[i]
            if c == '\n': line += 1; i += 1; continue
            if c == '`': i += 2; continue
            if c == '#': 
                while i < n and src[i] != '\n': i += 1
                continue
            if c == '<' and src[i+1:i+2] == '#':
                j = src.find('#>', i + 2)
                if j < 0: errs.append((line, 'unterminated <# block comment')); return n, line, False
                line += src.count('\n', i, j); i = j + 2; continue
            if c == '@' and src[i+1:i+2] in ("'", '"') and src[i+2:i+3] in ('\n', '\r'):
                q = src[i+1]; start = line; j = i + 2
                while True:
                    k = src.find('\n' + q + '@', j)
                    if k < 0: errs.append((start, 'unterminated here-string')); return n, line, False
                    break
                line += src.count('\n', i, k + 1); i = k + 3; continue
            if c == "'":
                start = line; i += 1
                while True:
                    if i >= n: errs.append((start, 'unterminated single-quoted string')); return n, line, False
                    if src[i] == "'":
                        if src[i+1:i+2] == "'": i += 2; continue
                        i += 1; break
                    if src[i] == '\n': line += 1
                    i += 1
                continue
            if c == '"':
                start = line
                i, line, ok = dq(i + 1, line, paren)
                if not ok: errs.append((start, 'unterminated double-quoted string')); return n, line, False
                continue
            if paren:
                if c == '(': paren += 1
                elif c == ')':
                    paren -= 1
                    if paren == 0: return i + 1, line, True
            i += 1
        return i, line, paren == 0
    code(0, 1, 0)
    return errs

SELF = [  # (name, source, expect_error)
    ("plain strings", "$a = 'x'\n$b = \"y\"\n", False),
    ("escaped single quote", "$a = 'it''s'\n", False),
    ("apostrophe in comment", "# it's fine\n$a = 1\n", False),
    ("apostrophe in trailing comment", "$a = 1 # it's fine\n", False),
    ("apostrophe in double quotes", "$a = \"it's\"\n", False),
    ("quote in block comment", "<# it's #>\n$a = 1\n", False),
    ("here-string with quotes", "$a = @'\nit's 'odd\n'@\n$b = 1\n", False),
    ("multi-line single string", "$a = 'one\ntwo'\n", False),
    ("subexpression with quotes", "$a = \"v=$($x.Replace('a','b'))\"\n", False),
    ("unescaped apostrophe", "$a = 'it's here'\n", True),
    ("unterminated multi-line string", "$a = 'one\ntwo\nthree\n", True),
    ("unterminated double string", "$a = \"abc\n$b = 1\n", True),
    ("hash inside string is not a comment", "$a = 'x # y'\n$b = 'z'\n", False),
    ("backtick-escaped dq", "$a = \"a`\"b\"\n", False),
]
bad = 0
for name, src, want in SELF:
    got = bool(scan(src))
    if got != want: print("FAIL self-test %s: expected %s" % (name, "an error" if want else "no error")); bad += 1
if bad: sys.exit(1)
errs = scan(open(sys.argv[1], encoding='utf-8').read())
if errs:
    for ln, msg in errs: print("FAIL install.ps1:%d %s" % (ln, msg))
    sys.exit(1)
print("ok   install.ps1 quote tokenizer (%d self-tests passed; no pwsh available)" % len(SELF))
PY
