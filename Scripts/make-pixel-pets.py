#!/usr/bin/env python3
"""Draws DD Reader's own cat and dog pets, in every state the reader needs.

The two characters are original: each frame is drawn from shapes by this script,
on a 96x104 grid without smoothing, with a dark outline and flat shading. No
outside artwork is used. It writes:

    Resources/Pixel/pets/<id>.png      (to look at: one state per row)
    Sources/DDReader/PixelPets.swift   (what the app loads)

Run with: uv run --with pillow --with numpy --with scipy Scripts/make-pixel-pets.py
"""

import base64, io, math
from pathlib import Path
import numpy as np
from PIL import Image, ImageDraw
from scipy import ndimage as ndi

W, H, S = 96, 104, 6
OUT = (43, 29, 38)


def hx(s):
    return tuple(int(s[i : i + 2], 16) for i in (0, 2, 4))


CAT = dict(
    kind="cat",
    base=hx("F2A04E"),
    shade=hx("D67B34"),
    light=hx("FFC27C"),
    cream=hx("FFF1DC"),
    creamS=hx("EBCFAE"),
    dark=hx("C2612A"),
    ear=hx("F7A6A8"),
    iris=hx("F0A62B"),
    eye=hx("3A2026"),
    nose=hx("E8737F"),
    scarf=hx("2FA7A0"),
    scarfS=hx("1F7F7C"),
    tag=hx("FFD34F"),
    blush=hx("FF9C8C"),
)
DOG = dict(
    kind="dog",
    base=hx("E9BE8A"),
    shade=hx("CB9560"),
    light=hx("F8DBB2"),
    cream=hx("FFF6E8"),
    creamS=hx("E9D3B8"),
    dark=hx("8A5434"),
    darkS=hx("6B3D27"),
    ear=hx("8A5434"),
    iris=hx("8A5434"),
    eye=hx("2E1C22"),
    nose=hx("3A2328"),
    scarf=hx("E2504A"),
    scarfS=hx("B4353A"),
    tag=hx("FFD34F"),
    blush=hx("FFA08F"),
)


class C:
    def __init__(s):
        s.a = np.zeros((H, W, 4), np.uint8)

    def mask(s, fn):
        im = Image.new("L", (W * S, H * S))
        d = ImageDraw.Draw(im)
        fn(d)
        return np.asarray(im.resize((W, H), Image.BOX)) > 127

    def poly(s, pts):
        return s.mask(lambda d: d.polygon([(x * S, y * S) for x, y in pts], fill=255))

    def paint(s, m, c):
        s.a[m] = (*c, 255)

    def part(s, m, base, shade=None, light=None, o=1, sh=(2, 3), lt=(2, 2)):
        if o:
            k = ndi.generate_binary_structure(2, 1)
            s.paint(ndi.binary_dilation(m, k, iterations=o) & ~m, OUT)
        s.paint(m, base)

        def shift(m, dx, dy):
            r = np.zeros_like(m)
            ys, xs = np.nonzero(m)
            ys = ys + dy
            xs = xs + dx
            k = (ys >= 0) & (ys < H) & (xs >= 0) & (xs < W)
            r[ys[k], xs[k]] = 1
            return r

        if shade:
            s.paint(m & ~shift(m, -sh[0], -sh[1]), shade)
        if light:
            s.paint(m & ~shift(m, lt[0], lt[1]) & shift(m, -1, -1) & shift(m, 1, 1), light)


def stamp(c, rows, x, y, k=1):
    m = np.zeros((H, W), bool)
    x = int(round(x))
    y = int(round(y))
    for j, r in enumerate(rows):
        for i, ch in enumerate(r):
            if ch == "#":
                m[max(0, y + j * k) : y + j * k + k, max(0, x + i * k) : x + i * k + k] = 1
    return m


HEART = [".##..##.", "########", "########", ".######.", "..####..", "...##..."]
ZED = ["#####", "...#.", "..#..", ".#...", "#####"]


def ell(cx, cy, rx, ry, rot=0, p=2, n=72):
    r = []
    c, s = math.cos(rot), math.sin(rot)
    for i in range(n):
        t = 2 * math.pi * i / n
        ct, st = math.cos(t), math.sin(t)
        x = rx * math.copysign(abs(ct) ** (2 / p), ct)
        y = ry * math.copysign(abs(st) ** (2 / p), st)
        r.append((cx + x * c - y * s, cy + x * s + y * c))
    return r


