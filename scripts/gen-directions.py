#!/usr/bin/env python3
"""Generate five alternative avatar directions for the Open Factory cast.

Usage: python3 scripts/gen-directions.py   (stdlib only, deterministic)
Writes assets/agents/directions/<direction>/<agent>[.working|.done|.blocked].svg
Directions: flat, pixel, doodle, glossy, mask.
"""
import math, pathlib, random
import xml.etree.ElementTree as ET

OUT = pathlib.Path(__file__).resolve().parent.parent / "assets" / "agents" / "directions"
INK = "#1c1633"
STATES = ("idle", "working", "done", "blocked")
C = (64, 72)


def circle(r=44, cx=64, cy=72):
    return [(cx + r * math.cos(t), cy + r * math.sin(t)) for t in [i * math.tau / 96 for i in range(96)]]

def egg():
    pts = []
    for i in range(96):
        t = i * math.tau / 96
        pts.append((64 + 42 * math.sin(t) * (1 - 0.18 * math.cos(t)), 70 - 46 * math.cos(t)))
    return pts

def squircle():
    pts = []
    for i in range(96):
        t = i * math.tau / 96
        c, s = math.cos(t), math.sin(t)
        pts.append((64 + 46 * math.copysign(abs(c) ** 0.5, c), 74 + 44 * math.copysign(abs(s) ** 0.5, s)))
    return pts

def gear():
    pts = []
    for i in range(160):
        t = i * math.tau / 160
        pts.append((64 + (40 + 7 * math.tanh(5 * math.sin(8 * t))) * math.cos(t), 72 + (40 + 7 * math.tanh(5 * math.sin(8 * t))) * math.sin(t)))
    return pts

def blob():
    pts = []
    for i in range(96):
        t = i * math.tau / 96
        r = 42 + 5 * math.sin(3 * t + 1) + 3 * math.sin(5 * t)
        pts.append((64 + r * math.cos(t), 74 + r * math.sin(t)))
    return pts

HEX = [(64, 22), (106, 46), (106, 96), (64, 118), (22, 96), (22, 46)]
SHIELD = [(22, 34), (64, 24), (106, 34), (106, 74), (96, 98), (64, 118), (32, 98), (22, 74)]
FLASK = [(50, 22), (78, 22), (78, 48), (104, 80), (108, 100), (96, 116), (32, 116), (20, 100), (24, 80), (50, 48)]

# name: (title, color, polygon, accessory primitives)
CAST = {
    "architecture-researcher": ("Archie", "#3b82f6", egg(), [
        ("stroke", "M64 26V12"), ("dot", 64, 10, 5), ("ring", 46, 66, 14), ("ring", 82, 66, 14), ("stroke", "M60 66h8")]),
    "rust-specialist": ("Rusty", "#c2410c", gear(), [
        ("stroke", "M24 54Q64 44 104 54"), ("ring", 46, 66, 14), ("ring", 82, 66, 14)]),
    "wasm-specialist": ("Wassa", "#8b5cf6", HEX, [
        ("accent", "M48 8L38 18L48 28"), ("accent", "M80 8L90 18L80 28")]),
    "security-auditor": ("Warden", "#0f766e", SHIELD, [
        ("ring", 100, 100, 12), ("stroke", "M109 109L120 120")]),
    "test-engineer": ("Beaker", "#a16207", FLASK, [
        ("stroke", "M46 20H82"), ("dot", 58, 10, 5), ("dot", 72, 5, 3.5), ("dot", 80, 13, 2.5)]),
    "adversarial-reviewer": ("Nitpick", "#ec4899", blob(), [
        ("fill", "M28 36L36 10L54 30Z"), ("fill", "M100 36L92 10L74 30Z"), ("stroke", "M80 52L98 44")]),
    "pr-reviewer": ("Stamp", "#facc15", squircle(), [
        ("fill", "M54 6H74V20H54Z"), ("fill", "M40 18H88V28H40Z")]),
    "dependency-scout": ("Scout", "#06b6d4", circle(), [
        ("fill", "M30 50L64 4L98 50Z"), ("stroke", "M24 50H104")]),
}


def mix(hexc, other, a):
    h = hexc.lstrip("#"); o = other.lstrip("#")
    c = [int(int(h[i:i + 2], 16) * (1 - a) + int(o[i:i + 2], 16) * a) for i in (0, 2, 4)]
    return "#%02x%02x%02x" % tuple(c)

def poly(pts):
    return "M" + "L".join(f"{x:.1f} {y:.1f}" for x, y in pts) + "Z"

