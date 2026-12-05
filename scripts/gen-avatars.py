#!/usr/bin/env python3
"""Generate the Open Factory agent avatars into assets/agents/.

Usage: python3 scripts/gen-avatars.py   (stdlib only, deterministic output)

Per agent it writes <name>.svg (all states inside, switch with data-state on the
root element when inlined) plus <name>.working.svg, .done.svg and .blocked.svg
for use in <img> tags, where CSS and attributes of the host page cannot reach in.
"""
import pathlib
import xml.etree.ElementTree as ET

INK = "#1c1633"
OUT = pathlib.Path(__file__).resolve().parent.parent / "assets" / "agents"

BLOB = "M64 28C96 26 112 50 110 76C108 102 88 116 64 116C38 116 18 102 18 76C18 50 34 30 64 28Z"


def gear(c):
    teeth = "".join(
        f'<rect x="57" y="18" width="14" height="16" rx="4" transform="rotate({a} 64 72)" fill="url(#GID)"/>'
        for a in range(0, 360, 45)
    )
    return teeth + '<circle cx="64" cy="72" r="42" fill="url(#GID)"/>'


# name: (title, tagline, color1, color2, body-svg, front-accessory-svg, back-accessory-svg)
CAST = {
    "architecture-researcher": (
        "Archie", "Maps the territory before anyone builds", "#2563eb", "#67e8f9",
        '<path d="M64 20C92 20 108 52 108 82C108 106 88 118 64 118C40 118 20 106 20 82C20 52 36 20 64 20Z" fill="url(#GID)"/>',
        f'<g fill="none" stroke="{INK}" stroke-width="3"><circle cx="46" cy="68" r="14"/><circle cx="82" cy="68" r="14"/><path d="M60 68h8"/></g>'
        '<path d="M64 22V14" stroke="#1c1633" stroke-width="3" stroke-linecap="round"/><circle cx="64" cy="11" r="6" fill="#fde047" stroke="#1c1633" stroke-width="2.5"/>',
        "",
    ),
    "rust-specialist": (
        "Rusty", "Writes the idiomatic Rust, borrow checker and all", "#c2410c", "#fb923c",
        gear("#c2410c"),
        f'<path d="M24 54Q64 44 104 54" fill="none" stroke="{INK}" stroke-width="5" stroke-linecap="round"/>'
        f'<g fill="#bde6ff" fill-opacity=".55" stroke="{INK}" stroke-width="4"><circle cx="46" cy="68" r="14"/><circle cx="82" cy="68" r="14"/></g>',
        "",
    ),
    "wasm-specialist": (
        "Wassa", "Makes it run in the browser and everywhere else", "#7c3aed", "#e879f9",
        f'<path d="M64 24L104 47V93L64 116L24 93V47Z" fill="url(#GID)" stroke="url(#GID)" stroke-width="12" stroke-linejoin="round"/>',
        '<g fill="none" stroke="#fde047" stroke-width="5" stroke-linecap="round" stroke-linejoin="round"><path d="M50 40L40 50L50 60" transform="translate(0 -22)"/><path d="M78 18L88 28L78 38"/></g>',
        "",
    ),
    "security-auditor": (
        "Warden", "Assumes the worst so you do not have to", "#059669", "#6ee7b7",
        '<path d="M22 34Q64 18 106 34V74Q106 104 64 120Q22 104 22 74Z" fill="url(#GID)" stroke="#0f2a4a" stroke-width="5" stroke-linejoin="round"/>',
        f'<g fill="#fff" fill-opacity=".25" stroke="{INK}" stroke-width="4" stroke-linecap="round"><circle cx="100" cy="98" r="12"/><path d="M109 107L120 118"/></g>'
        '<path d="M64 30l3 6 7 1-5 5 1 7-6-3-6 3 1-7-5-5 7-1z" fill="#fde047" transform="translate(0 -4) scale(1)"/>',
        "",
    ),
    "test-engineer": (
        "Beaker", "Breaks things on purpose, politely", "#65a30d", "#d9f99d",
        '<path d="M50 20H78V48C100 60 112 78 108 96C104 114 88 118 64 118C40 118 24 114 20 96C16 78 28 60 50 48Z" fill="url(#GID)"/>',
        '<g fill="#fff" fill-opacity=".85"><circle cx="58" cy="10" r="5"/><circle cx="72" cy="5" r="3.5"/><circle cx="80" cy="13" r="2.5"/></g>'
        f'<rect x="46" y="18" width="36" height="6" rx="3" fill="{INK}"/>',
        "",
    ),
    "adversarial-reviewer": (
        "Nitpick", "Argues with your code so production does not", "#ff3d6e", "#ff9f43",
        f'<path d="{BLOB}" fill="url(#GID)"/>',
        '<path d="M28 34L36 10L52 30ZM100 34L92 10L76 30Z" fill="#c2185b"/>',
        "",
    ),
    "pr-reviewer": (
        "Stamp", "Final say before anything merges", "#facc15", "#eab308",
        '<rect x="18" y="32" width="92" height="86" rx="30" fill="url(#GID)"/>',
        f'<g fill="{INK}"><rect x="55" y="6" width="18" height="14" rx="6"/><rect x="40" y="18" width="48" height="10" rx="5"/></g>',
        "",
    ),
    "dependency-scout": (
        "Scout", "Quick fact-finder, back before you blink", "#0891b2", "#22d3ee",
        f'<path d="{BLOB}" fill="url(#GID)" transform="translate(64 76) scale(.9) translate(-64 -76)"/>',
        f'<path d="M30 50L64 4L98 50Z" fill="{INK}"/><path d="M24 50H104" stroke="{INK}" stroke-width="7" stroke-linecap="round"/><circle cx="64" cy="8" r="4" fill="#fde047"/>'
        f'<g fill="{INK}"><rect x="38" y="106" width="20" height="12" rx="6"/><rect x="70" y="106" width="20" height="12" rx="6"/></g>',
        "",
    ),
}