def rotp(pts, o, a):
    c, s = math.cos(a), math.sin(a)
    return [(o[0] + (x - o[0]) * c - (y - o[1]) * s, o[1] + (x - o[0]) * s + (y - o[1]) * c) for x, y in pts]


def bez(p, n=24):
    r = []
    for i in range(n + 1):
        t = i / n
        q = list(p)
        while len(q) > 1:
            q = [((1 - t) * a[0] + t * b[0], (1 - t) * a[1] + t * b[1]) for a, b in zip(q, q[1:])]
        r.append(q[0])
    return r


def stroke(c, pts, w0, w1=None):
    w1 = w1 or w0

    def f(d):
        n = len(pts) - 1
        for i in range(n * 4 + 1):
            k = i / 4
            j = min(int(k), n - 1)
            t = k - j
            x = pts[j][0] * (1 - t) + pts[j + 1][0] * t
            y = pts[j][1] * (1 - t) + pts[j + 1][1] * t
            w = (w0 + (w1 - w0) * k / n) / 2
            d.ellipse([(x - w) * S, (y - w) * S, (x + w) * S, (y + w) * S], fill=255)

    return c.mask(f)


def frame(P, **k):
    g = dict(
        hx=0,
        hy=0,
        rot=0,
        by=0,
        sq=0,
        look=0,
        ly=0,
        eyes="open",
        mouth="w",
        tail=0,
        earL=0,
        earR=0,
        armL=None,
        armR=None,
        prop=None,
        pt=0,
        run=None,
        air=0,
        lie=False,
        fx=None,
        ft=0,
    )
    g.update(k)
    G = type("G", (), g)
    c = C()
    cat = P["kind"] == "cat"
    dy = -G.air
    # --- body
    if G.run is None:
        bx, by = 48, 80 + dy + G.by
        rx, ry = 19 + G.sq, 17 - G.sq
        if G.lie:
            rx, ry, by = 26, 12, 86
        # tail
        a = G.tail
        if cat:
            if G.lie:
                tp = bez([(70, 92), (84, 94), (88, 84), (80 + 4 * a, 80)])
            else:
                tp = bez([(62, 90 + dy), (82, 94 + dy), (80 + 6 * a, 74 + dy), (84 + 9 * a, 60 + dy), (76 + 12 * a, 55 + dy)])
            m = stroke(c, tp, 8, 7)
            c.part(m, P["base"], P["shade"])
            tip = stroke(c, tp[-7:], 7, 7)
            c.paint(tip & m, P["cream"])
        else:
            if G.lie:
                tp = bez([(70, 88), (80, 86), (84 + 3 * a, 78)])
            else:
                tp = bez([(63, 86 + dy), (76, 84 + dy), (78 + 9 * a, 68 + dy)])
            m = stroke(c, tp, 10, 8)
            c.part(m, P["base"], P["shade"])
            c.paint(stroke(c, tp[-7:], 8, 7) & m, P["cream"])
        for x in (36, 60):
            if not G.lie:
                c.part(
                    c.poly(ell(x, 95 + dy - (2 if G.air else 0) + (1.5 if G.air else 0), 8.5, 4.6)),
                    P["cream"],
                    P["creamS"],
                    sh=(0, 2),
                )
        m = c.poly(ell(bx, by, rx, ry, p=2.3))
        c.part(m, P["base"], P["shade"], sh=(3, 3))
        c.paint(c.poly(ell(bx - 1, by + 5, rx * 0.58, ry * 0.72)) & m, P["cream"])
        hx0, hy0 = 48 + G.hx, 45 + dy + G.hy + (G.by * 0.8)
        if G.lie:
            hx0, hy0 = 44 + G.hx, 66 + G.hy

        def arm(side, to):
            sx = bx + side * 15
            sy = by - 6
            if to is None:
                to = (bx + side * 10, by + 11)
            pts = bez([(sx, sy), ((sx + to[0]) / 2 + side * 3, (sy + to[1]) / 2), to])
            m = stroke(c, pts, 8.5, 8.5)
            c.part(m, P["base"], P["shade"], sh=(1, 2))
            pm = c.poly(ell(to[0], to[1], 5, 4.4))
            c.paint(pm & ndi.binary_dilation(m), P["cream"]) if False else c.part(pm, P["cream"], P["creamS"], o=1, sh=(1, 1))

        if not G.lie:
            arms = lambda: (arm(-1, G.armL), arm(1, G.armR))
        else:

            def arms():
                for x in (28, 60):
                    c.part(c.poly(ell(x, 95, 9, 4.5)), P["cream"], P["creamS"], sh=(0, 2))

        front = G.prop in ("book",) or G.armL or G.armR
        if not front:
            arms()
    else:
        t = G.run * 2 * math.pi
        by = 80 + dy + G.by
        bx = 42
        if cat:
            tp = bez([(26, 78 + dy), (14, 80 + dy), (15, 63 + dy + 4 * math.sin(t)), (8, 57 + dy + 6 * math.sin(t + 0.8))])
        else:
            tp = bez([(24, 78 + dy), (16, 72 + dy), (11 + 3 * math.sin(2 * t), 62 + dy)])
        m = stroke(c, tp, 8, 7)
        c.part(m, P["base"], P["shade"])
        c.paint(stroke(c, tp[-7:], 7, 7) & m, P["cream"])

        def leg(x, ph, back):
            s = math.sin(t + ph)
            l = max(0, math.cos(t + ph)) * 4
            to = (x + s * 9, 95 - l + min(dy, 0) * 0.6)
            pts = bez([(x, 84 + dy), (x + s * 2, 90 + dy), to])
            col = P["shade"] if back else P["base"]
            c.part(stroke(c, pts, 8, 7), col, None if back else P["shade"], sh=(1, 1))
            c.part(c.poly(ell(to[0] + 1.5, to[1], 5.2, 3.4)), P["creamS"] if back else P["cream"], None)

        leg(30, math.pi * 0.9, 1)
        leg(54, math.pi * 0.1, 1)
        m = c.poly(ell(bx, by, 23, 13, rot=-0.08, p=2.4))
        c.part(m, P["base"], P["shade"], sh=(2, 3))
        c.paint(c.poly(ell(bx + 4, by + 8, 15, 6)) & m, P["cream"])
        leg(26, 0, 0)
        leg(57, math.pi * 1.1, 0)
        hx0, hy0 = (56 if cat else 50) + G.hx, 48 + dy + G.hy + G.by
        arms = lambda: 0
        front = False
    # --- scarf
    piv = (hx0, hy0 + 20)
    R = lambda pts: rotp(pts, piv, G.rot)
    if G.run is not None or not G.lie:
        sy = hy0 + 22
        sx = hx0 - (3 if G.run is not None else 0)
        if cat:
            c.part(c.poly(ell(sx, sy, 16, 4)), P["scarf"], P["scarfS"], sh=(0, 2))
        else:
            c.part(
                c.poly(
                    [
                        (sx - 16, sy - 3),
                        (sx + 16, sy - 3),
                        (sx + 13, sy + 3),
                        (sx + 3, sy + 12),
                        (sx, sy + 13),
                        (sx - 3, sy + 12),
                        (sx - 13, sy + 3),
                    ]
                ),
                P["scarf"],
                P["scarfS"],
                sh=(2, 2),
            )
    if front and G.prop != "book":
        arms()
    # --- head
    if cat:
        for sd, ea in ((-1, G.earL), (1, G.earR)):
            o = (hx0 + sd * 18, hy0 - 14)
            e = [
                (hx0 + sd * 29, hy0 - 9),
                (hx0 + sd * 27.5, hy0 - 29),
                (hx0 + sd * 25, hy0 - 31.5),
                (hx0 + sd * 22, hy0 - 31),
                (hx0 + sd * 7, hy0 - 19),
            ]
            c.part(c.poly(R(rotp(e, o, ea * sd))), P["base"], P["shade"], sh=(2, 0))
            i = [(hx0 + sd * 25.5, hy0 - 14), (hx0 + sd * 24.6, hy0 - 26), (hx0 + sd * 14, hy0 - 18)]
            c.paint(c.poly(R(rotp(i, o, ea * sd))), P["ear"])
    m = c.poly(R(ell(hx0, hy0, 31, 23.5, p=2.45)))
    c.part(m, P["base"], P["shade"], P["light"], sh=(2, 3), lt=(1, 2))
    fx, fy = hx0 + G.look * 5, hy0 + G.ly * 3
    if cat:
        for x, l, w in ((0, 9, 3.4), (-8, 6.5, 3), (8, 6.5, 3)):
            c.paint(
                stroke(c, R([(hx0 + x + G.look * 3, hy0 - 24), (hx0 + x * 0.85 + G.look * 3, hy0 - 24 + l + 2)]), w, 2) & m,
                P["dark"],
            )
        for sd in (-1, 1):
            for q in (3, 9):
                c.paint(stroke(c, R([(hx0 + sd * 31, hy0 + q), (hx0 + sd * 25.5, hy0 + q - 0.5)]), 2.6, 1.6) & m, P["dark"])
        c.paint(c.poly(R(ell(fx, fy + 13, 14, 9.5))) & m, P["cream"])
    else:
        c.paint(c.poly(R(ell(fx, fy + 12, 15.5, 11))) & m, P["cream"])
        c.paint(c.poly(R(ell(fx, fy - 13, 4.5, 13))) & m, P["cream"])
    # eyes
    ey = fy + 2
    ex = 13.5
    for sd in (-1, 1):
        x = fx + sd * ex * (1 - 0.12 * abs(G.look))
        e = G.eyes
        if e in ("wink",):
            e = "happy" if sd > 0 else "open"
        if e == "open" or e == "wide" or e == "up" or e == "down":
            r = (5.2, 7) if e != "wide" else (6, 8)
            em = c.poly(R(ell(x, ey, *r)))
            c.paint(em, P["eye"])
            oy = {"up": -2, "down": 2.2}.get(e, 0)
            c.paint(c.poly(R(ell(x, ey + 3 + oy * 0.4, 3.6, 2.8))) & em, P["iris"])
            c.paint(c.poly(R(ell(x - 1.5, ey - 3 + oy, 2.2, 2.4))) & em, (255, 255, 255))
            c.paint(c.poly(R(ell(x + 2.2, ey + 2.4 + oy * 0.5, 1.1, 1.1))) & em, (255, 255, 255))
        elif e == "half":
            em = c.poly(R(ell(x, ey + 1.5, 5.2, 5))) & (np.arange(H)[:, None] >= ey + 0.5)
            c.paint(em, P["eye"])
            c.paint(stroke(c, R([(x - 6, ey), (x + 6, ey)]), 2), P["eye"])
        elif e == "happy":
            c.paint(stroke(c, R(bez([(x - 5.5, ey + 3), (x, ey - 6.5), (x + 5.5, ey + 3)])), 2.3), P["eye"])
        elif e in ("blink", "sleep"):
            c.paint(stroke(c, R(bez([(x - 5.5, ey + 1), (x, ey + 6), (x + 5.5, ey + 1)])), 2.3), P["eye"])
        elif e == "sad":
            em = c.poly(R(ell(x, ey + 1, 5, 6)))
            c.paint(em, P["eye"])
            c.paint(c.poly(R(ell(x, ey + 4, 3.4, 2.4))) & em, P["iris"])
            c.paint(c.poly(R(ell(x - 1.4, ey - 1, 2, 2))) & em, (255, 255, 255))
            c.paint(stroke(c, R([(x - sd * 5, ey - 9.5), (x + sd * 4, ey - 7)]), 2), P["dark"])
        c.paint(c.poly(R(ell(x + sd * 5, ey + 9.5, 4.2, 2.3))) & m, P["blush"])
    # nose, mouth
    ny = fy + 9
    if cat:
        c.paint(c.poly(R([(fx - 2.6, ny - 1), (fx + 2.6, ny - 1), (fx, ny + 2)])), P["nose"])
    else:
        c.paint(c.poly(R(ell(fx, ny, 4.2, 2.9))), P["nose"])
        c.paint(c.poly(R(ell(fx - 1.2, ny - 1, 1.2, 0.8))), (150, 120, 125))
    my = ny + 3
    mt = G.mouth
    if mt in ("w", "smile"):
        for sd in (-1, 1):
            c.paint(stroke(c, R(bez([(fx, my), (fx + sd * 1.5, my + 3.6), (fx + sd * 5.2, my + 1.2)])), 1.5), P["eye"])
    if mt in ("open", "big", "o"):
        q = {"open": (4, 3.4), "big": (5.5, 5.4), "o": (2.4, 2.8)}[mt]
        mm = c.poly(R(ell(fx, my + 2.6, *q)))
        c.part(mm, hx("A83246"), None, o=0)
        c.paint(ndi.binary_dilation(mm) & ~mm, P["eye"])
        c.paint(c.poly(R(ell(fx, my + 2.6 + q[1] * 0.65, q[0] * 0.7, q[1] * 0.5))) & mm, hx("FF8E93"))
    if mt == "flat":
        c.paint(stroke(c, R(bez([(fx - 4, my + 3.5), (fx, my + 0.5), (fx + 4, my + 3.5)])), 1.5), P["eye"])
    # dog ears over head
    if not cat:
        for sd, ea in ((-1, G.earL), (1, G.earR)):
            o = (hx0 + sd * 22, hy0 - 18)
            e = bez(
                [(hx0 + sd * 14, hy0 - 22), (hx0 + sd * 38, hy0 - 24), (hx0 + sd * 42, hy0 + 14), (hx0 + sd * 33, hy0 + 17)], 16
            ) + bez(
                [(hx0 + sd * 33, hy0 + 17), (hx0 + sd * 24, hy0 + 14), (hx0 + sd * 27, hy0 - 6), (hx0 + sd * 14, hy0 - 22)], 16
            )
            c.part(c.poly(R(rotp(e, o, -ea * sd))), P["dark"], P["darkS"], sh=(2, 2))
    if cat and not G.lie:
        b = (hx0 - (3 if G.run is not None else 0), hy0 + 25.5)
        c.part(c.poly(ell(*b, 3.6, 3.6)), P["tag"], hx("D99A24"), sh=(1, 1))
        c.paint(c.poly(ell(b[0], b[1] + 1, 1, 1)), OUT)
    # props
    if G.prop == "book":
        y = 84 + dy
        t = G.pt
        cover = [(22, y - 5), (47, y - 1), (49, y - 1), (74, y - 5), (75, y + 11), (49, y + 15), (47, y + 15), (21, y + 11)]
        c.part(c.poly(cover), hx("4C6FD8"), hx("354FA6"), sh=(0, 3))
        for sd in (-1, 1):
            pg = [
                (48 + sd * 1, y - 1),
                (48 + sd * 13, y - 7),
                (48 + sd * 23, y - 7),
                (48 + sd * 23.5, y + 7),
                (48 + sd * 13, y + 7.5),
                (48 + sd * 1, y + 12),
            ]
            c.part(c.poly(pg), hx("FFFDF4"), None)
            for q in (0, 3.4, 6.8):
                c.paint(
                    stroke(c, [(48 + sd * 5, y + 1 + q - 1.2), (48 + sd * 13, y - 3.4 + q), (48 + sd * 19, y - 3.4 + q)], 1),
                    hx("C9BFAE"),
                )
        if t:  # turning page
            a = math.pi * t
            tx = 48 + math.cos(a) * 22
            ty = y - 7 - math.sin(a) * 13
            c.part(c.poly([(48, y - 1), (tx, ty), (tx, ty + 14), (48, y + 12)]), hx("FFFFFF"), hx("E4DCCB"), sh=(1, 2))
        for x in (23, 73):
            c.part(c.poly(ell(x, y + 6, 4.6, 4.2)), P["cream"], P["creamS"], sh=(1, 1))
    if G.fx == "think":
        for i in range(3):
            if i <= G.ft:
                c.part(c.poly(ell(76 + i * 6, 18 - i * 2.5, 1.7 + i * 0.5, 1.7 + i * 0.5)), hx("FFFFFF"), None)
    if G.fx == "zzz":
        for i in range(2):
            z = (G.ft + i * 3) % 6
            c.part(stamp(c, ZED, 72 + z * 2, 40 - z * 4, 1 if z < 3 else 2), hx("9CC0FF"), None)
    if G.fx == "heart":
        for i, (x, y) in enumerate(((83, 26), (11, 24))):
            c.part(stamp(c, HEART, x - 4, y - G.ft * 2.2 - i * 2), hx("FF6F86"), None)
    if G.fx == "drop":
        y = 30 + G.ft * 1.5
        c.part(c.poly(ell(80, y, 2.6, 3.4)) | c.poly([(77.8, y - 1), (82.2, y - 1), (80, y - 6)]), hx("8FD0FF"), None)
    if G.fx == "note":
        x, y = 80, 20 - (G.ft % 3)
        c.part(
            c.poly(ell(x, y + 6, 2.8, 2.2))
            | c.poly([(x + 1.4, y + 6), (x + 3, y + 6), (x + 3, y - 4), (x + 1.4, y - 4)])
            | c.poly([(x + 1.4, y - 4), (x + 6.5, y - 2), (x + 6.5, y + 0.6), (x + 1.4, y - 1)]),
            hx("FFD34F"),
            None,
        )
    m = c.a[..., 3] > 0
    c.paint(ndi.binary_dilation(m) & ~m, OUT)
    im = Image.fromarray(c.a)
    return im