def acc(prims, ink, accent, sw, mode):
    """mode: 'solid' (fills allowed) or 'line' (everything outlined)."""
    out = ""
    for p in prims:
        k = p[0]
        if k == "stroke":
            out += f'<path d="{p[1]}" fill="none" stroke="{ink}" stroke-width="{sw}" stroke-linecap="round"/>'
        elif k == "accent":
            out += f'<path d="{p[1]}" fill="none" stroke="{accent}" stroke-width="{sw + 1}" stroke-linecap="round" stroke-linejoin="round"/>'
        elif k == "fill":
            f = ink if mode == "solid" else "none"
            out += f'<path d="{p[1]}" fill="{f}" stroke="{ink}" stroke-width="{sw}" stroke-linejoin="round"/>'
        elif k == "dot":
            f = accent if mode == "solid" else "none"
            out += f'<circle cx="{p[1]}" cy="{p[2]}" r="{p[3]}" fill="{f}" stroke="{ink}" stroke-width="{sw * .6}"/>'
        elif k == "ring":
            out += f'<circle cx="{p[1]}" cy="{p[2]}" r="{p[3]}" fill="none" stroke="{ink}" stroke-width="{sw}"/>'
    return out

def wrap(name, state, bg, body, label_style, style=""):
    t = CAST[name][0]
    label = f"{t}, the {name.replace('-', ' ')} agent" + ("" if state == "idle" else f" ({state})")
    vb = "-6 -12 140 140" if style else "0 0 128 128"  # animated avatars get headroom for hops
    svg = (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="{vb}" width="128" height="128" role="img" aria-label="{label}">'
           f'<title>{label}</title>{style}{bg}{body}</svg>\n')
    ET.fromstring(svg)
    return svg


# ---------- A: flat geometric (jury winner) ----------
IDLE_MOUTH = {  # signature expression per agent
    "adversarial-reviewer": f'<path d="M52 90Q64 94 78 84" fill="none" stroke="{INK}" stroke-width="6" stroke-linecap="round"/>',
    "pr-reviewer": f'<path d="M54 90H74" stroke="{INK}" stroke-width="6" stroke-linecap="round"/>',
    "dependency-scout": f'<path d="M52 84H76A12 12 0 0 1 52 84Z" fill="{INK}"/>',
    "test-engineer": f'<path d="M50 86Q64 100 78 86" fill="none" stroke="{INK}" stroke-width="6" stroke-linecap="round"/>',
    "security-auditor": f'<path d="M54 90H74" stroke="{INK}" stroke-width="6" stroke-linecap="round"/>',
}
EYE_R = {"dependency-scout": 8.5, "test-engineer": 6, "adversarial-reviewer": 6.5, "security-auditor": 6}

