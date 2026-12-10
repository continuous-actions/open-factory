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
import re, sys
bad = []
inhere = False
for n, line in enumerate(open(sys.argv[1], encoding='utf-8'), 1):
    s = line.rstrip('\n')
    if inhere:
        if s.startswith("'@"): inhere = False
        continue
    if s.rstrip().endswith("@'"): inhere = True; continue
    t = re.sub(r'"(?:[^"`]|`.)*"', '""', s).replace("''", "")
    if t.lstrip().startswith('#') or t.startswith('  ') and n < 20: continue
    m = re.search(r'\s#(\s|$)', t)
    while m and t[:m.start()].count("'") % 2: m = re.search(r'\s#(\s|$)', t[m.end():]) and None
    if m: t = t[:m.start()]
    if t.count("'") % 2: bad.append((n, s[:100]))
if bad:
    for b in bad: print("FAIL install.ps1:%d odd number of single quotes: %s" % b)
    sys.exit(1)
print("ok   install.ps1 quote heuristic (no pwsh available)")
PY