def wave(i, n, phase=0):
    return math.sin(2 * math.pi * (i / n + phase))


def rows(P):
    """Every state: its name, seconds per frame, and frames. The names are PixelCycle's."""
    dog = P["kind"] == "dog"
    wag = 0.9 if dog else 0.5

    def rest(look):
        return [
            frame(
                P,
                by=[0, 0.6, 1.2, 1.2, 0.6, 0][i],
                hy=[0, 0, 0.6, 1, 0.6, 0][i],
                tail=wave(i, 6) * wag,
                look=look,
                eyes="blink" if i == 4 else "open",
                earR=-0.25 if i == 2 else 0,
            )
            for i in range(6)
        ]

    resting = [0.42, 0.24, 0.24, 0.24, 0.13, 0.42]
    yield "idle", resting, rest(0)
    yield "gazeLeft", resting, rest(-0.9)
    yield "gazeRight", resting, rest(0.9)
    yield "run", [0.075] * 8, [
        frame(
            P,
            run=i / 8,
            by=-abs(wave(i, 8)) * 3,
            look=0.9,
            hy=wave(i, 8, 0.1) * 1.2,
            mouth="open" if dog else "w",
            earL=-0.12 * wave(i, 8),
            earR=0.12 * wave(i, 8),
        )
        for i in range(8)
    ]
    yield "wave", [0.14] * 4, [
        frame(
            P,
            armR=(80 + [0, 5, 8, 5][i], 60 + [4, 0, 2, 0][i]),
            rot=[-0.03, -0.07, -0.09, -0.07][i],
            eyes="happy",
            mouth="open",
            tail=wave(i, 4),
        )
        for i in range(4)
    ]
    yield "jump", [0.1, 0.11, 0.16, 0.11, 0.2], [
        frame(P, sq=3, by=4, eyes="happy"),
        frame(P, air=6, sq=-1.5, eyes="happy", mouth="open", armL=(24, 62), armR=(72, 62), fx="heart", ft=0),
        frame(P, air=11, sq=-1, eyes="happy", mouth="big", armL=(22, 54), armR=(74, 54), earL=0.15, earR=0.15, fx="heart", ft=1),
        frame(P, air=6, eyes="happy", mouth="open", armL=(24, 64), armR=(72, 64), fx="heart", ft=2),
        frame(P, sq=2.5, by=3, eyes="happy", fx="heart", ft=3),
    ]
    yield "sad", [0.2] * 8, [
        frame(
            P,
            eyes="blink" if i == 5 else "sad",
            mouth="flat",
            rot=0.06 * wave(i, 8),
            hy=2,
            by=1,
            earL=0.1 if dog else -0.45,
            earR=0.1 if dog else -0.45,
            tail=-0.6,
            fx="drop" if i > 2 else None,
            ft=i - 3,
        )
        for i in range(8)
    ]
    yield "listen", [0.3, 0.2, 0.5, 0.5, 0.2, 0.13], [
        frame(
            P,
            rot=[0.05, 0.11, 0.15, 0.15, 0.11, 0.05][i],
            eyes="blink" if i == 5 else "wide",
            mouth="o" if i in (2, 3) else "w",
            earR=0.2 if i in (1, 2, 3) else 0,
            earL=0.15 if i in (2, 3) else 0,
            tail=wave(i, 6),
        )
        for i in range(6)
    ]
    yield "think", [0.24] * 6, [
        frame(
            P,
            eyes="up",
            look=0.5,
            ly=-0.5,
            rot=-0.05 + 0.02 * wave(i, 6),
            armR=(61, 69 + (i % 2)),
            mouth="w" if dog else "flat",
            tail=wave(i, 6) * 0.6,
            fx="think",
            ft=min(i, 3) - 1,
        )
        for i in range(6)
    ]
    # Her eyes go along the lines, then a page turns.
    yield "read", [1.1, 0.9, 0.13, 0.9, 1.0, 0.14, 0.14, 0.14], [
        frame(
            P,
            prop="book",
            eyes="blink" if i == 2 else "down",
            ly=0.6,
            hy=[1, 1.6, 1.6, 1, 1, 1.4, 1.6, 1.4][i],
            look=[-0.5, -0.15, 0, 0.2, 0.5, 0.4, 0, -0.4][i],
            pt=[0, 0, 0, 0, 0, 0.15, 0.5, 0.85][i],
            tail=wave(i, 8) * 0.5,
        )
        for i in range(8)
    ]
    # Two poses, each with the mouth shut, small, open and wide: the app picks by loudness.
    yield "talk", [0.12] * 8, [
        frame(
            P,
            mouth=["w", "o", "open", "big"][i % 4],
            hy=-1 if i > 3 else 0,
            rot=0.03 if i > 3 else -0.02,
            armR=(71, 70) if i > 3 else (69, 73),
            tail=0.7 if i > 3 else -0.2,
            fx="note",
            ft=i // 4,
        )
        for i in range(8)
    ]
    yield "sleep", [0.45] * 6, [
        frame(P, lie=True, eyes="sleep", hy=[0, 0.6, 1.2, 1.2, 0.6, 0][i], tail=0.4 * wave(i, 6), fx="zzz", ft=i)
        for i in range(6)
    ]


