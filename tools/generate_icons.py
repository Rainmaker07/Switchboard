#!/usr/bin/env python3
"""Draws the five Control Center app icons (iOS 26-style layered glass) into the asset catalog.

    python3 tools/generate_icons.py

Requires numpy and Pillow. Icons are 1024x1024, opaque, with square corners (iOS masks them).
"""
import json, os, shutil
import numpy as np
from PIL import Image, ImageFilter

N = 1024
ROOT = os.path.join(os.path.dirname(__file__), "..", "Switchboard", "Assets.xcassets")
yy, xx = np.mgrid[0:N, 0:N].astype(np.float32)
WHITE = np.array([1, 1, 1], dtype=np.float32)


def hexc(h):
    h = h.lstrip("#")
    return np.array([int(h[i:i + 2], 16) / 255 for i in (0, 2, 4)], dtype=np.float32)


def aa(d):
    return np.clip(0.5 - d, 0, 1)


def blur(a, r):
    if a.ndim == 2:
        return np.asarray(Image.fromarray((np.clip(a, 0, 1) * 255).astype(np.uint8)).filter(ImageFilter.GaussianBlur(r)), dtype=np.float32) / 255
    return np.stack([blur(a[..., i], r) for i in range(a.shape[-1])], -1)


def circle(cx, cy, r):
    return np.hypot(xx - cx, yy - cy) - r


def rrect(cx, cy, w, h, r):
    qx = np.abs(xx - cx) - (w / 2 - r)
    qy = np.abs(yy - cy) - (h / 2 - r)
    return np.hypot(np.maximum(qx, 0), np.maximum(qy, 0)) + np.minimum(np.maximum(qx, qy), 0) - r


def polygon(points, radius=0):
    """Signed distance to a convex polygon (clockwise or not), with rounded corners."""
    pts = np.array(points, dtype=np.float32)
    c = pts.mean(0)
    # shrink towards the centroid so that dilating by `radius` keeps the original size
    n = len(pts)
    best = np.full((N, N), 1e9, dtype=np.float32)
    inside = np.full((N, N), True)
    for i in range(n):
        a, b = pts[i], pts[(i + 1) % n]
        e = b - a
        L = np.hypot(*e)
        nrm = np.array([e[1], -e[0]]) / L
        if np.dot(nrm, a - c) < 0:
            nrm = -nrm
        # push the edge inward by radius
        a2, b2 = a - nrm * radius, b - nrm * radius
        pts[i] = a2  # (only used via recomputed edges below)
    # rebuild shrunk polygon by intersecting shrunk half-planes
    half = []
    for i in range(n):
        a, b = np.array(points[i], dtype=np.float32), np.array(points[(i + 1) % n], dtype=np.float32)
        e = b - a
        L = np.hypot(*e)
        nrm = np.array([e[1], -e[0]]) / L
        if np.dot(nrm, a - c) < 0:
            nrm = -nrm
        half.append((nrm, a - nrm * radius))
    d_in = np.full((N, N), -1e9, dtype=np.float32)
    for nrm, p in half:
        d_in = np.maximum(d_in, (xx - p[0]) * nrm[0] + (yy - p[1]) * nrm[1])
    # distance to the shrunk polygon's vertices/edges for outside points
    verts = []
    for i in range(n):
        n1, p1 = half[i]
        n2, p2 = half[(i + 1) % n]
        A = np.array([n1, n2], dtype=np.float32)
        bvec = np.array([np.dot(n1, p1), np.dot(n2, p2)], dtype=np.float32)
        verts.append(np.linalg.solve(A, bvec))
    dist = np.full((N, N), 1e9, dtype=np.float32)
    for i in range(n):
        a, b = verts[i], verts[(i + 1) % n]
        e = b - a
        t = np.clip(((xx - a[0]) * e[0] + (yy - a[1]) * e[1]) / (e @ e), 0, 1)
        dist = np.minimum(dist, np.hypot(xx - (a[0] + t * e[0]), yy - (a[1] + t * e[1])))
    sd = np.where(d_in <= 0, d_in, dist)
    return sd - radius


