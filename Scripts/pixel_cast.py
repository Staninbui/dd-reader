"""Ella, Ellie, Turing, Yuanbao and the elephant doctor, on the cat's and dog's grid.

All five are original and drawn from shapes here; no outside artwork. They always
face the reader. make-pixel-pets.py writes the result into the app.
"""

import math
import numpy as np
from PIL import Image
from scipy import ndimage as ndi
from pixel_pets import C, H, HEART, OUT, W, ZED, bez, ell, hx, rotp, stamp, stroke, wave

WHITE = (255, 255, 255)
_stroke = stroke


def stroke(c, pts, w0, w1=None):
    """The pets' stroke, with long straight pieces cut small enough to leave no gaps."""
    out = [pts[0]]
    for a, b in zip(pts, pts[1:]):
        n = max(1, int(math.hypot(b[0] - a[0], b[1] - a[1]) / 2))
        out += [(a[0] + (b[0] - a[0]) * i / n, a[1] + (b[1] - a[1]) * i / n) for i in range(1, n + 1)]
    return _stroke(c, out, w0, w1)

ELLA = dict(kind="ella", hair=hx("B9A2E3"), hairS=hx("9379C6"), hairL=hx("D9CBF5"), skin=hx("FFE3D0"), skinS=hx("F3BFA8"),
            iris=hx("8E63D1"), eye=hx("3A2340"), blush=hx("FF9FA6"), main=hx("EE8FAA"), mainS=hx("CF6A8B"), trim=hx("FFF8F4"), trimS=hx("E7D3DC"),
            acc=hx("7A3F63"), accS=hx("5B2C4A"), sleeve=hx("FFF8F4"), sleeveS=hx("E7D3DC"), sock=hx("FFF8F4"), shoe=hx("7A3F63"), brow=hx("8A6BC0"))
ELLIE = dict(kind="ellie", hair=hx("B5683C"), hairS=hx("8C4A29"), hairL=hx("D98F56"), skin=hx("FFE3D0"), skinS=hx("F3BFA8"),
             iris=hx("3E9E6E"), eye=hx("33222A"), blush=hx("FF9F96"), main=hx("35508F"), mainS=hx("263A6C"), trim=hx("FFFDF8"), trimS=hx("DDE1EA"),
             acc=hx("F2574F"), accS=hx("C23A3E"), sleeve=hx("FFFDF8"), sleeveS=hx("DDE1EA"), sock=hx("FFFDF8"), shoe=hx("7B4A33"), brow=hx("8C4A29"))
TURING = dict(kind="turing", base=hx("E9EEF4"), shade=hx("BAC6D6"), light=hx("FFFFFF"), joint=hx("8493A8"), jointS=hx("66748A"), screen=hx("1E2A44"),
              glow=hx("6FF0E0"), glowS=hx("38B7B4"), acc=hx("FF9C3F"), accS=hx("D9731F"), eye=hx("1E2A44"), blush=hx("F48FB0"))
YUANBAO = dict(kind="yuanbao", base=hx("FFFDF6"), shade=hx("DDD8D2"), light=hx("FFFFFF"), dark=hx("43404F"), darkS=hx("2C2A37"), darkL=hx("605D70"), eye=hx("1F1A24"),
               iris=hx("8B6B4A"), blush=hx("FFAFA8"), nose=hx("3A3440"), gold=hx("FFCB3D"), goldS=hx("D9962A"), leaf=hx("6CC04A"), leafS=hx("3F9238"))
DOCTOR = dict(kind="doctor", base=hx("9DB4D0"), shade=hx("768FB2"), light=hx("BFD1E6"), ear=hx("F3B9BE"), cream=hx("E6EDF5"), eye=hx("2A2433"), iris=hx("5B7BB0"),
              blush=hx("F7A5A5"), glass=hx("7A4A2A"), lens=hx("EAF6FF"), cap=hx("3C3F63"), capS=hx("292B47"), gold=hx("FFCB3D"), coat=hx("FFFFFF"), coatS=hx("D5DDE8"),
              acc=hx("D9534F"), accS=hx("AF3939"))
CAST = [ELLA, ELLIE, TURING, YUANBAO, DOCTOR]
GIRL = ("ella", "ellie")