ROOT = Path(__file__).resolve().parent.parent
PREVIEWS = ROOT / "Resources/Pixel/pets"
SWIFT = ROOT / "Sources/DDReader/PixelPets.swift"
COLUMNS = 8


def main():
    PREVIEWS.mkdir(parents=True, exist_ok=True)
    pictures, table = {}, []
    for P in (CAT, DOG):
        states = list(rows(P))
        atlas = Image.new("RGBA", (COLUMNS * W, len(states) * H))
        for row, (_, seconds, frames) in enumerate(states):
            assert len(seconds) == len(frames) <= COLUMNS
            for column, picture in enumerate(frames):
                atlas.paste(picture, (column * W, row * H))
        atlas = atlas.quantize(64, method=Image.Quantize.FASTOCTREE, dither=Image.Dither.NONE)
        png = io.BytesIO()
        atlas.save(png, "PNG", optimize=True)
        (PREVIEWS / f"{P['kind']}.png").write_bytes(png.getvalue())
        pictures[P["kind"]] = base64.b64encode(png.getvalue()).decode()
        table = [(name, seconds) for name, seconds, _ in states]
    out = [
        "import Foundation",
        "",
        "// Generated by Scripts/make-pixel-pets.py. Do not edit by hand.",
        "// Original characters drawn for DD Reader; same licence as the app.",
        "enum PixelPets {",
        f"    static let cellWidth = {W}",
        f"    static let cellHeight = {H}",
        "",
        "    /// The rows of each sheet from the top, with the seconds each frame stays up.",
        "    static let rows: [PetAtlas.Row] = [",
    ]
    out += [f"        .init(cycle: .{name}, durations: [{', '.join(str(s) for s in seconds)}])," for name, seconds in table]
    out += [
        "    ]",
        "",
        "    /// One PNG per pet as base64, frames in a row, one state per row.",
        "    static let sheets: [String: String] = [",
    ]
    out += [f'        "{name}": "{text}",' for name, text in pictures.items()]
    out += ["    ]", "}", ""]
    SWIFT.write_text("\n".join(out))
    print({name: len(text) for name, text in pictures.items()})


if __name__ == "__main__":
    main()