ANIM_COMMON = """
@media (prefers-reduced-motion:no-preference){
.b{transform-origin:64px 118px}
.ey{transform-origin:64px 68px;animation:blink 4.6s infinite}
.pr>*{transform-box:fill-box;transform-origin:center}
@keyframes blink{0%,93%,100%{transform:scaleY(1)}96%{transform:scaleY(.08)}}
@keyframes spin{to{transform:rotate(360deg)}}
@keyframes rise{0%{transform:translateY(0);opacity:0}20%{opacity:1}100%{transform:translateY(-10px);opacity:0}}
@keyframes pop{0%,100%{transform:scale(1)}50%{transform:scale(1.12)}}
"""
ANIM_STATE = {
    "idle": ".b{animation:breathe 3.4s ease-in-out infinite}@keyframes breathe{50%{transform:scale(1.045,.95) rotate(1.5deg)}}",
    "working": ".b{animation:work .7s ease-in-out infinite}@keyframes work{50%{transform:translateY(-3px)}}"
               ".sp{transform-origin:108px 22px;animation:spin .9s linear infinite}"
               ".mk{animation:dash .8s linear infinite}@keyframes dash{0%{transform:translateX(0);opacity:.8}100%{transform:translateX(-8px);opacity:0}}",
    "done": ".b{animation:hop 1s ease-in-out 3 forwards}@keyframes hop{0%{transform:scale(1.05,.94)}40%{transform:translateY(-9px) scale(.97,1.04)}70%{transform:translateY(0)scale(1.05,.94)}100%{transform:none}}"
            ".cf{animation:rise 1.4s ease-out infinite}.cf:nth-child(2){animation-delay:.35s}.cf:nth-child(3){animation-delay:.7s}.cf:nth-child(4){animation-delay:1s}"
            ".bd{transform-origin:108px 22px;animation:pop 1s ease-in-out infinite}",
    "blocked": ".b{animation:shake 1.6s ease-in-out infinite}@keyframes shake{0%,40%,100%{transform:translateX(0) rotate(0)}10%{transform:translateX(-4px) rotate(-2deg)}20%{transform:translateX(4px) rotate(2deg)}30%{transform:translateX(-3px) rotate(-1deg)}}"
               ".dr{animation:drip 1.6s ease-in infinite}@keyframes drip{0%{transform:translateY(-4px);opacity:0}25%{opacity:1}100%{transform:translateY(14px);opacity:0}}"
               ".bd{transform-origin:108px 22px;animation:pop .8s ease-in-out infinite}",
}
# the busy action tied to each role's prop (children of .pr, 1-based) while working; subtle loops when idle
ANIM_PROP = {
    "architecture-researcher": {"working": ".pr>:nth-child(3){animation:pop .8s ease-in-out infinite}.pr>:nth-child(4){animation:pop .8s ease-in-out .4s infinite}.pr>:nth-child(2){animation:pop .4s ease-in-out infinite}",
                                "idle": ".pr>:nth-child(2){animation:pop 1.6s ease-in-out infinite}"},
    "rust-specialist": {"idle": ".pr>:nth-child(1){animation:pop 3s ease-in-out infinite}", "working": ".sh{transform-origin:64px 72px;animation:spin 3s linear infinite}"},
    "wasm-specialist": {"working": ".pr>:nth-child(1){animation:lt .6s ease-in-out infinite}.pr>:nth-child(2){animation:rt .6s ease-in-out infinite}@keyframes lt{50%{transform:translateX(-6px) rotate(-8deg)}}@keyframes rt{50%{transform:translateX(6px) rotate(8deg)}}",
                        "idle": ".pr>:nth-child(1){animation:lt 2.4s ease-in-out infinite}.pr>:nth-child(2){animation:rt 2.4s ease-in-out infinite}@keyframes lt{50%{transform:translateX(-3px)}}@keyframes rt{50%{transform:translateX(3px)}}"},
    "security-auditor": {"idle": ".pr{animation:nudge 3s ease-in-out infinite}@keyframes nudge{50%{transform:translate(-3px,-2px)}}", "working": ".pr{animation:scan 1.4s ease-in-out infinite}@keyframes scan{0%,100%{transform:translate(0,0)}50%{transform:translate(-26px,-22px)}}"},
    "test-engineer": {"working": ".pr>:nth-child(n+2){animation:rise .9s ease-out infinite}.pr>:nth-child(3){animation-delay:.3s}.pr>:nth-child(4){animation-delay:.6s}",
                      "idle": ".pr>:nth-child(n+2){animation:rise 2.4s ease-out infinite}.pr>:nth-child(3){animation-delay:.8s}.pr>:nth-child(4){animation-delay:1.6s}"},
    "adversarial-reviewer": {"working": ".pr>:nth-child(-n+2){transform-origin:50% 100%;animation:wig .35s ease-in-out infinite}@keyframes wig{50%{transform:rotate(7deg)}}.pr>:nth-child(3){animation:brow .8s ease-in-out infinite}@keyframes brow{50%{transform:translateY(-4px)}}",
                             "idle": ".pr>:nth-child(3){animation:brow 3s ease-in-out infinite}@keyframes brow{50%{transform:translateY(-3px)}}"},
    "pr-reviewer": {"working": ".pr{animation:stamp .8s ease-in infinite}@keyframes stamp{0%,60%,100%{transform:translateY(0)}75%{transform:translateY(8px)}}.b{animation:stampb .8s ease-in infinite}@keyframes stampb{0%,60%,100%{transform:scale(1)}75%{transform:scale(1.05,.93)}}",
                    "idle": ".pr{animation:lift 3s ease-in-out infinite}@keyframes lift{50%{transform:translateY(-2px)}}"},
    "dependency-scout": {"working": ".pr{transform-origin:64px 50px;animation:tilt 1.4s ease-in-out infinite}@keyframes tilt{0%,100%{transform:translateX(-3px) rotate(-4deg)}50%{transform:translateX(3px) rotate(4deg)}}.ey{animation:look 1.4s ease-in-out infinite}@keyframes look{0%,100%{transform:translateX(-3px)}50%{transform:translateX(3px)}}",
                         "idle": ".pr{transform-origin:64px 50px;animation:tilt 4s ease-in-out infinite}@keyframes tilt{0%,100%{transform:rotate(-2deg)}50%{transform:rotate(2deg)}}"},
}

