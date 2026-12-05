# Runbooks

Short, step-by-step guides for situations that come up again and again. Humans can follow them, and agents can be pointed at the one that matches the problem.

| Runbook | Use it when |
|---|---|
| [Write a prompt that works](prompting.md) | The agent built the wrong thing, or you are about to type a long correction |
| [Fix a blocked or failing run](troubleshooting.md) | A hook blocked something, CI is red, or the installer left `*.factory-new` files |
| [Review an agent's pull request](review-a-pr.md) | You are the person who approves or merges, developer or not |
| [Start and check an overnight run](overnight-checklist.md) | You are about to leave the agent working unattended |

Keep runbooks short and factual. When something in one is out of date, fix it in the same pull request that changed the behavior.