def lin(c0, c1, angle_deg=90):
    a = np.deg2rad(angle_deg)
    t = ((xx - N / 2) * np.cos(a) + (yy - N / 2) * np.sin(a)) / N + 0.5
    t = np.clip(t, 0, 1)[..., None]
    return hexc(c0) * (1 - t) + hexc(c1) * t


def radial(cx, cy, r, inner, outer, power=1.0):
    t = (np.clip(np.hypot(xx - cx, yy - cy) / r, 0, 1) ** power)[..., None]
    return hexc(inner) * (1 - t) + hexc(outer) * t


def over(base, color, alpha):
    a = alpha[..., None] if alpha.ndim == 2 else alpha
    col = color if color.ndim == 3 else np.broadcast_to(color, base.shape)
    return base * (1 - a) + col * a


def screen(base, color, alpha):
    a = alpha[..., None] if alpha.ndim == 2 else alpha
    col = color if color.ndim == 3 else np.broadcast_to(color, base.shape)
    return 1 - (1 - base) * (1 - col * a)


def blob(img, cx, cy, r, color, strength):
    t = np.clip(1 - np.hypot(xx - cx, yy - cy) / r, 0, 1) ** 2 * strength
    return screen(img, hexc(color), t)


def shadow(img, sd, dy=26, blur_r=30, strength=0.4, color=(0, 0, 0)):
    m = blur(aa(np.roll(sd, dy, axis=0)), blur_r) * strength
    return over(img, np.array(color, dtype=np.float32), m)


def glass(img, sd, op=0.2, tint=WHITE, rim_w=11, rim=0.95, shade=True, drop=0.35):
    """Frosted glass slab: translucent body, light from the top-left, bright rim, soft shadow."""
    if drop:
        img = shadow(img, sd, strength=drop)
    a = aa(sd)
    top, bot = float(yy[sd < 0].min()) if (sd < 0).any() else 0, float(yy[sd < 0].max()) if (sd < 0).any() else N
    k = np.clip((yy - top) / max(bot - top, 1), 0, 1)
    body = op * (1.35 - 0.7 * k)
    img = over(img, tint, a * body)
    gy, gx = np.gradient(sd)
    nrm = np.hypot(gx, gy) + 1e-6
    nx, ny = gx / nrm, gy / nrm
    band = np.clip(1 - (-sd) / rim_w, 0, 1) * a
    lit = np.clip(nx * -0.55 + ny * -0.83, 0, 1)
    back = np.clip(nx * 0.55 + ny * 0.83, 0, 1)
    edge = band * (0.22 + 0.78 * lit + 0.28 * back) * rim
    img = over(img, WHITE, np.clip(edge, 0, 1))
    if shade:  # soft inner shade near the lower edge for depth
        inner = blur(a, 22)
        img = over(img, np.zeros(3, dtype=np.float32), np.clip(a - inner, 0, 1) * 0.0 + np.clip(a * (1 - inner) * 0.35, 0, 1) * back)
    return img


def spec(img, sd, cx, cy, rx, ry, strength=0.5):
    e = np.clip(1 - np.hypot((xx - cx) / rx, (yy - cy) / ry), 0, 1) ** 1.5
    return over(img, WHITE, e * aa(sd) * strength)


def mesh(base, blobs):
    img = base.copy()
    for cx, cy, r, c, s in blobs:
        img = blob(img, cx, cy, r, c, s)
    return img


# ----------------------------------------------------------------------------- icons

def lit(img, sd, col, strength=0.8, r=34):
    """A glowing shape."""
    img = screen(img, hexc(col), blur(aa(sd), r) * strength)
    return over(img, hexc(col), aa(sd))