# Extra drawings only for some states: name -> state -> svg
EXTRA = {
    "adversarial-reviewer": {
        s: f'<path d="M80 54L96 46" stroke="{INK}" stroke-width="4" stroke-linecap="round"/>' for s in ("idle", "working")
    },
    "pr-reviewer": {
        "done": '<g transform="rotate(-12 107 115)"><rect x="96" y="104" width="22" height="22" rx="6" fill="#fff" fill-opacity=".95"/>'
                '<path d="M100 115l5 5 9-11" fill="none" stroke="#16a34a" stroke-width="3.5" stroke-linecap="round" stroke-linejoin="round"/></g>'
    },
}


def eyes(state):
    if state == "done":
        return f'<g fill="none" stroke="{INK}" stroke-width="4.5" stroke-linecap="round"><path d="M38 72Q46 60 54 72"/><path d="M74 72Q82 60 90 72"/></g>'
    dx, dy = {"working": (3, -3), "blocked": (0, 3)}.get(state, (0, 0))
    r = 5.5 if state != "blocked" else 4.5
    out = "".join(
        f'<circle cx="{cx}" cy="68" r="11" fill="#fff"/><circle cx="{cx + dx}" cy="{68 + dy}" r="{r}" fill="{INK}"/>'
        f'<circle cx="{cx + dx + 2}" cy="{68 + dy - 2}" r="1.8" fill="#fff"/>'
        for cx in (46, 82)
    )
    if state == "blocked":  # worried brows: inner ends raised
        out += f'<g stroke="{INK}" stroke-width="3.5" stroke-linecap="round"><path d="M35 60L54 52"/><path d="M93 60L74 52"/></g>'
    return out


def mouth(state):
    if state == "working":
        return f'<ellipse cx="64" cy="91" rx="5" ry="4" fill="{INK}"/>'
    if state == "done":
        return f'<path d="M50 84Q64 106 78 84Z" fill="{INK}"/><path d="M57 94Q64 90 71 94Q64 99 57 94Z" fill="#ff6b8b"/>'
    if state == "blocked":
        return f'<path d="M52 94q4-5 8 0t8 0t8 0" fill="none" stroke="{INK}" stroke-width="3.5" stroke-linecap="round"/>'
    return f'<path d="M52 86Q64 98 76 86" fill="none" stroke="{INK}" stroke-width="4" stroke-linecap="round"/>'


BADGES = {
    "working": '<g class="of-badge"><circle cx="108" cy="22" r="15" fill="#fbbf24" stroke="#fff" stroke-width="3"/>'
               f'<g class="of-spin"><path d="M108 14A8 8 0 1 1 100.5 25" fill="none" stroke="{INK}" stroke-width="4" stroke-linecap="round"/></g></g>'
               # three mini-orbs on the ring: the parallel subagents
               '<g class="of-orbit"><circle cx="64" cy="7" r="5" fill="#fff" stroke="url(#GID)" stroke-width="2.5"/>'
               '<circle cx="113" cy="92" r="5" fill="#fff" stroke="url(#GID)" stroke-width="2.5"/>'
               '<circle cx="15" cy="92" r="5" fill="#fff" stroke="url(#GID)" stroke-width="2.5"/></g>',
    "done": '<g class="of-badge"><circle cx="108" cy="22" r="15" fill="#22c55e" stroke="#fff" stroke-width="3"/>'
            '<path d="M101 22l5 5 9-10" fill="none" stroke="#fff" stroke-width="3.5" stroke-linecap="round" stroke-linejoin="round"/></g>'
            '<g><circle cx="12" cy="28" r="4.5" fill="#fde047"/><circle cx="22" cy="12" r="4" fill="#f472b6"/><circle cx="118" cy="66" r="4" fill="#60a5fa"/><path d="M8 60l5 5M13 60l-5 5" stroke="#fb923c" stroke-width="2.5" stroke-linecap="round"/></g>',
    "blocked": '<g class="of-badge"><circle cx="108" cy="22" r="15" fill="#ef4444" stroke="#fff" stroke-width="3"/>'
               '<path d="M108 14V24" stroke="#fff" stroke-width="3.5" stroke-linecap="round"/><circle cx="108" cy="30" r="2.2" fill="#fff"/></g>'
               '<path d="M31 46q-7 10 0 15q7-5 0-15z" fill="#7dd3fc" stroke="#fff" stroke-width="1.5"/>',
}