def pic(P, **k):
    g = dict(hx=0, hy=0, rot=0, by=0, sq=0, look=0, ly=0, eyes="open", mouth="smile", sway=0, armL=None, armR=None, prop=None, pt=0,
             run=None, air=0, lie=False, fx=None, ft=0, legs=0, trunk=0, spin=0, hold=None, light=0)
    g.update(k)
    G = type("G", (), g)
    c, K = C(), P["kind"]
    G.rot *= {"doctor": 0.55, "ellie": 0.6}.get(K, 1)  # wide heads have little room to tilt
    girl = K in GIRL
    dy = -G.air
    # what is held brings the hands to it
    if G.hold == "tea":
        G.armL, G.armR = [(48 + q, 80 + G.by - 3 - G.pt * 11 + 3.4) for q in (-9.5, 9.5)]
    if G.hold == "bamboo":
        G.armR = (61, 77 + G.by)
    if G.hold == "note":
        G.armL = (30, 86 + G.by)
        G.armR = (40 - 7 + 12 * ((G.pt * 3) % 1) + 6, 81 + G.by - 3 + 4 * min(2, int(G.pt * 3)) - 4)
    sw = G.sway
    t = 0 if G.run is None else G.run * 2 * math.pi
    if G.run is not None:
        dy -= abs(math.sin(t)) * 3
    cx = 48
    hx0, hy0 = cx + G.hx, {"ella": 42, "ellie": 42, "turing": 42, "yuanbao": 44, "doctor": 44}[K] + dy + G.hy + G.by * 0.8
    if G.lie:
        hy0 = 66 + G.hy
    piv = (hx0, hy0 + 20)
    front_of = hy0 + (26 if K == "turing" else 14)  # hands above this are drawn over the head
    R = lambda pts: rotp(pts, piv, G.rot)
    by = 80 + dy + G.by

    # ---------------------------------------------------------------- behind the body
    if K == "ella":
        w = 3 * sw
        back = R([(hx0 - 24, hy0 - 6), (hx0 + 24, hy0 - 6)]) + (
            [(hx0 + 31 + w, hy0 + 18), (hx0 + 27 + w, hy0 + 27), (hx0 - 27 + w, hy0 + 27), (hx0 - 31 + w, hy0 + 18)] if G.lie else
            bez([(hx0 + 29, hy0 + 10), (hx0 + 33 + w, hy0 + 26), (hx0 + 25 + w, hy0 + 34), (hx0 + 29 + w, hy0 + 44)], 10) +
            [(hx0 + 20 + w, hy0 + 41), (hx0 - 20 + w, hy0 + 41)] +
            bez([(hx0 - 29 + w, hy0 + 44), (hx0 - 25 + w, hy0 + 34), (hx0 - 33 + w, hy0 + 26), (hx0 - 29, hy0 + 10)], 10))
        c.part(c.poly(back), P["hair"], P["hairS"], sh=(3, 3))
    if K == "ellie":
        for sd in (-1, 1):
            w = 4 * sw
            a = R([(hx0 + sd * 24, hy0 - 12)])[0]
            if G.lie:
                p = bez([a, (a[0] + sd * 14, a[1] + 4), (a[0] + sd * 13, a[1] + 22), (a[0] + sd * 8, a[1] + 34)])
            else:
                p = bez([a, (a[0] + sd * 17, a[1] - 6), (a[0] + sd * 18 + w * .6, a[1] + 20), (a[0] + sd * 2 + w, a[1] + 34), (a[0] + sd * 13 + w * 1.5, a[1] + 45)])
            m = stroke(c, p[:15], 9, 14) | stroke(c, p[14:], 14, 4)
            c.part(m, P["hair"], P["hairS"], P["hairL"], sh=(3, 2), lt=(1, 1))
    if K == "doctor":
        for sd in (-1, 1):
            f = sw * 0.16
            e = R(rotp(ell(hx0 + sd * 30.5, hy0 + 1, 13.8, 21, p=2.2), (hx0 + sd * 20, hy0 - 6), sd * f))
            c.part(c.poly(e), P["base"], P["shade"], sh=(2, 3))
            c.paint(c.poly(R(rotp(ell(hx0 + sd * 31.5, hy0 + 2, 9, 15, p=2.2), (hx0 + sd * 20, hy0 - 6), sd * f))), P["ear"])
    if K == "yuanbao":
        for sd in (-1, 1):
            c.part(c.poly(R(ell(hx0 + sd * 23, hy0 - 19, 9, 8.5))), P["dark"], P["darkS"], P["darkL"], sh=(2, 2), lt=(1, 1))

    # ---------------------------------------------------------------- body
    def limb(pts, col, colS, w=8.5, w1=None):
        c.part(stroke(c, pts, w, w1 or w), col, colS, sh=(1, 2))

    def hand(p, col, colS, r=4.4):
        c.part(c.poly(ell(p[0], p[1], r + 0.3, r)), col, colS, sh=(1, 1))

    def arm(side, to):
        sx, sy = cx + side * {"ella": 10, "ellie": 10, "turing": 17, "yuanbao": 15 + G.sq, "doctor": 14}[K], by - (12 if girl else 7)
        if to is None:
            to = (cx + side * ((18 if girl else 19) + G.sq), by + (3 if girl else 5))
            if G.run is not None:
                to = (cx + side * 19, by - 2 - side * math.sin(t) * 6)
        ctrl = ((sx + to[0]) / 2 + side * 3, (sy + to[1]) / 2 + 1)
        if to[1] < sy - 12 and abs(to[0] - cx) < 30:  # a raised arm goes round the face, not over it
            ctrl = (cx + side * 41, sy - 6)
        pts = bez([(sx, sy), ctrl, to])
        if girl:
            if K == "ella":  # bell sleeve with a frill at the wrist
                limb(pts, P["main"], P["mainS"], 6.5, 9)
                c.part(c.poly(ell(*pts[-3], 6, 4.6)), P["trim"], P["trimS"], sh=(1, 1))
            else:
                limb(pts, P["sleeve"], P["sleeveS"], 7, 8)
                c.part(stroke(c, pts[-4:-1], 8.6), P["main"], P["mainS"], sh=(1, 1))
            hand(to, P["skin"], P["skinS"], 3.7)
        elif K == "turing":
            limb(pts, P["joint"], P["jointS"], 5)
            hand(to, P["base"], P["shade"], 5)
        elif K == "yuanbao":
            limb(pts, P["dark"], P["darkS"], 9.5)
            hand(to, P["dark"], P["darkS"], 5)
        else:
            limb(pts, P["coat"], P["coatS"], 9.5)
            hand(to, P["base"], P["shade"], 4.8)

    def lifts():
        if G.run is None:
            return (0, 0) if not G.legs else ((G.legs, 0) if G.legs > 0 else (0, -G.legs))
        return max(0, math.sin(t)) * 6, max(0, -math.sin(t)) * 6

    if not G.lie:
        ll = lifts()
        for sd, up in zip((-1, 1), ll):
            if girl:
                x = cx + sd * 6.5
                y = 96.5 + (dy + 3 * abs(math.sin(t)) if G.run is not None else dy) - up
                c.part(stroke(c, [(x, min(88 + dy, y - 5)), (x, y - 1)], 6.4), P["sock"], P["trimS"], sh=(1, 0))
                c.part(c.poly(ell(x + sd * 0.8, y + 1, 5.4, 3.4)), P["shoe"], None)
                c.paint(c.poly(ell(x - 0.6, y - 0.2, 1.4, 0.8)), P["accS"] if K == "ella" else hx("A56A4B"))
            elif K == "turing":
                x = cx + sd * 10
                y = 96 + (0 if G.run is not None else dy) - up
                c.part(stroke(c, [(x, 88 + dy), (x, y - 2)], 6), P["joint"], P["jointS"], sh=(1, 0))
                c.part(c.poly(ell(x + sd, y, 8, 4.4, p=3)), P["base"], P["shade"], sh=(1, 2))
            else:
                x = cx + sd * 12
                y = 95.5 + (0 if G.run is not None else dy) - up
                col = (P["dark"], P["darkS"]) if K == "yuanbao" else (P["base"], P["shade"])
                c.part(stroke(c, [(x, 86 + dy), (x, y - 2)], 11), *col, sh=(1, 0))
                c.part(c.poly(ell(x + sd * 0.6, y, 9, 4.8)), *col, sh=(1, 2))
                if K == "doctor":
                    for q in (-4, 0, 4):
                        c.paint(c.poly(ell(x + sd + q, y + 2.4, 1.5, 1.2)), P["cream"])
        f = sw * 1.2
        if girl:
            hem = 91 if K == "ella" else 88
            half = 21 if K == "ella" else 17
            half += G.sq + abs(G.spin) * 3
            top = by - 17
            sk = [(cx - 8, by - 6), (cx + 8, by - 6)] + bez([(cx + 9, by - 5), (cx + half - 2, by), (cx + half + f, hem + dy + G.by)], 10) + \
                 [(cx + f * 0.5, hem + 2.5 + dy + G.by)] + bez([(cx - half + f, hem + dy + G.by), (cx - half + 2, by), (cx - 9, by - 5)], 10)
            if K == "ella":  # white frill under the hem
                m = np.zeros((H, W), bool)
                for i in range(8):
                    u = -1 + 2 * i / 7
                    m |= c.poly(ell(cx + f * 0.8 + u * (half - 1.5), hem + dy + G.by + 2.6 - abs(u) * 1.8, 3.6, 3.2))
                c.part(m, P["trim"], P["trimS"], sh=(0, 2))
            skirt = c.poly(sk)
            c.part(skirt, P["main"], P["mainS"], sh=(3, 1))
            if K == "ella":
                for u in (-0.62, 0, 0.62):  # a second tier and folds
                    c.paint(stroke(c, [(cx + u * 9, by - 2), (cx + f * 0.7 + u * half, hem - 1 + dy + G.by)], 1.2) & skirt, P["mainS"])
                for i in range(7):
                    u = -1 + 2 * i / 6
                    c.paint(c.poly(ell(cx + f * 0.5 + u * (half * 0.8), by + 3 + 1.4 * (1 - u * u), 2.4, 1.6)) & skirt, P["trim"])
                ap = c.poly([(cx - 5, by - 5), (cx + 5, by - 5), (cx + 7, by + 1), (cx - 7, by + 1)])
                c.paint(ap & skirt, P["trim"])
            else:
                for u in (-0.72, -0.36, 0, 0.36, 0.72):
                    c.paint(stroke(c, [(cx + u * 9, by - 4), (cx + f * 0.7 + u * half, hem + 1 + dy + G.by)], 1.2) & skirt, P["mainS"])
                hb = c.poly([(cx - 30, hem - 4 + dy + G.by), (cx + 30, hem - 4 + dy + G.by), (cx + 30, hem - 2.4 + dy + G.by), (cx - 30, hem - 2.4 + dy + G.by)])
                c.paint(hb & skirt, P["trim"])
            bod = c.poly(ell(cx, by - 10, 11.5, 9.5, p=3))
            c.part(bod, P["main"] if K == "ella" else P["sleeve"], P["mainS"] if K == "ella" else P["sleeveS"], sh=(2, 1))
            if K == "ella":
                c.paint(c.poly([(cx - 4, by - 20), (cx + 4, by - 20), (cx + 3, by - 2), (cx - 3, by - 2)]) & bod, P["trim"])
                for q in (-9, -5.5):
                    c.paint(c.poly(ell(cx, by + q + 1, 1.1, 1.1)), P["acc"])
            else:
                col = c.poly([(cx - 13, by - 21), (cx + 13, by - 21), (cx + 12, by - 11), (cx + 5, by - 11), (cx, by - 7), (cx - 5, by - 11), (cx - 12, by - 11)])
                c.part(col & ndi.binary_dilation(bod), P["main"], P["mainS"], o=0, sh=(1, 1))
                for sd in (-1, 1):
                    c.paint(stroke(c, [(cx + sd * 11, by - 12.6), (cx + sd * 5.4, by - 12.6), (cx, by - 9)], 1) & bod, P["trim"])
        elif K == "turing":
            m = c.poly(ell(cx, by, 19 + G.sq, 15 - G.sq, p=3.4))
            c.part(m, P["base"], P["shade"], P["light"], sh=(3, 3), lt=(1, 1))
            pan = c.poly(ell(cx, by + 1, 10.5, 8, p=3.4))
            c.part(pan, P["screen"], None, o=0)
            for i, h in enumerate([3, 6, 4, 7]):  # little bars on the chest
                h = h + 1.6 * math.sin(sw * 3 + i * 1.7)
                c.paint(c.poly([(cx - 7 + i * 4, by + 6 - h), (cx - 5 + i * 4, by + 6 - h), (cx - 5 + i * 4, by + 6), (cx - 7 + i * 4, by + 6)]) & pan,
                        P["glow"] if i != 1 else P["acc"])
        elif K == "yuanbao":
            m = c.poly(ell(cx, by + 1, 22 + G.sq, 17.5 - G.sq, p=2.3))
            c.part(m, P["base"], P["shade"], sh=(3, 3))
            c.paint(c.poly(ell(cx, by - 16, 24, 9)) & m, P["dark"])
        else:
            m = c.poly(ell(cx, by + 1, 20 + G.sq, 17 - G.sq, p=2.4))
            c.part(m, P["coat"], P["coatS"], sh=(3, 3))
            c.paint(c.poly([(cx - 9, by - 18), (cx + 9, by - 18), (cx + 6, by + 20), (cx - 6, by + 20)]) & m, hx("F6E3B4"))
            for q in (3, 9):
                c.paint(c.poly(ell(cx, by + q, 1.1, 1.1)) & m, hx("C79A52"))
            for sd in (-1, 1):
                c.paint(stroke(c, [(cx + sd * 10, by - 16), (cx + sd * 7, by + 16)], 1.3) & m, P["coatS"])
            c.paint(c.poly([(cx + 8, by + 3), (cx + 15, by + 3), (cx + 14, by + 9), (cx + 9, by + 9)]) & m, P["coatS"])
            c.paint(stroke(c, [(cx + 11, by + 5), (cx + 11, by - 0.5)], 1.6), P["acc"])
    front = G.prop == "book" or G.hold or G.armL or G.armR
    if not G.lie and not front:
        arm(-1, G.armL), arm(1, G.armR)
    if not G.lie and front and G.prop != "book":
        for sd, a in ((-1, G.armL), (1, G.armR)):
            if a is None or a[1] > front_of:
                arm(sd, a)

    if G.lie:  # face down on a pillow, looking at the reader
        c.part(c.poly(ell(50, 80, 36, 13, p=2.4)), hx("8FB7E8"), hx("6C94C9"), sh=(2, 3))
        for q in (30, 50, 70):
            c.paint(c.poly(ell(q + 4, 76, 1.6, 1.6)), WHITE)
        c.part(c.poly(ell(46, 94, 38, 7.5, p=3)), hx("FFF4DC"), hx("E3CFA9"), sh=(2, 2))

    # ---------------------------------------------------------------- head
    fx, fy = hx0 + G.look * 4.5, hy0 + G.ly * 3
    if girl:
        skull = c.poly(R(ell(hx0, hy0 - 3, 28, 24.5, p=2.2)))
        c.part(skull, P["hair"], P["hairS"], P["hairL"], sh=(3, 3), lt=(1, 2))
        for sd in (-1, 1):
            c.part(c.poly(R(ell(hx0 + sd * 23.5, hy0 + 7, 3.4, 4.2))), P["skin"], P["skinS"], sh=(1, 1))
        face = c.poly(R(ell(hx0, hy0 + 3, 23, 18.5, p=2.5)))
        c.part(face, P["skin"], P["skinS"], sh=(0, 2))
        m = face
    elif K == "turing":
        c.part(stroke(c, R([(hx0, hy0 - 22), (hx0 + sw * 2, hy0 - 31)]), 3), P["joint"], P["jointS"], sh=(1, 0))
        c.part(c.poly(ell(*R([(hx0 + sw * 2.4, hy0 - 34)])[0], 4.4, 4.4)), P["acc"] if not G.light else hx("FFE36B"), P["accS"] if not G.light else hx("F0B52C"), sh=(1, 1))
        for sd in (-1, 1):
            c.part(c.poly(R(ell(hx0 + sd * 31, hy0 + 1, 4.6, 8, p=3))), P["acc"], P["accS"], sh=(1, 2))
        m = c.poly(R(ell(hx0, hy0, 30, 22.5, p=4)))
        c.part(m, P["base"], P["shade"], P["light"], sh=(3, 3), lt=(1, 1))
        scr = c.poly(R(ell(hx0, hy0 + 1, 24, 16, p=4)))
        c.part(scr, P["screen"], None)
        c.paint(stroke(c, R([(hx0 - 19, hy0 - 10), (hx0 - 10, hy0 - 12)]), 1.6) & scr, hx("4A5C86"))
    else:
        rx, ry = (31, 24) if K == "yuanbao" else (27, 23.5)
        m = c.poly(R(ell(hx0, hy0, rx, ry, p=2.35)))
        c.part(m, P["base"], P["shade"], P["light"], sh=(2, 3), lt=(1, 2))
        if K == "yuanbao":
            for sd in (-1, 1):
                c.paint(c.poly(R(ell(fx + sd * 13.5, fy + 3, 8.4, 10, rot=sd * 0.5))) & m, P["dark"])

    # ---------------------------------------------------------------- eyes and mouth
    ey, ex = fy + (6 if girl else 1 if K == "turing" else 2), {"turing": 11, "yuanbao": 13, "doctor": 11.5}.get(K, 11)
    line = P["glow"] if K == "turing" else WHITE if K == "yuanbao" else P["eye"]
    for sd in (-1, 1):
        x = fx + sd * ex * (1 - 0.1 * abs(G.look))
        e = G.eyes
        if e == "wink":
            e = "happy" if sd > 0 else "open"
        if K == "doctor":  # the lenses go under the eyes
            c.paint(c.poly(R(ell(x, ey, 9.4, 9.4))), P["lens"])
        if K == "turing":
            if e in ("open", "wide", "up", "down"):
                oy = {"up": -2.5, "down": 2.5}.get(e, 0)
                rr = (4, 5.6) if e != "wide" else (5, 7)
                em = c.poly(R(ell(x, ey + oy, *rr, p=3)))
                c.paint(em, P["glow"])
                c.paint(c.poly(R(ell(x - 1.2, ey - 2.2 + oy, 1.3, 1.5))) & em, WHITE)
            elif e == "happy":
                c.paint(stroke(c, R([(x - 5, ey + 3), (x, ey - 3.5), (x + 5, ey + 3)]), 2.6), P["glow"])
            elif e in ("blink", "sleep"):
                c.paint(stroke(c, R([(x - 5, ey + 1), (x + 5, ey + 1)]), 2.4), P["glow"])
            elif e == "sad":
                c.paint(stroke(c, R([(x + sd * 5, ey + 2), (x - sd * 4, ey - 2.5)]), 2.6), P["glowS"])
        elif e in ("open", "wide", "up", "down"):
            r = {"ella": (5.2, 6.8), "ellie": (5.2, 6.8), "yuanbao": (4.6, 5.6), "doctor": (4.4, 5.6)}[K]
            if e == "wide":
                r = (r[0] + 0.7, r[1] + 0.9)
            em = c.poly(R(ell(x, ey, *r)))
            if K == "yuanbao":
                c.paint(ndi.binary_dilation(em), hx("6E6A80"))
            c.paint(em, P["eye"])
            oy = {"up": -2, "down": 2}.get(e, 0)
            c.paint(c.poly(R(ell(x, ey + 2.8 + oy * 0.4, r[0] - 1.4, r[1] * 0.45))) & em, P["iris"])
            c.paint(c.poly(R(ell(x - 1.5, ey - 2.6 + oy, 2.1, 2.3))) & em, WHITE)
            c.paint(c.poly(R(ell(x + 2, ey + 2.2 + oy * 0.5, 1.1, 1.1))) & em, WHITE)
            if girl:
                c.paint(stroke(c, R(bez([(x - sd * 4.6, ey - 4.6), (x - sd * 1, ey - 9.8), (x + sd * 5.6, ey - 8.4), (x + sd * 6.4, ey - 1.6)])), 1.9), P["eye"])
                c.paint(stroke(c, R(bez([(x - sd * 3, ey - 11.4), (x + sd * 1, ey - 13), (x + sd * 5, ey - 11.4)])), 1.1) & face, P["brow"])
        elif e == "happy":
            c.paint(stroke(c, R(bez([(x - 5.2, ey + 3), (x, ey - 6.5), (x + 5.2, ey + 3)])), 2.3), line)
        elif e in ("blink", "sleep"):
            c.paint(stroke(c, R(bez([(x - 5.2, ey + 1), (x, ey + 6), (x + 5.2, ey + 1)])), 2.3), line)
        elif e == "sad":
            em = c.poly(R(ell(x, ey + 1, 4.6, 5.6)))
            c.paint(em, P["eye"])
            c.paint(c.poly(R(ell(x, ey + 3.6, 3.2, 2.2))) & em, P["iris"])
            c.paint(c.poly(R(ell(x - 1.4, ey - 1, 1.9, 1.9))) & em, WHITE)
            c.paint(stroke(c, R([(x + sd * 5, ey - 7), (x - sd * 4, ey - 9.5)]), 1.8), P.get("brow", P.get("shade") if K != "yuanbao" else P["darkL"]))
        if K == "turing":
            if e in ("happy",) or G.mouth in ("open", "big"):
                c.paint(c.poly(R(ell(x + sd * 6, ey + 7.5, 3, 1.8))) & scr, P["blush"])
        else:
            c.paint(c.poly(R(ell(x + sd * (4.6 if K != "yuanbao" else 9), ey + (8.6 if girl else 10.5), 3.8, 2.1))) & m, P["blush"])
        if K == "doctor":
            ring = c.poly(R(ell(x, ey, 9.8, 9.8))) & ~c.poly(R(ell(x, ey, 8, 8)))
            c.paint(ring, P["glass"])
            if e not in ("blink", "sleep", "happy"):
                c.paint(stroke(c, R([(x + 3.8, ey - 5.6), (x + 5.8, ey - 3.6)]), 1.3), WHITE)
    if K == "doctor":
        c.paint(stroke(c, R([(fx - 2.4, ey - 1), (fx + 2.4, ey - 1)]), 2), P["glass"])

    mt, ink = G.mouth, (P["glow"] if K == "turing" else P["eye"])
    mx, my = fx, fy + {"ella": 14.5, "ellie": 14.5, "turing": 8.5, "yuanbao": 13.5, "doctor": 17}[K]
    if K == "yuanbao":
        c.paint(c.poly(R(ell(fx, fy + 9.5, 3.8, 2.5))), P["nose"])
        c.paint(c.poly(R(ell(fx - 1, fy + 8.8, 1.1, 0.7))), hx("9A93A5"))
    if K == "doctor":
        mx, my = fx + 9, fy + 15.5  # beside the trunk
    if mt in ("smile", "w"):
        if K == "yuanbao":
            for sd in (-1, 1):
                c.paint(stroke(c, R(bez([(mx, my), (mx + sd * 1.4, my + 3.2), (mx + sd * 4.8, my + 1)])), 1.5), ink)
        elif K != "doctor":
            c.paint(stroke(c, R(bez([(mx - 3.4, my), (mx, my + 3.4), (mx + 3.4, my)])), 1.6), ink)
        else:
            c.paint(stroke(c, R(bez([(mx - 4, my + 2), (mx, my + 3.6), (mx + 3.4, my)])), 1.6), ink)
    elif mt in ("open", "big", "o"):
        q = {"open": (3.6, 3), "big": (4.8, 4.6), "o": (2.1, 2.4)}[mt]
        if K == "doctor":
            q = (q[0] * 0.95, q[1])
        mm = c.poly(R(ell(mx, my + 1.8, *q)))
        if K == "turing":
            c.paint(mm, P["glow"])
            c.paint(ndi.binary_erosion(mm, iterations=1) & (mt != "o"), P["glowS"])
        else:
            c.paint(ndi.binary_dilation(mm) & ~mm, ink)
            c.paint(mm, hx("A83246"))
            c.paint(c.poly(R(ell(mx, my + 1.8 + q[1] * 0.65, q[0] * 0.7, q[1] * 0.5))) & mm, hx("FF8E93"))
    elif mt == "flat":
        c.paint(stroke(c, R(bez([(mx - 3.4, my + 3), (mx, my + 0.4), (mx + 3.4, my + 3)])), 1.6), ink)

    # ---------------------------------------------------------------- in front of the face
    if girl:
        if K == "ella":  # straight fringe and side locks
            fr = c.poly(R([(hx0 - 24, hy0 + 4), (hx0 - 24, hy0 - 14), (hx0 - 10, hy0 - 25), (hx0 + 10, hy0 - 25), (hx0 + 24, hy0 - 14), (hx0 + 24, hy0 + 4),
                           (hx0 + 19, hy0 - 3), (hx0 + 15, hy0 - 1), (hx0 + 10, hy0 - 4.5), (hx0 + 5, hy0 - 2), (hx0, hy0 - 5), (hx0 - 5, hy0 - 2),
                           (hx0 - 10, hy0 - 4.5), (hx0 - 15, hy0 - 1), (hx0 - 19, hy0 - 3)]))
            c.paint(fr, P["hair"])
            low = ndi.binary_dilation(fr) & ~fr & face
            c.paint(low, P["hairS"])
            c.paint(stroke(c, R(bez([(hx0 - 17, hy0 - 12), (hx0, hy0 - 19), (hx0 + 17, hy0 - 12)])), 2.4) & fr, P["hairL"])
            for sd in (-1, 1):
                w = 1.5 * sw
                lock = stroke(c, R(bez([(hx0 + sd * 24, hy0 - 4), (hx0 + sd * 27, hy0 + 10), (hx0 + sd * 21, hy0 + 18)])) + bez(
                    [(hx0 + sd * 21, hy0 + 18), (hx0 + sd * 27 + w, hy0 + 24), (hx0 + sd * 22 + w, hy0 + (31 if not G.lie else 24))]), 7.5, 4)
                c.part(lock, P["hair"], P["hairS"], sh=(2, 1))
            # frilled band and a big bow
            band = R(bez([(hx0 - 27, hy0 - 10), (hx0 - 18, hy0 - 32), (hx0 + 18, hy0 - 32), (hx0 + 27, hy0 - 10)]))
            mm = np.zeros((H, W), bool)
            for i in range(1, len(band) - 1, 2):
                mm |= c.poly(ell(*band[i], 3.4, 3.4))
            c.part(mm, P["trim"], P["trimS"], sh=(1, 1))
            c.paint(stroke(c, R(bez([(hx0 - 24, hy0 - 10), (hx0 - 16, hy0 - 28), (hx0 + 16, hy0 - 28), (hx0 + 24, hy0 - 10)])), 2), P["acc"])
            bow = (hx0 + 19, hy0 - 24)
        else:
            fr = c.poly(R([(hx0 - 24, hy0 + 6), (hx0 - 25, hy0 - 12), (hx0 - 10, hy0 - 26), (hx0 + 10, hy0 - 26), (hx0 + 25, hy0 - 12), (hx0 + 24, hy0 + 6),
                           (hx0 + 20, hy0 - 4), (hx0 + 12, hy0 - 6), (hx0 + 5, hy0 - 11), (hx0 - 1, hy0 - 3), (hx0 - 9, hy0 - 2), (hx0 - 18, hy0 - 6)]))
            c.paint(fr, P["hair"])
            c.paint(ndi.binary_dilation(fr) & ~fr & face, P["hairS"])
            c.paint(stroke(c, R(bez([(hx0 - 18, hy0 - 12), (hx0 - 4, hy0 - 20), (hx0 + 16, hy0 - 14)])), 2.4) & fr, P["hairL"])
            for sd in (-1, 1):
                c.part(stroke(c, R(bez([(hx0 + sd * 24, hy0 - 4), (hx0 + sd * 26, hy0 + 8), (hx0 + sd * 23, hy0 + 17)])), 5.5, 2.5), P["hair"], P["hairS"], sh=(1, 1))
            c.part(stroke(c, R(bez([(hx0 + 2, hy0 - 26), (hx0 + 5, hy0 - 34), (hx0 + 11, hy0 - 32)])), 3.4, 1.6), P["hair"], P["hairS"], sh=(1, 1))
            c.paint(stroke(c, R([(hx0 + 13, hy0 - 9), (hx0 + 19, hy0 - 7)]), 2.6), hx("FFD34F"))
            bow = None

        def ribbon(x, y, k, col, colS):
            for sd in (-1, 1):
                c.part(c.poly(R([(x, y), (x + sd * 7 * k, y - 5 * k), (x + sd * 9 * k, y), (x + sd * 7 * k, y + 5 * k)])), col, colS, sh=(1, 2))
            c.part(c.poly(R(ell(x, y, 2.4 * k, 2.6 * k))), col, colS, sh=(1, 1))

        if bow:
            ribbon(*bow, 1.05, P["main"], P["mainS"])
        else:
            for sd in (-1, 1):
                ribbon(hx0 + sd * 25, hy0 - 13, 0.72, P["acc"], P["accS"])
        if not G.lie:
            R0, R = R, (lambda p: p)
            ribbon(cx, by - 14.5 if K == "ella" else by - 9, 0.75 if K == "ella" else 0.85, P["acc"], P["accS"])
            R = R0
    if K == "doctor":
        s = G.trunk
        top = R([(fx, fy + 10)])[0]
        if s >= 0:  # hangs and swings
            tr = bez([top, (top[0] - 1, top[1] + 9), (top[0] - 2 - 3 * sw, top[1] + 17), (top[0] - 8 - 4 * sw, top[1] + 18 - s * 3)])
        else:  # lifted beside the face
            tr = bez([top, (top[0] - 1, top[1] + 15), (top[0] - 27, top[1] + 17), (top[0] - 31, top[1] - 8 + 9 * s)])
        mm = stroke(c, tr, 9.5, 7)
        c.part(mm, P["base"], P["shade"], P["light"], sh=(2, 2), lt=(1, 1))
        for i in (8, 13, 18):
            a, b = tr[i], tr[i + 1]
            n = math.hypot(b[0] - a[0], b[1] - a[1]) or 1
            u = ((b[1] - a[1]) / n * 3, -(b[0] - a[0]) / n * 3)
            c.paint(stroke(c, [(a[0] - u[0], a[1] - u[1]), (a[0] + u[0], a[1] + u[1])], 1) & mm, P["shade"])
        # square cap
        cap = [(hx0 - 14, hy0 - 24), (hx0 + 14, hy0 - 24), (hx0 + 13, hy0 - 17), (hx0 - 13, hy0 - 17)]
        c.part(c.poly(R(cap)), P["cap"], P["capS"], sh=(1, 2))
        c.part(c.poly(R([(hx0 - 24, hy0 - 27), (hx0, hy0 - 34), (hx0 + 24, hy0 - 27), (hx0, hy0 - 21)])), P["cap"], P["capS"], hx("5A5E8C"), sh=(0, 2))
        q = R([(hx0, hy0 - 28), (hx0 + 19, hy0 - 25)]) + [(R([(hx0 + 19, hy0 - 25)])[0][0] + sw * 1.5, R([(hx0 + 19, hy0 - 25)])[0][1] + 10)]
        c.paint(stroke(c, q, 1.6), P["gold"])
        c.part(c.poly(ell(q[2][0], q[2][1], 2.2, 3)), P["gold"], None)
    if K == "yuanbao" and not G.lie and G.prop != "book":  # a gold ingot on a red cord
        y = by - 9
        c.paint(stroke(c, bez([(cx - 15, by - 14), (cx, by - 8), (cx + 15, by - 14)]), 1.8), hx("E2504A"))
        ing = c.poly([(cx - 9, y - 2), (cx - 5, y + 1), (cx + 5, y + 1), (cx + 9, y - 2), (cx + 6, y + 6), (cx - 6, y + 6)]) | c.poly(ell(cx, y + 0.5, 4.4, 3.4))
        c.part(ing, P["gold"], P["goldS"], sh=(1, 2))
        c.paint(c.poly(ell(cx - 1.4, y - 0.8, 1.3, 1)), hx("FFF0A8"))

    # ---------------------------------------------------------------- arms raised past the face, props
    if not G.lie and front and G.prop != "book":
        for sd, a in ((-1, G.armL), (1, G.armR)):
            if a is not None and a[1] <= front_of:
                arm(sd, a)
    pad = {"ella": ("skin", "skinS"), "ellie": ("skin", "skinS"), "turing": ("base", "shade"), "yuanbao": ("dark", "darkS"), "doctor": ("base", "shade")}[K]
    if G.prop == "book":
        y = 84 + dy
        tt = G.pt
        cover = [(22, y - 5), (47, y - 1), (49, y - 1), (74, y - 5), (75, y + 11), (49, y + 15), (47, y + 15), (21, y + 11)]
        cc = {"ella": ("8E5BB5", "6C4191"), "ellie": ("E2705A", "B64E41"), "turing": ("2FA7A0", "1F7F7C"), "yuanbao": ("4FA84A", "37803A"), "doctor": ("A8553B", "7F3C2A")}[K]
        c.part(c.poly(cover), hx(cc[0]), hx(cc[1]), sh=(0, 3))
        for sd in (-1, 1):
            c.part(c.poly([(48 + sd, y - 1), (48 + sd * 13, y - 7), (48 + sd * 23, y - 7), (48 + sd * 23.5, y + 7), (48 + sd * 13, y + 7.5), (48 + sd, y + 12)]), hx("FFFDF4"), None)
            for q in (0, 3.4, 6.8):
                c.paint(stroke(c, [(48 + sd * 5, y - 0.2 + q), (48 + sd * 13, y - 3.4 + q), (48 + sd * 19, y - 3.4 + q)], 1), hx("C9BFAE"))
        if tt:
            a = math.pi * tt
            tx, ty = 48 + math.cos(a) * 22, y - 7 - math.sin(a) * 13
            c.part(c.poly([(48, y - 1), (tx, ty), (tx, ty + 14), (48, y + 12)]), WHITE, hx("E4DCCB"), sh=(1, 2))
        for x in (23, 73):
            c.part(c.poly(ell(x, y + 6, 4.6, 4.2)), P[pad[0]], P[pad[1]], sh=(1, 1))
    if G.hold == "note":  # writing in a little pad
        x, y = 40, by + 1
        c.part(c.poly(rotp([(x - 10, y - 8), (x + 8, y - 8), (x + 8, y + 9), (x - 10, y + 9)], (x, y), -0.12)), hx("FFF6D8"), hx("E8D7A6"), sh=(1, 1))
        for i in range(3):
            n = min(1, max(0, G.pt * 3 - i))
            if n > 0:
                c.paint(stroke(c, rotp([(x - 7, y - 3 + i * 4), (x - 7 + 12 * n, y - 3 + i * 4)], (x, y), -0.12), 1.2), hx("8A7A5C"))
        px, py = x - 7 + 12 * ((G.pt * 3) % 1), y - 3 + 4 * min(2, int(G.pt * 3))
        c.part(stroke(c, [(px, py), (px + 7, py - 8)], 2.6), hx("FFB03A"), hx("D98420"), sh=(1, 1))
        c.part(c.poly(ell(px + 6, py - 4, 4.2, 3.8)), P[pad[0]], P[pad[1]], sh=(1, 1))
        c.part(c.poly(ell(x - 10, y + 5, 3.8, 3.8)), P[pad[0]], P[pad[1]], sh=(1, 1))
    if G.hold == "bamboo":
        a = (cx + 15, by - 2)
        b = (fx + 5, my + 3)
        c.part(stroke(c, [a, b], 4.6), P["leaf"], P["leafS"], sh=(1, 1))
        for u in (0.35, 0.7):
            q = (a[0] * (1 - u) + b[0] * u, a[1] * (1 - u) + b[1] * u)
            c.paint(c.poly(ell(*q, 1, 2.2)), P["leafS"])
        for r in (0.4, 1.3):
            c.part(c.poly(rotp(ell(a[0] + 8, a[1], 6, 2.2), a, r)), P["leaf"], P["leafS"], sh=(0, 1))
        c.part(c.poly(ell(a[0] - 2, a[1] - 1, 5, 4.6)), P["dark"], P["darkS"], sh=(1, 1))
    if G.hold == "tea":
        x, y = cx, by - 3 - G.pt * 11
        c.part(c.poly(ell(cx, by + 5, 13, 2.8)), P["trim"], P["trimS"], sh=(0, 1))
        c.part(c.poly(ell(x + 9, y, 3.4, 3.6)) & ~c.poly(ell(x + 9, y, 1.6, 1.8)), hx("9FE0D2"), None)
        c.part(c.poly([(x - 8, y - 5), (x + 8, y - 5), (x + 7, y + 2), (x + 4, y + 5), (x - 4, y + 5), (x - 7, y + 2)]), hx("9FE0D2"), hx("6DBFB0"), sh=(2, 1))
        c.paint(c.poly(ell(x, y - 4, 6.4, 1.8)), hx("C9773F"))
        for sd in (-1, 1):
            c.part(c.poly(ell(x + sd * 9.5, y + 3.4, 3.8, 3.6)), P["skin"], P["skinS"], sh=(1, 1))

    # ---------------------------------------------------------------- small signs in the air
    if G.fx == "think":
        for i in range(3):
            if i <= G.ft:
                c.part(c.poly(ell(79 + i * 5.4, 15 - i * 3.6, 1.7 + i * 0.6, 1.7 + i * 0.6)), WHITE, None)
    if G.fx == "zzz":
        for i in range(2):
            z = (G.ft + i * 3) % 6
            c.part(stamp(c, ZED, 74 + z * 2, 36 - z * 4, 1 if z < 3 else 2), hx("9CC0FF"), None)
    if G.fx == "heart":
        for i, (x, y) in enumerate(((86, 24), (9, 22))):
            c.part(stamp(c, HEART, x - 4, y - G.ft * 2.2 - i * 2), hx("FF6F86"), None)
    if G.fx == "star":
        for i, (x, y) in enumerate(((86, 18), (9, 24), (82, 44))):
            r = 4.4 if (G.ft + i) % 3 else 2.4
            c.part(c.poly([(x, y - r), (x + r * 0.3, y - r * 0.3), (x + r, y), (x + r * 0.3, y + r * 0.3), (x, y + r), (x - r * 0.3, y + r * 0.3), (x - r, y), (x - r * 0.3, y - r * 0.3)]),
                   hx("FFD94F"), None)
    if G.fx == "drop":
        y = 26 + G.ft * 1.5
        c.part(c.poly(ell(83, y, 2.6, 3.4)) | c.poly([(80.8, y - 1), (85.2, y - 1), (83, y - 6)]), hx("8FD0FF"), None)
    if G.fx == "bulb":
        c.part(c.poly(ell(84, 13, 6, 6)), hx("FFE36B"), hx("F0B52C"), sh=(1, 2))
        c.part(c.poly([(81.5, 19), (86.5, 19), (86, 23), (82, 23)]), hx("B9C2CF"), None)
    if G.fx == "note":
        x, y = 82, 17 - (G.ft % 3)
        c.part(c.poly(ell(x, y + 6, 2.8, 2.2)) | c.poly([(x + 1.4, y + 6), (x + 3, y + 6), (x + 3, y - 4), (x + 1.4, y - 4)])
               | c.poly([(x + 1.4, y - 4), (x + 6.5, y - 2), (x + 6.5, y + 0.6), (x + 1.4, y - 1)]), hx("FFD34F"), None)
    m = c.a[..., 3] > 0
    c.paint(ndi.binary_dilation(m) & ~m, OUT)
    return Image.fromarray(c.a)