def anim_css(name, state):
    k = list(CAST).index(name)
    sync = f".b{{animation-delay:-{(k * 0.37) % 3:.2f}s}}.ey{{animation-duration:{3.9 + 0.2 * k:.1f}s;animation-delay:-{k * 0.6:.1f}s}}" if state in ("idle", "working") and not (name in ("dependency-scout", "pr-reviewer") and state == "working") else ""
    return "<style>" + ANIM_COMMON + ANIM_STATE[state] + ANIM_PROP.get(name, {}).get(state, "") + sync + "}</style>"


def flat(name, state):
    t, col, pts, prims = CAST[name]
    s = poly(pts)
    lean = {"working": ' transform="rotate(-4 64 118)"', "blocked": ' transform="translate(0 5) scale(1 .95)"'}.get(state, "")
    body = f'<g{lean}><g class="b"><path class="sh" d="{s}" fill="{col}" stroke="{col}" stroke-width="8" stroke-linejoin="round"/>'
    body += '<g class="pr">' + acc(prims, INK, "#ffe14d", 5, "solid") + '</g>'
    ex = {"idle": (0, 0), "working": (3, -3), "done": (0, 0), "blocked": (0, 2)}[state]
    if state == "done":
        body += f'<g fill="none" stroke="{INK}" stroke-width="6" stroke-linecap="round"><path d="M38 70Q46 60 54 70"/><path d="M74 70Q82 60 90 70"/></g>'
    else:
        r = EYE_R.get(name, 7)
        r = r if state != "blocked" else r - 2
        body += f'<g class="ey"><circle cx="{46 + ex[0]}" cy="{68 + ex[1]}" r="{r}" fill="{INK}"/><circle cx="{82 + ex[0]}" cy="{68 + ex[1]}" r="{r}" fill="{INK}"/></g>'
        if state == "working":  # focused brows
            body += f'<g stroke="{INK}" stroke-width="5" stroke-linecap="round"><path d="M36 54L54 58"/><path d="M92 54L74 58"/></g>'
        if state == "blocked":  # worried brows
            body += f'<g stroke="{INK}" stroke-width="5" stroke-linecap="round"><path d="M36 60L54 52"/><path d="M92 60L74 52"/></g>'
    m = {"idle": IDLE_MOUTH.get(name, f'<path d="M54 88Q64 96 74 88" fill="none" stroke="{INK}" stroke-width="6" stroke-linecap="round"/>'),
         "working": f'<circle cx="64" cy="90" r="5" fill="{INK}"/>',
         "done": f'<path d="M50 84H78A14 14 0 0 1 50 84Z" fill="{INK}"/>',
         "blocked": f'<path d="M52 92L58 87L64 92L70 87L76 92" fill="none" stroke="{INK}" stroke-width="5" stroke-linecap="round" stroke-linejoin="round"/>'}[state]
    body += m + "</g></g>"
    if state == "working":  # motion marks
        body += f'<g class="mk" stroke="{INK}" stroke-width="4" stroke-linecap="round" opacity=".55"><path d="M8 60H18"/><path d="M4 74H16"/><path d="M8 88H18"/></g>'
    if state == "done":
        body += ('<g><circle class="cf" cx="12" cy="34" r="5" fill="#ffe14d"/><circle class="cf" cx="24" cy="14" r="4.5" fill="#f472b6"/>'
                 '<circle class="cf" cx="118" cy="70" r="4.5" fill="#60a5fa"/><path class="cf" d="M6 66l7 7M13 66l-7 7" stroke="#fb923c" stroke-width="3.5" stroke-linecap="round"/></g>')
    if state == "blocked":
        body += '<path class="dr" d="M30 44q-8 12 0 18q8-6 0-18z" fill="#7dd3fc" stroke="#fff" stroke-width="2"/>'
    bd = {"working": ("#ffe14d", f'<path class="sp" d="M108 13A10 10 0 1 1 98 24" fill="none" stroke="{INK}" stroke-width="5.5" stroke-linecap="round"/>'),
          "done": ("#22c55e", '<path d="M99 22l6 6 11-12" fill="none" stroke="#fff" stroke-width="5.5" stroke-linecap="round" stroke-linejoin="round"/>'),
          "blocked": ("#ef4444", '<path d="M108 12V25" stroke="#fff" stroke-width="5.5" stroke-linecap="round"/><circle cx="108" cy="33" r="3.2" fill="#fff"/>')}.get(state)
    if bd:
        body += f'<g class="bd"><circle cx="108" cy="22" r="19" fill="{bd[0]}" stroke="#fff" stroke-width="3"/>{bd[1]}</g>'
    return wrap(name, state, "", body, "flat", anim_css(name, state))