STYLE = """<style>
.of-s-working,.of-s-done,.of-s-blocked,.of-orbit{display:none}
svg[data-state=working] .of-s-idle,svg[data-state=done] .of-s-idle,svg[data-state=blocked] .of-s-idle{display:none}
svg[data-state=working] .of-s-working,svg[data-state=done] .of-s-done,svg[data-state=blocked] .of-s-blocked{display:inline}
svg[data-state=working] .of-orbit{display:inline}
.of-halo,.of-orbit{transform-origin:64px 64px}
.of-spin{transform-origin:108px 22px}
svg[data-state=blocked] .of-halo{stroke:#ef4444;stroke-opacity:.7}
svg[data-state=done] .of-halo{stroke:#22c55e;stroke-opacity:.7}
@media (prefers-reduced-motion:no-preference){
.of-halo{animation:of-breathe 3s ease-in-out infinite}
.of-body{animation:of-bob 3s ease-in-out infinite;transform-origin:64px 118px}
.of-eyes{animation:of-blink 5s infinite;transform-origin:64px 68px}
svg[data-state=working] .of-halo{animation-duration:1s}
svg[data-state=working] .of-spin{animation:of-spin 1.2s linear infinite}
svg[data-state=working] .of-orbit{animation:of-spin 3s linear infinite}
svg[data-state=blocked] .of-halo{animation:none}
svg[data-state=blocked] .of-body{animation:of-shake .6s ease-in-out infinite}
svg[data-state=done] .of-body{animation:of-hop 1.2s ease-in-out infinite}}
@keyframes of-breathe{50%{transform:scale(1.04);stroke-opacity:.6}}
@keyframes of-bob{50%{transform:scale(1.02,.98)}}
@keyframes of-blink{0%,94%,100%{transform:scaleY(1)}97%{transform:scaleY(.1)}}
@keyframes of-spin{to{transform:rotate(360deg)}}
@keyframes of-shake{25%{transform:translateX(-2px)}75%{transform:translateX(2px)}}
@keyframes of-hop{40%{transform:translateY(-6px) scale(.97,1.04)}70%{transform:translateY(0) scale(1.04,.96)}}
</style>"""


def build(name, forced=None):
    title, tag, c1, c2, body, front, back = CAST[name]
    attr = f' data-state="{forced}"' if forced else ""
    gid = "g-" + name
    label = f"{title}, the {name.replace('-', ' ')} agent" + (f" ({forced})" if forced else "")
    states = ""
    for s in ("idle", "working", "done", "blocked"):
        st = None if s == "idle" else s
        states += (f'<g class="of-s-{s}"><g class="of-eyes">{eyes(st)}</g>{mouth(st)}{BADGES.get(s, "")}'
                   f'{EXTRA.get(name, {}).get(s, "")}</g>')
    svg = f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 128 128" width="128" height="128" role="img" aria-label="{label}"{attr}>
<title>{label}: {tag}</title>
{STYLE}
<defs><linearGradient id="GID" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="{c1}"/><stop offset="1" stop-color="{c2}"/></linearGradient>
<filter id="GID-blur" x="-30%" y="-30%" width="160%" height="160%"><feGaussianBlur stdDeviation="7"/></filter></defs>
<circle class="of-halo" cx="64" cy="64" r="57" fill="none" stroke="url(#GID)" stroke-width="5" stroke-opacity=".45"/>
<circle cx="64" cy="76" r="40" fill="url(#GID)" opacity=".5" filter="url(#GID-blur)"/>
<g class="of-body">{back}{body}<ellipse cx="44" cy="46" rx="14" ry="7" fill="#fff" fill-opacity=".3" transform="rotate(-25 44 46)" filter="url(#GID-blur)"/>{states}{front}</g>
</svg>
""".replace("GID", gid)
    ET.fromstring(svg)  # fail loudly on malformed output
    return svg


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    rows = ["| Avatar | Agent | Role |", "| --- | --- | --- |"]
    for name, spec in CAST.items():
        (OUT / f"{name}.svg").write_bytes(build(name).encode())
        for s in ("working", "done", "blocked"):
            (OUT / f"{name}.{s}.svg").write_bytes(build(name, s).encode())
        rows.append(f'| <img src="assets/agents/{name}.svg" width="64" alt="{spec[0]}"> | **{spec[0]}** (`{name}`) | {spec[1]} |')
    note = "<!-- Paths are relative to the repo root; paste into the root README. -->\n"
    (OUT / "cast.md").write_text(note + "\n".join(rows) + "\n")


if __name__ == "__main__":
    main()
