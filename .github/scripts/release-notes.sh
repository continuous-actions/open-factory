#!/usr/bin/env bash
# Print the CHANGELOG.md section for a version (argument like v0.1.0 or 0.1.0).
set -euo pipefail
ver="${1:?usage: release-notes.sh <version>}"
ver="${ver#v}"
notes=$(awk -v v="$ver" '
  /^## \[/ { if (on) exit; if (index($0, "## [" v "]") == 1) { on = 1; next } }
  on { print }
' CHANGELOG.md)
if [ -z "$(printf '%s' "$notes" | tr -d '[:space:]')" ]; then
  echo "no CHANGELOG.md section for ${ver}" >&2
  exit 1
fi
printf '%s\n' "$notes"