# ---------- B: pixel-art bots ----------
N = 20
CELL = 128 / N

def inside(pts, x, y):
    c = False
    j = len(pts) - 1
    for i in range(len(pts)):
        xi, yi = pts[i]; xj, yj = pts[j]
        if (yi > y) != (yj > y) and x < (xj - xi) * (y - yi) / (yj - yi) + xi:
            c = not c
        j = i
    return c

PIX_ACC = {
    "architecture-researcher": [(10, 1, "#fde047"), (10, 2, INK), (10, 3, INK)] + [(c, r, INK) for c in (5, 8) for r in (8, 11)] + [(c, r, INK) for c in (11, 14) for r in (8, 11)] + [(5, 9, INK), (5, 10, INK), (8, 9, INK), (8, 10, INK), (11, 9, INK), (11, 10, INK), (14, 9, INK), (14, 10, INK), (6, 8, INK), (7, 8, INK), (6, 11, INK), (7, 11, INK), (12, 8, INK), (13, 8, INK), (12, 11, INK), (13, 11, INK)],
    "rust-specialist": [(c, 7, INK) for c in range(3, 17)] + [(c, 11, INK) for c in (5, 8, 11, 14)],
    "wasm-specialist": [(6, 3, "#fde047"), (5, 4, "#fde047"), (6, 5, "#fde047"), (14, 3, "#fde047"), (15, 4, "#fde047"), (14, 5, "#fde047")],
    "security-auditor": [(14, 14, INK), (15, 14, INK), (16, 14, INK), (14, 15, INK), (16, 15, INK), (14, 16, INK), (15, 16, INK), (16, 16, INK), (17, 17, INK), (18, 18, INK)],
    "test-engineer": [(8, 2, INK), (9, 2, INK), (10, 2, INK), (11, 2, INK), (8, 1, "#fff"), (11, 0, "#fff"), (13, 1, "#fff")],
    "adversarial-reviewer": [(3, 3, "#b91c1c"), (4, 4, "#b91c1c"), (3, 4, "#b91c1c"), (16, 3, "#b91c1c"), (15, 4, "#b91c1c"), (16, 4, "#b91c1c"), (12, 7, INK), (13, 6, INK), (14, 6, INK)],
    "pr-reviewer": [(9, 0, INK), (10, 0, INK), (9, 1, INK), (10, 1, INK), (6, 2, INK), (7, 2, INK), (8, 2, INK), (9, 2, INK), (10, 2, INK), (11, 2, INK), (12, 2, INK), (13, 2, INK)],
    "dependency-scout": [(9, 0, INK), (10, 0, INK), (8, 1, INK), (9, 1, INK), (10, 1, INK), (11, 1, INK), (7, 2, INK), (12, 2, INK), (5, 3, INK), (6, 3, INK), (7, 3, INK), (8, 3, INK), (9, 3, INK), (10, 3, INK), (11, 3, INK), (12, 3, INK), (13, 3, INK), (14, 3, INK)],
}

