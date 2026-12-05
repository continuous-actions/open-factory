# Review an agent's pull request

You do not need to read every line. Check these, in order.

1. **Does the description say what and why, in plain words?** If not, ask for a rewrite.
2. **Is CI green?** A red check means it is not ready.
3. **Does the report list what was verified and what was marked UNVERIFIED?** Anything UNVERIFIED is a risk you are accepting. Ask for it to be checked if it matters.
4. **Did an independent reviewer look at it, and what did they find?** The report should list findings accepted and rejected with reasons.
5. **Is the change the size you expected?** Many unrelated files changed means scope crept. Ask why.
6. **Does it touch anything sensitive?** Secrets, permissions, hooks, CI settings, dependencies, public APIs, data formats. Look at those files yourself.

If all six are fine, approve. If unsure, ask the agent a question in the PR; it should answer with evidence.

Merging is your decision. The `land-pr` skill can merge for you after CI and an independent review, but only when you start it.
