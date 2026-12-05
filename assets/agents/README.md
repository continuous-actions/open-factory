# Open Factory cast

One mascot per agent in `.claude/agents/`: bold flat shapes, thick ink features and a different face for every state. The style won a blind five-way jury, see [directions/JURY.md](directions/JURY.md). All five candidate directions (flat, pixel, doodle, glossy, mask) live in `directions/`.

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

For every agent `<name>`: `<name>.svg` (idle), `<name>.working.svg`, `<name>.done.svg`, `<name>.blocked.svg`. `cast.md` is a ready-made table for the root README (paths are relative to the repo root).

| State | Look |
| --- | --- |
| idle | Signature face per agent |
| working | Focused brows, eyes up, leaning, motion marks, yellow spinner badge |
| done | Happy eyes, grin, confetti, green check badge |
| blocked | Worried brows, wobbly mouth, sweat drop, slumped, red "!" badge |

## Motion

Every SVG animates itself with CSS inside the file, so it works in a plain `<img>` tag on GitHub, in docs and in the dashboard. Idle breathes and blinks (each agent on its own rhythm), working runs a busy action tied to the role's prop (Rusty's gear spins, Warden sweeps the magnifier, Stamp stamps, Beaker's bubbles rise, Nitpick's horns wiggle, Wassa's brackets pulse, Archie's lenses pulse, Scout looks around), done hops three times then settles while the confetti keeps drifting up, blocked shakes in bursts and drips a sweat drop. Everything sits inside `@media (prefers-reduced-motion: no-preference)`, so reduced-motion viewers get the still poses. Only `transform` and `opacity` animate. Files are about 1.5 to 4 KB each. Use them through `<img>` only: class and keyframe names are generic and would clash if pasted inline into one page.

Red and green are reserved for state. Regenerate everything with `python3 scripts/gen-directions.py` (stdlib only; it validates every SVG as XML).

## Adding an agent

Add an entry to `CAST` in `scripts/gen-directions.py`: title, colour, silhouette polygon and accessory primitives. Rerun the script.