def pixel(name, state):
    t, col, pts, _ = CAST[name]
    edge = mix(col, "#000000", .45)
    light = mix(col, "#ffffff", .35)
    grid = {}
    for r in range(N):
        for c in range(N):
            if inside(pts, (c + .5) * CELL, (r + .5) * CELL):
                grid[(c, r)] = col
    for (c, r) in list(grid):
        if any((c + dc, r + dr) not in grid for dc, dr in ((1, 0), (-1, 0), (0, 1), (0, -1))):
            grid[(c, r)] = edge
        elif (c + r) % 7 == 0:
            grid[(c, r)] = light
    for (c, r, k) in PIX_ACC[name]:
        grid[(c, r)] = k
    def put(cells, color):
        for c, r in cells:
            grid[(c, r)] = color
    W = "#ffffff"
    if state == "done":
        put([(6, 10), (7, 9), (8, 10), (12, 10), (13, 9), (14, 10)], INK)
        put([(8 + i, 13) for i in range(4)] + [(8 + i, 14) for i in range(4)], INK)
    else:
        dx, dy = {"idle": (0, 0), "working": (1, -1), "blocked": (0, 1)}[state]
        for ex in (6, 12):
            put([(ex, 9), (ex + 1, 9), (ex, 10), (ex + 1, 10)], W)
            put([(ex + dx + 1, 9 + dy + (0 if dy >= 0 else 1)), (ex + dx + 1, 10 + dy + (0 if dy >= 0 else 1))] if False else [(ex + 1 + (dx and 0), 10 + (dy if dy > 0 else 0)), (ex + (1 if dx else 0), 9 + (0 if dy <= 0 else 0))], INK)
        if state == "blocked":
            put([(6, 7), (7, 8), (13, 8), (14, 7)], INK)
    m = {"idle": [(8, 13), (11, 13), (9, 14), (10, 14)], "working": [(9, 13), (10, 13)], "done": [],
         "blocked": [(8, 14), (9, 13), (10, 14), (11, 13)]}[state]
    put(m, INK)
    bad = {"working": ("#fbbf24", [(2, 1), (3, 0), (4, 1), (4, 2), (3, 3), (2, 3)]),
           "done": ("#22c55e", [(0, 2), (1, 3), (2, 2), (3, 1), (4, 0)]),
           "blocked": ("#ef4444", [(3, 0), (3, 1), (3, 2), (3, 4)])}.get(state)
    rects = ""
    for (c, r), k in grid.items():
        rects += f'<rect x="{c * CELL:.1f}" y="{r * CELL:.1f}" width="{CELL + .2:.1f}" height="{CELL + .2:.1f}" fill="{k}"/>'
    if bad:
        ox, oy = 15, 0
        for c, r in bad[1]:
            rects += f'<rect x="{(c + ox) * CELL:.1f}" y="{(r + oy) * CELL:.1f}" width="{CELL + .2:.1f}" height="{CELL + .2:.1f}" fill="{bad[0]}"/>'
    return wrap(name, state, "", f'<g shape-rendering="crispEdges">{rects}</g>', "pixel")


# ---------- C: hand-drawn doodle ----------
def wobble(pts, rng, amt=1.6):
    return [(x + rng.uniform(-amt, amt), y + rng.uniform(-amt, amt)) for x, y in pts]

def smooth(pts, close=True):
    n = len(pts)
    d = f"M{pts[0][0]:.1f} {pts[0][1]:.1f}"
    for i in range(1, n + (1 if close else 0)):
        p0, p1 = pts[(i - 1) % n], pts[i % n]
        d += f"Q{p0[0]:.1f} {p0[1]:.1f} {(p0[0] + p1[0]) / 2:.1f} {(p0[1] + p1[1]) / 2:.1f}"
    return d

