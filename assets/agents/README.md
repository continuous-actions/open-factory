# Open Factory cast

Each specialist agent has a mascot. They are original characters: soft gradient bodies, big expressive eyes and a glowing halo ring that breathes, with three small orbs circling it when they work (parallel subagents). Regenerate everything with `python3 scripts/gen-avatars.py`.

| Agent | Idle | Working | Done | Blocked |
| --- | --- | --- | --- | --- |
| **Archie**<br>`architecture-researcher` | <img src="architecture-researcher.svg" width="72" alt="Archie idle"> | <img src="architecture-researcher.working.svg" width="72" alt="Archie .working"> | <img src="architecture-researcher.done.svg" width="72" alt="Archie .done"> | <img src="architecture-researcher.blocked.svg" width="72" alt="Archie .blocked"> |
| **Rusty**<br>`rust-specialist` | <img src="rust-specialist.svg" width="72" alt="Rusty idle"> | <img src="rust-specialist.working.svg" width="72" alt="Rusty .working"> | <img src="rust-specialist.done.svg" width="72" alt="Rusty .done"> | <img src="rust-specialist.blocked.svg" width="72" alt="Rusty .blocked"> |
| **Wassa**<br>`wasm-specialist` | <img src="wasm-specialist.svg" width="72" alt="Wassa idle"> | <img src="wasm-specialist.working.svg" width="72" alt="Wassa .working"> | <img src="wasm-specialist.done.svg" width="72" alt="Wassa .done"> | <img src="wasm-specialist.blocked.svg" width="72" alt="Wassa .blocked"> |
| **Warden**<br>`security-auditor` | <img src="security-auditor.svg" width="72" alt="Warden idle"> | <img src="security-auditor.working.svg" width="72" alt="Warden .working"> | <img src="security-auditor.done.svg" width="72" alt="Warden .done"> | <img src="security-auditor.blocked.svg" width="72" alt="Warden .blocked"> |
| **Beaker**<br>`test-engineer` | <img src="test-engineer.svg" width="72" alt="Beaker idle"> | <img src="test-engineer.working.svg" width="72" alt="Beaker .working"> | <img src="test-engineer.done.svg" width="72" alt="Beaker .done"> | <img src="test-engineer.blocked.svg" width="72" alt="Beaker .blocked"> |
| **Nitpick**<br>`adversarial-reviewer` | <img src="adversarial-reviewer.svg" width="72" alt="Nitpick idle"> | <img src="adversarial-reviewer.working.svg" width="72" alt="Nitpick .working"> | <img src="adversarial-reviewer.done.svg" width="72" alt="Nitpick .done"> | <img src="adversarial-reviewer.blocked.svg" width="72" alt="Nitpick .blocked"> |
| **Stamp**<br>`pr-reviewer` | <img src="pr-reviewer.svg" width="72" alt="Stamp idle"> | <img src="pr-reviewer.working.svg" width="72" alt="Stamp .working"> | <img src="pr-reviewer.done.svg" width="72" alt="Stamp .done"> | <img src="pr-reviewer.blocked.svg" width="72" alt="Stamp .blocked"> |
| **Scout**<br>`dependency-scout` | <img src="dependency-scout.svg" width="72" alt="Scout idle"> | <img src="dependency-scout.working.svg" width="72" alt="Scout .working"> | <img src="dependency-scout.done.svg" width="72" alt="Scout .done"> | <img src="dependency-scout.blocked.svg" width="72" alt="Scout .blocked"> |

## Files

For every agent `<name>` in `.claude/agents/`:

- `<name>.svg` has all states inside. Inline it and set `data-state="working|done|blocked"` on the root `<svg>` (no attribute means idle). Animations respect `prefers-reduced-motion`.
- `<name>.working.svg`, `<name>.done.svg`, `<name>.blocked.svg` are fixed-state files for `<img>` tags, where page CSS cannot reach in.
- `cast.md` is a ready-made table for the main README.

| State | Look |
| --- | --- |
| idle | Smile, slow breathing halo |
| working | Eyes up, small "o" mouth, spinning amber badge, fast halo |
| done | Happy eyes, grin, green check and confetti, green halo |
| blocked | Worried brows, wobbly mouth, red "!" badge, sweat drop, red halo |

## Adding an agent

Add an entry to `CAST` in `scripts/gen-avatars.py` (name matches the agent file, two gradient colours, a body shape and one accessory), then rerun the script.
