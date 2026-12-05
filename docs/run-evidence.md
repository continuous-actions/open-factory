# Run evidence

Every significant run leaves a record in the repo so a human (or the next agent) can audit it, resume it, and judge whether a self-merge was defensible. The `audit-deliver` skill writes it; the PR description repeats a short "Run evidence" section.

Path: `.factory/runs/<yyyymmdd-hhmm>-<slug>.json`. Commit it with the change.

```json
{
  "goal": "Add slugify to the text crate",
  "status": "built",
  "acceptance": ["slugify lowercases and collapses separators", "tests cover empty input"],
  "checks": [
    {"name": "cargo fmt --all -- --check", "result": "PASS"},
    {"name": "cargo test --workspace", "result": "PASS"},
    {"name": "cargo check --target wasm32-unknown-unknown", "result": "UNVERIFIED", "why": "target not installed"}
  ],
  "reviews": [
    {"agent": "adversarial-reviewer", "model": "sonnet", "verdict": "APPROVE",
     "accepted": ["add test for leading separators"], "rejected": [{"finding": "use regex crate", "why": "new dependency not justified"}]}
  ],
  "usage": {"reviewers_started": 1, "models": ["sonnet"], "tokens": null, "cost_usd": null, "note": "usage not reported by the tool"}
}
```

Rules: `result` is `PASS`, `FAIL`, `UNVERIFIED` or `N/A` (for example wasm checks on a non-wasm crate); give `why` for anything but `PASS`. `status` is `built` or `blocked` (with `blocked_on` saying what). A check is `PASS` only if you ran it and saw it pass. Never write secrets or `.env` contents into a record.

## Review depth and cost

Multi-agent review is the main cost driver. `audit-deliver` sizes the diff first: a small, non-sensitive change gets one reviewer on a cheaper model; large or sensitive changes (hooks, permissions, CI, secrets, input or filesystem handling, `unsafe`, dependencies, build scripts, the installer, instruction files) get the full parallel review. Every report ends with a usage line so the cost of autonomy stays visible.