def doodle(name, state):
    t, col, pts, prims = CAST[name]
    rng = random.Random(name + state)
    step = max(1, len(pts) // 28)
    sp = wobble(pts[::step], rng, 2.2)
    sp = sp + sp[:2]
    pale = mix(col, "#ffffff", .5)
    d = smooth(sp, False)
    body = f'<path d="{d}" fill="{pale}" transform="translate(3 4)" stroke="none"/>'
    body += f'<path d="{d}" fill="none" stroke="{INK}" stroke-width="4" stroke-linecap="round" stroke-linejoin="round"/>'
    for k in range(3):  # hatching
        x = 40 + k * 8
        body += f'<path d="M{x} 104l8 -9" stroke="{col}" stroke-width="3" stroke-linecap="round" fill="none"/>'
    body += acc(prims, INK, mix(col, "#ffd400", .6), 4, "solid")
    e = lambda cx, cy, r: f'<path d="{smooth(wobble([(cx + r * math.cos(a), cy + r * math.sin(a)) for a in [i * math.tau / 8 for i in range(8)]], rng, 1), True)}" fill="#fff" stroke="{INK}" stroke-width="3.5"/>'
    if state == "done":
        body += f'<g fill="none" stroke="{INK}" stroke-width="4.5" stroke-linecap="round"><path d="M37 70Q46 58 55 70"/><path d="M73 70Q82 58 91 70"/></g>'
    else:
        dx, dy = {"idle": (0, 0), "working": (3, -3), "blocked": (0, 3)}[state]
        for cx in (46, 82):
            body += e(cx, 68, 10) + f'<circle cx="{cx + dx}" cy="{68 + dy}" r="4" fill="{INK}"/>'
        if state == "blocked":
            body += f'<g stroke="{INK}" stroke-width="4" stroke-linecap="round"><path d="M34 54L55 58"/><path d="M94 54L73 58"/></g>'
    m = {"idle": f'<path d="M50 88Q56 96 64 90T78 88" fill="none" stroke="{INK}" stroke-width="4" stroke-linecap="round"/>',
         "working": f'<path d="M56 90h14" stroke="{INK}" stroke-width="4.5" stroke-linecap="round"/><path d="M96 44q6 -6 12 0" fill="none" stroke="{INK}" stroke-width="3" stroke-linecap="round"/><path d="M98 34q8 -8 16 0" fill="none" stroke="{INK}" stroke-width="3" stroke-linecap="round"/>',
         "done": f'<path d="M48 84Q64 108 80 84Z" fill="#fff" stroke="{INK}" stroke-width="4" stroke-linejoin="round"/><path d="M14 30l6 6M20 30l-6 6M112 64l5 5M117 64l-5 5" stroke="{INK}" stroke-width="3.5" stroke-linecap="round"/>',
         "blocked": f'<path d="M50 94q5-8 10 0t10 0t10 0" fill="none" stroke="{INK}" stroke-width="4" stroke-linecap="round" transform="translate(-4 0)"/><path d="M96 30q0-14 12-14t0 14q-6 4-6 10" fill="none" stroke="{INK}" stroke-width="4.5" stroke-linecap="round" stroke-linejoin="round"/><circle cx="102" cy="48" r="2.5" fill="{INK}"/>'}[state]
    body += m
    return wrap(name, state, "", body, "doodle")


# ---------- D: glossy 3D orbs ----------
def glossy(name, state):
    t, col, pts, prims = CAST[name]
    gid = f"o-{name}"
    hi, lo = mix(col, "#ffffff", .55), mix(col, "#000000", .45)
    defs = (f'<defs><radialGradient id="{gid}" cx=".35" cy=".28" r=".85"><stop offset="0" stop-color="{hi}"/><stop offset=".45" stop-color="{col}"/><stop offset="1" stop-color="{lo}"/></radialGradient>'
            f'<radialGradient id="{gid}-s" cx=".5" cy=".5" r=".5"><stop offset="0" stop-color="#000" stop-opacity=".35"/><stop offset="1" stop-color="#000" stop-opacity="0"/></radialGradient>'
            f'<filter id="{gid}-b"><feGaussianBlur stdDeviation="2.5"/></filter></defs>')
    body = defs + f'<ellipse cx="64" cy="120" rx="38" ry="7" fill="url(#{gid}-s)"/>'
    body += f'<path d="{poly(pts)}" fill="url(#{gid})" stroke="url(#{gid})" stroke-width="6" stroke-linejoin="round"/>'
    body += f'<ellipse cx="46" cy="40" rx="18" ry="9" fill="#fff" opacity=".55" transform="rotate(-28 46 40)" filter="url(#{gid}-b)"/>'
    body += f'<ellipse cx="86" cy="106" rx="20" ry="6" fill="#fff" opacity=".18" filter="url(#{gid}-b)"/>'
    body += acc(prims, mix(col, "#000000", .7), "#fde047", 4, "solid")
    if state == "done":
        body += f'<g fill="none" stroke="#14101f" stroke-width="5" stroke-linecap="round"><path d="M38 72Q46 60 54 72"/><path d="M74 72Q82 60 90 72"/></g>'
    else:
        dx, dy = {"idle": (0, 0), "working": (3, -4), "blocked": (0, 3)}[state]
        h = 13 if state != "blocked" else 11
        for cx in (46, 82):
            body += (f'<ellipse cx="{cx}" cy="68" rx="8.5" ry="{h}" fill="#14101f"/>'
                     f'<ellipse cx="{cx - 2.5 + dx}" cy="{62 + dy}" rx="3.2" ry="4.2" fill="#fff"/><circle cx="{cx + 3 + dx}" cy="{73 + dy}" r="1.8" fill="#fff" opacity=".8"/>')
    m = {"idle": '<path d="M54 90Q64 97 74 90" fill="none" stroke="#14101f" stroke-width="4" stroke-linecap="round"/>',
         "working": '<ellipse cx="64" cy="92" rx="4" ry="3.5" fill="#14101f"/>',
         "done": '<path d="M52 86Q64 104 76 86Z" fill="#14101f"/><path d="M58 95Q64 91 70 95Q64 99 58 95Z" fill="#ff6b8b"/>',
         "blocked": '<path d="M54 94q5 -5 10 0t10 0" fill="none" stroke="#14101f" stroke-width="4" stroke-linecap="round" transform="translate(-5 0)"/>'}[state]
    body += m
    bd = {"working": ("#fbbf24", '<path d="M108 14A8 8 0 1 1 100 24" fill="none" stroke="#14101f" stroke-width="4" stroke-linecap="round"/>'),
          "done": ("#22c55e", '<path d="M101 22l5 5 9-10" fill="none" stroke="#fff" stroke-width="4" stroke-linecap="round" stroke-linejoin="round"/>'),
          "blocked": ("#ef4444", '<path d="M108 13V25" stroke="#fff" stroke-width="4" stroke-linecap="round"/><circle cx="108" cy="32" r="2.5" fill="#fff"/>')}.get(state)
    if bd:
        body += (f'<circle cx="108" cy="22" r="15" fill="{bd[0]}"/><ellipse cx="104" cy="14" rx="7" ry="3.5" fill="#fff" opacity=".5"/>{bd[1]}')
    return wrap(name, state, "", body, "glossy")


# ---------- E: minimalist line-art masks ----------
def mask(name, state):
    t, col, pts, prims = CAST[name]
    neon = mix(col, "#ffffff", .25)
    bg = f'<rect x="2" y="2" width="124" height="124" rx="30" fill="#0e0d18"/>'
    sc, cx, cy = 0.78, 64, 66
    tr = f'transform="translate({cx - 64 * sc} {cy - 72 * sc}) scale({sc})"'
    body = f'<g {tr} fill="none" stroke="{neon}" stroke-width="4.5" stroke-linecap="round" stroke-linejoin="round"><path d="{poly(pts)}"/>' + acc(prims, neon, "#ffffff", 4.5, "line") + '</g>'
    e = {"idle": f'<path d="M42 68h14M72 68h14" />',
         "working": '<path d="M42 62l12 6l-12 6M86 62l-12 6l12 6"/>',
         "done": '<path d="M40 70Q48 60 56 70M72 70Q80 60 88 70"/>',
         "blocked": '<path d="M42 62l12 12M54 62l-12 12M74 62l12 12M86 62l-12 12"/>'}[state]
    m = {"idle": '', "working": '<path d="M58 88h12"/>', "done": '<path d="M54 86Q64 96 74 86"/>', "blocked": '<path d="M54 90h20"/>'}[state]
    body += f'<g fill="none" stroke="#ffffff" stroke-width="4.5" stroke-linecap="round" stroke-linejoin="round">{e}{m}</g>'
    bd = {"working": ("#fbbf24", '<path d="M108 13A9 9 0 1 1 100 22"/>'),
          "done": ("#4ade80", '<path d="M101 20l5 5 9-10"/>'),
          "blocked": ("#f87171", '<path d="M108 12V22"/><path d="M108 28v.5"/>')}.get(state)
    if bd:
        body += f'<g fill="none" stroke="{bd[0]}" stroke-width="5" stroke-linecap="round" stroke-linejoin="round">{bd[1]}</g>'
    return wrap(name, state, bg, body, "mask")


DIRECTIONS = {"flat": flat, "pixel": pixel, "doodle": doodle, "glossy": glossy, "mask": mask}

if __name__ == "__main__":
    for d, fn in DIRECTIONS.items():
        od = OUT / d
        od.mkdir(parents=True, exist_ok=True)
        for name in CAST:
            for s in STATES:
                fname = f"{name}.svg" if s == "idle" else f"{name}.{s}.svg"
                (od / fname).write_bytes(fn(name, s).encode())
    # the jury winner is the canonical cast
    canon = OUT.parent
    rows = ["| Agent | Role |", "| --- | --- |"]
    ROLES = {"architecture-researcher": "Maps the territory before anyone builds", "rust-specialist": "Writes the idiomatic Rust, borrow checker and all",
             "wasm-specialist": "Makes it run in the browser and everywhere else", "security-auditor": "Assumes the worst so you do not have to",
             "test-engineer": "Breaks things on purpose, politely", "adversarial-reviewer": "Argues with your code so production does not",
             "pr-reviewer": "Final say before anything merges", "dependency-scout": "Quick fact-finder, back before you blink"}
    for name in CAST:
        for s_ in STATES:
            fname = f"{name}.svg" if s_ == "idle" else f"{name}.{s_}.svg"
            (canon / fname).write_bytes(flat(name, s_).encode())
        rows.append(f'| <img src="assets/agents/{name}.svg" width="64" alt="{CAST[name][0]}"> **{CAST[name][0]}** (`{name}`) | {ROLES[name]} |')
    (canon / "cast.md").write_text("<!-- Paths are relative to the repo root; paste into the root README. -->\n" + "\n".join(rows) + "\n")
    print("ok")
