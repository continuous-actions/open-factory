#!/usr/bin/env bash
# Re-render the diagram PNGs: needs @mermaid-js/mermaid-cli (mmdc). Usage: assets/diagrams/render.sh
set -euo pipefail
cd "$(dirname "$0")"
for f in *.mmd; do
  n="${f%.mmd}"
  mmdc -i "$f" -o "$n.png" -b white -s 2 -t default >/dev/null
done