def capsule(x0, y0, x1, y1, r):
    ex, ey = x1 - x0, y1 - y0
    t = np.clip(((xx - x0) * ex + (yy - y0) * ey) / max(ex * ex + ey * ey, 1), 0, 1)
    return np.hypot(xx - (x0 + t * ex), yy - (y0 + t * ey)) - r


def bulb_glyph(cx, cy, s):
    head = circle(cx, cy - 22 * s, 62 * s)
    neck = rrect(cx, cy + 34 * s, 66 * s, 54 * s, 20 * s)
    base = rrect(cx, cy + 82 * s, 54 * s, 18 * s, 9 * s)
    return np.minimum(np.minimum(head, neck), base)


def thermo_glyph(cx, cy, s):
    stem = capsule(cx, cy - 72 * s, cx, cy + 34 * s, 28 * s)
    return np.minimum(stem, circle(cx, cy + 50 * s, 52 * s))


def snow_glyph(cx, cy, s):
    d = np.full((N, N), 1e9, dtype=np.float32)
    for k in range(3):
        a = np.pi / 2 + k * np.pi / 3
        dx, dy = np.cos(a) * 86 * s, np.sin(a) * 86 * s
        d = np.minimum(d, capsule(cx - dx, cy - dy, cx + dx, cy + dy, 11 * s))
    return d


def power_glyph(cx, cy, s):
    ring = np.abs(circle(cx, cy + 6 * s, 66 * s)) - 12 * s
    gap = rrect(cx, cy - 56 * s, 60 * s, 70 * s, 4)
    ring = np.maximum(ring, -gap)
    return np.minimum(ring, capsule(cx, cy - 80 * s, cx, cy - 8 * s, 12 * s))


def icon_tiles():
    img = lin("#171033", "#0B0A18", 90)
    img = mesh(img, [(160, 180, 700, "#6A4BFF", 0.55), (900, 880, 760, "#FF8A2B", 0.55), (880, 140, 560, "#2EC4FF", 0.4)])
    tiles = [(337, 337, "#FFB347", "#FF7A2B", bulb_glyph), (687, 337, None, None, thermo_glyph),
             (337, 687, None, None, snow_glyph), (687, 687, None, None, power_glyph)]
    for cx, cy, c0, c1, glyph in tiles:
        sd = rrect(cx, cy, 310, 310, 92)
        if c0:
            img = shadow(img, sd, strength=0.4)
            img = screen(img, hexc(c1), blur(aa(sd), 60) * 0.55)
            img = over(img, lin(c0, c1, 70), aa(sd))
            img = glass(img, sd, op=0.0, rim=0.6, shade=False, drop=0)
        else:
            img = glass(img, sd, op=0.17)
        img = over(img, WHITE, aa(glyph(cx, cy, 1.0)) * 0.97)
    return img