def cast_rows(P):
    """Every state: name, seconds per frame, frames. The first twelve are the cat's and dog's."""
    K = P["kind"]
    girl = K in GIRL
    F = lambda **k: pic(P, **k)

    def rest(look):
        return [F(by=[0, .6, 1.2, 1.2, .6, 0][i], hy=[0, 0, .6, 1, .6, 0][i], sway=wave(i, 6) * .6, look=look, eyes="blink" if i == 4 else "open") for i in range(6)]
    resting = [.42, .24, .24, .24, .13, .42]
    yield "idle", resting, rest(0)
    yield "gazeLeft", resting, rest(-.9)
    yield "gazeRight", resting, rest(.9)
    yield "run", [.075] * 8, [F(run=i / 8, sway=wave(i, 8) * (.45 if girl else 1.1), rot=.03 * wave(i, 8), eyes="happy" if K == "yuanbao" else "open", mouth="open") for i in range(8)]
    yield "wave", [.14] * 4, [F(armR=(82 + [0, 4, 6, 4][i], 52 + [4, 0, 2, 0][i]), rot=[-.03, -.06, -.08, -.06][i], eyes="happy", mouth="open", sway=wave(i, 4) * .7) for i in range(4)]
    up = (18, 50), (78, 50)
    high = {"turing": .35, "ellie": .8}.get(K, 1)
    yield "jump", [.1, .11, .16, .11, .2], [
        F(sq=2.5, by=3.5, eyes="happy"),
        F(air=5 * high, eyes="happy", mouth="open", armL=(22, 60), armR=(74, 60), fx="heart", ft=0, sway=-.5),
        F(air=8 * high, eyes="happy", mouth="big", armL=up[0], armR=up[1], fx="heart", ft=1, sway=-1),
        F(air=5 * high, eyes="happy", mouth="open", armL=(22, 62), armR=(74, 62), fx="heart", ft=2, sway=.6),
        F(sq=2, by=2.5, eyes="happy", fx="heart", ft=3)]
    yield "sad", [.2] * 8, [F(eyes="blink" if i == 5 else "sad", mouth="flat", rot=.05 * wave(i, 8), hy=2, by=1, sway=-.4, fx="drop" if i > 2 else None, ft=i - 3) for i in range(8)]
    yield "listen", [.3, .2, .5, .5, .2, .13], [F(rot=[.04, .09, .13, .13, .09, .04][i], eyes="blink" if i == 5 else "wide", mouth="o" if i in (2, 3) else "smile",
                                                  armR=(79, 46) if 0 < i < 5 else None, sway=wave(i, 6) * .6) for i in range(6)]
    yield "think", [.24] * 6, [F(eyes="up", look=.5, ly=-.4, rot=-.04 + .02 * wave(i, 6), armR=(59, 66 + i % 2), mouth="flat", sway=wave(i, 6) * .5, fx="think", ft=min(i, 3) - 1) for i in range(6)]
    yield "read", [1.1, .9, .13, .9, 1.0, .14, .14, .14], [F(prop="book", eyes="blink" if i == 2 else "down", ly=.5, hy=[1, 1.6, 1.6, 1, 1, 1.4, 1.6, 1.4][i],
                                                              look=[-.5, -.15, 0, .2, .5, .4, 0, -.4][i], pt=[0, 0, 0, 0, 0, .15, .5, .85][i], sway=wave(i, 8) * .4) for i in range(8)]
    yield "talk", [.12] * 8, [F(mouth=["smile", "o", "open", "big"][i % 4], hy=-1 if i > 3 else 0, rot=.03 if i > 3 else -.02, armR=(72, 66) if i > 3 else (69, 71),
                               sway=.6 if i > 3 else -.2, fx="note", ft=i // 4) for i in range(8)]
    yield "sleep", [.45] * 6, [F(lie=True, eyes="sleep", hy=[0, .6, 1.2, 1.2, .6, 0][i], sway=.3 * wave(i, 6), fx="zzz", ft=i) for i in range(6)]
    # --- new for everyone
    yield "cheer", [.16] * 6, [F(armL=(17, 48 + 7 * (i % 2)), armR=(79, 48 + 7 * ((i + 1) % 2)), by=[0, 1.5][i % 2], eyes="happy", mouth="big" if i % 2 else "open", sway=wave(i, 2 * 3) * .8, fx="star", ft=i) for i in range(6)]
    yield "write", [.2] * 7, [F(hold="note", eyes="blink" if i == 5 else "down" if i < 6 else "happy", ly=.5, rot=.03, pt=min(1, i / 5.01), sway=wave(i, 7) * .3) for i in range(7)]
    yield "stretch", [.3, .2, .7, .2, .3], [F(eyes="blink"), F(armL=(20, 54), armR=(76, 54), eyes="sleep", mouth="o", by=-1), F(armL=(17, 44), armR=(79, 44), eyes="sleep", mouth="big", by=-2, sway=.5),
                                           F(armL=(20, 56), armR=(76, 56), eyes="sleep", mouth="o"), F(eyes="happy")]
    # --- each one's own
    if K == "ella":
        yield "curtsy", [.2, .2, .6, .6, .2], [F(armL=(48 - x, 83 - u), armR=(48 + x, 83 - u), by=b, spin=s, hy=h, rot=q, eyes=e, sway=0, mouth="smile") for b, s, x, u, h, q, e in ((0, .6, 22, 0, 0, 0, "open"), (1, 1.6, 27, 3, 1, .03, "happy"), (2, 2.2, 30, 5, 4, .05, "sleep"), (2, 2.2, 30, 5, 4.6, .05, "happy"), (1, 1.2, 25, 2, 1, .02, "open"))]
        yield "tea", [.5, .4, .9, .4, .5], [F(hold="tea", hy=h, eyes=e, pt=u, mouth="smile", fx="heart" if i > 3 else None, ft=0) for i, (h, e, u) in enumerate(((0, "open", 0), (.5, "blink", .5), (1, "sleep", 1), (.5, "sleep", .4), (0, "happy", 0)))]
    if K == "ellie":
        yield "salute", [.16, .5, .5, .16], [F(armR=(80, 48), eyes="open", mouth="smile", by=0), F(armR=(74, 34), eyes="open", mouth="open", by=-1, fx="star", ft=0), F(armR=(74, 34), eyes="happy", mouth="open", by=-1, fx="star", ft=1), F(armR=(80, 50), eyes="open")]
        yield "sway", [.14] * 6, [F(armL=(24 + 5 * wave(i, 6), 66), armR=(72 + 5 * wave(i, 6), 66), rot=.09 * wave(i, 6), sway=-1.4 * wave(i, 6, .1), eyes="happy", mouth="open", fx="note", ft=i) for i in range(6)]
    if K == "turing":
        yield "solved", [.2, .2, .4, .4, .3], [F(eyes="blink", mouth="flat"), F(eyes="up", mouth="flat", light=1), F(eyes="wide", mouth="open", armR=(80, 44), light=1, fx="bulb"), F(eyes="happy", mouth="open", armR=(80, 42), light=1, fx="bulb", by=-1), F(eyes="happy", light=1, fx="bulb")]
    if K == "yuanbao":
        yield "bamboo", [.22] * 6, [F(hold="bamboo", eyes="happy" if i > 2 else "open", mouth="open" if i % 2 else "smile", hy=.8 * (i % 2), sway=.3 * wave(i, 6)) for i in range(6)]
    if K == "doctor":
        yield "glasses", [.24, .2, .5, .5, .24], [F(eyes="open"), F(armR=(77, 54), eyes="blink"), F(armR=(73, 48), eyes="blink", hy=-1), F(armR=(73, 47), eyes="wide", hy=-1.5, fx="star", ft=1), F(eyes="happy", mouth="open")]
        yield "trumpet", [.18] * 6, [F(trunk=-.4 - .5 * abs(wave(i, 12)), eyes="happy", mouth="open", sway=wave(i, 6), fx="note", ft=i) for i in range(6)]
