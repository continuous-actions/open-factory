# Review an agent's pull request

You do not need to read every line. Check these, in order.

1. **Does the description say what and why, in plain words?** If not, ask for a rewrite.
2. **Are the automatic checks (CI, shown at the bottom of the PR) green?** A red check means it is not ready. No checks at all means nothing ran automatically, so treat it as not verified.
3. **Does the report list what was verified and what was marked UNVERIFIED?** Anything UNVERIFIED is a risk you are accepting. Ask for it to be checked if it matters.
4. **Did an independent reviewer look at it, and what did they find?** The report should list findings accepted and rejected with reasons.
5. **Is the change the size you expected?** Many unrelated files changed means scope crept. Ask why.
6. **Does it touch anything sensitive?** Secrets, permissions, hooks, CI settings, dependencies, public APIs, data formats. Look at those files yourself or ask a developer: `.claude/settings.json`, `.claude/hooks/`, `.agents/hooks/` and the other tools' hook configs, `.github/workflows/`, `Cargo.toml` and `Cargo.lock`, `AGENTS.md`.

If all six are fine, approve. If unsure, ask in the agent session that made the PR (or in a PR comment, if your team has set up a GitHub agent integration such as claude-code-action) and expect an answer with evidence.

Merging is your decision. The `land-pr` skill can merge for you after CI and an independent review. On Claude Code it only runs when you start it; on other tools that is a written rule, not enforced. Branch protection on `main` is what makes the approval step binding.