def icon_dial():
    img = lin("#14141F", "#07070C", 90)
    img = mesh(img, [(512, 480, 700, "#33285F", 0.6), (860, 900, 620, "#FF7F2B", 0.35)])
    # tick ring: lit up to the current level
    for i in range(25):
        a = np.deg2rad(135 + i * 270 / 24)
        x0, y0 = 512 + np.cos(a) * 330, 512 + np.sin(a) * 330
        x1, y1 = 512 + np.cos(a) * 396, 512 + np.sin(a) * 396
        sd = capsule(x0, y0, x1, y1, 13)
        if i <= 17:
            t = i / 17
            col = hexc("#FFD36B") * (1 - t) + hexc("#FF5E3A") * t
            img = screen(img, col, blur(aa(sd), 22) * 0.8)
            img = over(img, col, aa(sd))
        else:
            img = over(img, WHITE, aa(sd) * 0.18)
    knob = circle(512, 512, 248)
    img = shadow(img, knob, dy=34, blur_r=40, strength=0.6)
    img = over(img, lin("#3A3950", "#1B1A28", 90), aa(knob))
    img = glass(img, knob, op=0.10, drop=0, rim_w=14)
    img = spec(img, knob, 440, 400, 170, 120, 0.3)
    # pointer: a groove cut into the knob with a raised, rounded marker sitting in it
    a = np.deg2rad(135 + 17 * 270 / 24)
    ux, uy = np.cos(a), np.sin(a)
    p0, p1 = (512 + ux * 104, 512 + uy * 104), (512 + ux * 212, 512 + uy * 212)
    groove = capsule(*p0, *p1, 30)
    g = aa(groove)
    img = over(img, hexc("#0C0B14"), g * 0.9)
    img = over(img, np.zeros(3, dtype=np.float32), np.clip(g - np.roll(np.roll(g, 9, 0), -5, 1), 0, 1) * 0.55)  # shaded upper wall
    img = over(img, WHITE, np.clip(g - np.roll(np.roll(g, -6, 0), 3, 1), 0, 1) * 0.35)  # lit lower lip
    bar = capsule(*p0, *p1, 19)
    b = aa(bar)
    img = over(img, np.zeros(3, dtype=np.float32), blur(aa(np.roll(np.roll(bar, 10, 0), 5, 1)), 7) * 0.7 * g)
    img = over(img, lin("#FFE7B0", "#FF8A2E", 90 + 0 * a), b)
    across = (xx - 512) * uy - (yy - 512) * ux  # signed distance across the marker, for a rounded profile
    img = over(img, WHITE, b * np.clip(1 - np.abs(across - 7) / 9, 0, 1) * 0.75)
    img = over(img, hexc("#7A2E06"), b * np.clip((-across - 4) / 15, 0, 1) * 0.55)
    img = screen(img, hexc("#FFA23C"), blur(b, 24) * 0.35)
    return img


def icon_faders():
    img = lin("#0C3650", "#14123A", 70)
    img = mesh(img, [(170, 200, 700, "#2ED3C6", 0.5), (900, 850, 760, "#FF4FA0", 0.55)])
    for cx, level, c0, c1, glyph in [(282, 0.72, "#FFD26B", "#FF8A2B", bulb_glyph),
                                     (512, 0.46, "#7BE3FF", "#2B8CFF", snow_glyph),
                                     (742, 0.60, "#FF9BC2", "#FF4F7B", thermo_glyph)]:
        track = rrect(cx, 512, 190, 640, 95)
        img = glass(img, track, op=0.16)
        top = 832 - 640 * level
        fill = np.maximum(track, top - yy)
        img = screen(img, hexc(c1), blur(aa(fill), 40) * 0.45)
        img = over(img, lin(c0, c1, 90), aa(fill))
        img = over(img, WHITE, aa(glyph(cx, 726, 0.66)))
    return img


def icon_hub():
    img = lin("#FBF7F0", "#E6DED2", 90)
    img = mesh(img, [(180, 150, 640, "#FFD9B0", 0.6), (880, 900, 640, "#C9D8FF", 0.6)])
    dark = hexc("#2A2740")
    nodes = [(512, 214, "#FF9F2E", bulb_glyph), (254, 661, "#2B8CFF", snow_glyph), (770, 661, "#FF4F7B", thermo_glyph)]
    for cx, cy, _, _ in nodes:
        img = over(img, dark, aa(capsule(512, 512, cx, cy, 15)) * 0.55)
    for cx, cy, col, glyph in nodes:
        sd = circle(cx, cy, 138)
        img = shadow(img, sd, strength=0.28, color=(0.3, 0.2, 0.1))
        img = over(img, hexc(col), aa(sd))
        img = glass(img, sd, op=0.0, rim=0.55, shade=False, drop=0)
        img = over(img, WHITE, aa(glyph(cx, cy, 0.95)))
    core = circle(512, 512, 128)
    img = shadow(img, core, strength=0.4, color=(0.2, 0.15, 0.25))
    img = over(img, lin("#3B3760", "#1C1A30", 90), aa(core))
    img = glass(img, core, op=0.04, drop=0)
    img = lit(img, circle(512, 512, 44), "#FFC15C", 0.9)
    return img


