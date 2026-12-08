# Control mapping for security reviews

A starting point for a security team asking "what does this kit give us, and what is still ours to do". It maps kit features to common control themes. It is not a compliance attestation, and nothing here has been audited by a third party.

| Control theme | What the kit provides | Where | Still your job |
|---|---|---|---|
| Least privilege | Per-run allowlist of commands derived from the default branch's stack; secret-path deny rules; protected paths | `scripts/factory-allowlist.sh`, `.claude/settings.json`, `scripts/pr-guard-paths.sh` | Run agents under a single-purpose account with no standing production credentials |
| Isolation | Devcontainer example; lanes in separate worktrees; sandboxed agent job in the issue-to-PR workflow | `.devcontainer/`, `docs/parallel-lanes.md`, `docs/issue-to-pr.md` | Egress allowlist at the network layer; lanes share one `.git` |
| Change review | Risk tiers (T0 to T3), independent read-only reviewers, human review for T3 | `scripts/risk-tier.sh`, `docs/risk-tiers.md`, `docs/reviewer-trust.md` | Branch protection and required reviewers on the default branch |
| Audit trail | Opt-in hash-chained JSONL of agent actions, flags for insider-risk patterns, signed seals | `docs/audit-log.md`, `scripts/audit-report.sh`, `scripts/audit-seal.sh` | Ship logs off-host as written, keep them append-only, alert on exit 1 and 3 |
| Supply chain | Opt-in SBOM and vulnerability scan; risk tiers flag lockfile and build-file changes | `scripts/factory-scan.sh`, `docs/risk-tiers.md` | Licence policy checks and scanner database updates (the script installs nothing) |
| Cost and usage | Per-run usage records and totals | `scripts/factory-run.sh --usage-total` | Vendor-side budgets; Codex and Gemini cost is not reported |
| Change evidence | Run records and run evidence per task | `docs/run-evidence.md`, `.factory/runs/` | Retention policy |

Gaps stated plainly: no signed releases of the kit itself, no shipped SIEM shipper configs (documented, unverified), and hook payload shapes for Codex and Cursor are unverified against a live session.
