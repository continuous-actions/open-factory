#!/usr/bin/env bash
# Opt-in supply-chain evidence: SBOM (CycloneDX) and known-vulnerability scan of the working tree.
# Usage: scripts/factory-scan.sh [sbom|vulns|all] [--out DIR] [--fail-on low|medium|high|critical|none] [--require]
#   sbom   write sbom.cdx.json with syft.
#   vulns  scan with grype (preferred) or osv-scanner; exit 1 when a finding at or above --fail-on (default high) exists.
#   all    both (default).
#   --require  a missing scanner is an error (exit 2); without it the step is SKIPPED with a message and exit 0, so the
#              kit adds no cost or failure for repos that did not opt in. Nothing is installed or downloaded by this script.
# Output dir: --out, else $OPEN_FACTORY_SCAN_DIR, else .open-factory/scan (gitignored by the installer). Offline-first: grype and
# osv-scanner download their vulnerability database themselves; run them from a network-allowed job, not from the agent sandbox.
# Exit: 0 ok or skipped, 1 findings at or above the threshold, 2 usage or required tool missing.
set -u
usage() { sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }
what=all out="" fail=high require=0
if [ $# -gt 0 ]; then case "$1" in sbom|vulns|all) what=$1; shift;; esac; fi
while [ $# -gt 0 ]; do
  case "$1" in
    --out) [ $# -ge 2 ] || usage; out=$2; shift;;
    --fail-on) [ $# -ge 2 ] || usage; fail=$2; shift;;
    --require) require=1;;
    -h|--help) usage;;
    *) echo "factory-scan: unknown argument $1" >&2; usage;;
  esac
  shift
done
case "$fail" in low|medium|high|critical|none) ;; *) echo "factory-scan: --fail-on must be low, medium, high, critical or none" >&2; exit 2;; esac
out=${out:-${OPEN_FACTORY_SCAN_DIR:-.open-factory/scan}}
have() { command -v "$1" >/dev/null 2>&1; }
skip() { # <tool names> -> exit 2 when required
  if [ "$require" = 1 ]; then echo "factory-scan: none of ($1) installed and --require given" >&2; exit 2; fi
  echo "factory-scan: SKIPPED ($1 not installed; opt-in step)"
}
mkdir -p "$out" || exit 2
rc=0
if [ "$what" = sbom ] || [ "$what" = all ]; then
  if have syft; then
    syft scan dir:. -o cyclonedx-json="$out/sbom.cdx.json" -q >/dev/null 2>&1 || syft dir:. -o cyclonedx-json="$out/sbom.cdx.json" -q >/dev/null 2>&1 \
      || { echo "factory-scan: syft failed" >&2; exit 2; }
    echo "factory-scan: SBOM written to $out/sbom.cdx.json"
  else skip "syft"; fi
fi
if [ "$what" = vulns ] || [ "$what" = all ]; then
  rm -f "$out/vulns.grype.json" "$out/vulns.osv.json"   # never trust a report left by an earlier run
  if have grype; then
    args=(dir:. -o json --file "$out/vulns.grype.json" -q)
    [ "$fail" = none ] || args+=(--fail-on "$fail")
    grype "${args[@]}" >/dev/null 2>&1; g=$?
    if [ "$g" = 0 ] && [ -s "$out/vulns.grype.json" ]; then echo "factory-scan: grype clean at --fail-on $fail (report: $out/vulns.grype.json)"
    elif [ "$g" = 2 ] && [ -s "$out/vulns.grype.json" ]; then echo "factory-scan: grype found vulnerabilities at or above $fail (report: $out/vulns.grype.json)"; rc=1
    else echo "factory-scan: grype failed (exit $g; database download blocked?)" >&2; exit 2; fi
  elif have osv-scanner; then
    osv-scanner scan source -r . --format json --output "$out/vulns.osv.json" >/dev/null 2>&1; g=$?
    if [ "$g" != 0 ] && [ "$g" != 1 ]; then   # osv-scanner v1 syntax as a fallback; 0 clean, 1 findings, anything else is an error
      rm -f "$out/vulns.osv.json"; osv-scanner -r --format json . >"$out/vulns.osv.json" 2>/dev/null; g=$?
    fi
    { [ "$g" = 0 ] || [ "$g" = 1 ]; } && [ -s "$out/vulns.osv.json" ] || { echo "factory-scan: osv-scanner failed (exit $g)" >&2; exit 2; }
    n=$(jq -e '[.results[]?.packages[]?.vulnerabilities[]?] | length' "$out/vulns.osv.json" 2>/dev/null) || { echo "factory-scan: osv-scanner report is not readable JSON" >&2; exit 2; }
    # osv-scanner has no severity gate: any finding counts unless --fail-on none
    if { [ "$n" -gt 0 ] || [ "$g" = 1 ]; } && [ "$fail" != none ]; then echo "factory-scan: osv-scanner found vulnerabilities (report: $out/vulns.osv.json)"; rc=1
    else echo "factory-scan: osv-scanner clean (report: $out/vulns.osv.json)"; fi
  else skip "grype or osv-scanner"; fi
fi
exit "$rc"