def icon_gauge():
    img = lin("#1B0F3B", "#301052", 90)
    img = mesh(img, [(150, 900, 720, "#FF3FA4", 0.6), (900, 120, 720, "#3D6BFF", 0.7)])
    panel = rrect(512, 512, 700, 700, 210)
    img = glass(img, panel, op=0.14)
    # temperature curve across the panel
    pts = [(226, 640), (340, 690), (450, 560), (556, 610), (668, 410), (798, 340)]
    xs = np.arange(N)
    px, py = zip(*pts)
    curve = np.full(N, py[0], dtype=np.float32)
    for (x0, y0), (x1, y1) in zip(pts, pts[1:]):
        m = (xs >= x0) & (xs <= x1)
        t = (xs[m] - x0) / (x1 - x0)
        curve[m] = y0 + (y1 - y0) * (1 - np.cos(t * np.pi)) / 2
    curve[xs > pts[-1][0]] = py[-1]
    under = np.clip((yy - curve[None, :]) / 3, 0, 1) * aa(panel) * np.clip(1 - (yy - curve[None, :]) / 300, 0, 1)
    under *= ((xx >= pts[0][0]) & (xx <= pts[-1][0]))
    img = screen(img, hexc("#FFB04A"), under * 0.6)
    line = np.full((N, N), 1e9, dtype=np.float32)
    idx = np.arange(pts[0][0], pts[-1][0] + 1, 8)
    for i0, i1 in zip(idx, idx[1:]):
        line = np.minimum(line, capsule(i0, curve[i0], i1, curve[i1], 20))
    img = screen(img, hexc("#FF9A3C"), blur(aa(line), 30) * 1.0)
    img = over(img, lin("#FFE2A8", "#FF8A3C", 180), aa(line))
    img = lit(img, circle(pts[-1][0], py[-1], 44), "#FFFFFF", 0.7)
    img = over(img, WHITE, aa(thermo_glyph(330, 350, 1.25)) * 0.96)
    return img


ICONS = [("AppIcon", "Dial", icon_dial), ("Tiles", "Tiles", icon_tiles), ("Faders", "Faders", icon_faders),
         ("Hub", "Hub", icon_hub), ("Gauge", "Gauge", icon_gauge)]


def write_json(path, obj):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        json.dump(obj, f, indent=2)


def main():
    for entry in os.listdir(ROOT):  # drop any previous icon sets
        if entry.endswith((".appiconset", ".imageset")):
            shutil.rmtree(os.path.join(ROOT, entry))
    write_json(os.path.join(ROOT, "Contents.json"), {"info": {"author": "xcode", "version": 1}})
    for set_name, title, fn in ICONS:
        arr = np.clip(fn(), 0, 1)
        im = Image.fromarray((arr * 255 + 0.5).astype(np.uint8), "RGB")
        d = os.path.join(ROOT, f"{set_name}.appiconset")
        os.makedirs(d, exist_ok=True)
        im.save(os.path.join(d, "icon.png"))
        write_json(os.path.join(d, "Contents.json"), {
            "images": [{"filename": "icon.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"}],
            "info": {"author": "xcode", "version": 1}})
        pd = os.path.join(ROOT, f"Preview{title}.imageset")
        os.makedirs(pd, exist_ok=True)
        im.resize((256, 256), Image.LANCZOS).save(os.path.join(pd, "preview.png"))
        write_json(os.path.join(pd, "Contents.json"), {
            "images": [{"filename": "preview.png", "idiom": "universal"}],
            "info": {"author": "xcode", "version": 1}})
        print("wrote", set_name)


if __name__ == "__main__":
    main()
