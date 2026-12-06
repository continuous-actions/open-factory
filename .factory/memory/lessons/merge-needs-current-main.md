id: merge-needs-current-main
kind: heuristic
status: active
source: failed-check
evidence: PR 85: main went red after a merge on a stale head
scope: scripts/**,.github/**,*.md
tags: merge,ci
confidence: high
created: 2026-12-06
---
Before merging a PR, confirm its head contains current main and CI ran on that head (scripts/safe-merge.sh enforces it; exit 4 means behind main).
