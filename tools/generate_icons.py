#!/usr/bin/env python3
"""Draws the five Switchboard app icons (iOS 26-style layered glass) into the asset catalog.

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

def bulb_shapes(cx=512, cy=450):
    head = circle(cx, cy, 235)
    neck = rrect(cx, cy + 190, 250, 150, 64)
    body = np.minimum(head, neck)
    cap1 = rrect(cx, cy + 290, 212, 56, 28)
    cap2 = rrect(cx, cy + 362, 132, 56, 28)
    return body, cap1, cap2


def icon_prism():
    img = lin("#190A45", "#2B0F5E", 90)
    img = mesh(img, [(180, 880, 760, "#FF3FA4", 0.85), (900, 860, 700, "#FF8A2B", 0.8), (780, 120, 700, "#4D6BFF", 0.75)])
    body, cap1, cap2 = bulb_shapes()
    img = glass(img, body, op=0.20)
    # warm filament glow inside the glass
    glow = blur(aa(circle(512, 470, 150)), 60)
    img = screen(img, hexc("#FFB24D"), glow * 0.95 * aa(body))
    core = blur(aa(circle(512, 470, 70)), 30)
    img = screen(img, hexc("#FFF4D6"), core * 0.9 * aa(body))
    img = spec(img, body, 420, 330, 150, 110, 0.35)
    img = glass(img, cap1, op=0.32, drop=0.25, rim_w=8)
    img = glass(img, cap2, op=0.32, drop=0.25, rim_w=8)
    return img


def icon_lumen():
    img = lin("#05050A", "#0B0B16", 90)
    img = mesh(img, [(512, 512, 760, "#3A2A8F", 0.35)])
    cx = cy = 512
    d = np.hypot(xx - cx, yy - cy)
    for r, w, col, s in [(350, 14, "#FFB04A", 0.55), (265, 18, "#FFC978", 0.75), (180, 22, "#FFE2B0", 0.95)]:
        ring = np.abs(d - r) - w / 2
        halo = blur(aa(ring), 26)
        img = screen(img, hexc(col), halo * s * 1.4)
        img = screen(img, hexc(col), aa(ring) * s)
    # luminous core
    bloom = blur(aa(circle(cx, cy, 120)), 70)
    img = screen(img, hexc("#FF9A3C"), bloom * 1.2)
    core = circle(cx, cy, 78)
    img = screen(img, hexc("#FFD9A0"), blur(aa(core), 18) * 0.9)
    img = over(img, radial(cx, cy - 20, 90, "#FFFFFF", "#FFE7BE"), aa(core))
    return img


def icon_switch():
    img = lin("#FBF7F0", "#E4DCCF", 90)
    img = mesh(img, [(180, 140, 640, "#FFD9B0", 0.55), (880, 900, 640, "#FFC0A0", 0.45)])
    track = rrect(512, 512, 680, 350, 175)
    img = shadow(img, track, dy=34, blur_r=36, strength=0.30, color=(0.45, 0.25, 0.05))
    amber = lin("#FFC15C", "#FF7F2B", 70)
    img = over(img, amber, aa(track))
    img = glass(img, track, op=0.0, tint=WHITE, rim_w=12, rim=0.8, shade=False, drop=0)
    # inner top sheen on the track
    img = spec(img, track, 400, 400, 300, 90, 0.25)
    knob = circle(512 + 165, 512, 136)
    img = shadow(img, knob, dy=18, blur_r=22, strength=0.38, color=(0.35, 0.15, 0.0))
    img = over(img, lin("#FFFFFF", "#F4EBDD", 90), aa(knob))
    img = glass(img, knob, op=0.0, rim_w=10, rim=0.35, shade=False, drop=0)
    img = spec(img, knob, 640, 440, 60, 40, 0.5)
    return img


def icon_orbit():
    img = lin("#07070D", "#101018", 90)
    img = mesh(img, [(512, 540, 760, "#1D2A6B", 0.35)])
    centers = [(512, 392, "#FFB02E"), (396, 596, "#FF2E88"), (628, 596, "#2EC4FF")]
    acc = img
    for cx, cy, col in centers:
        sd = circle(cx, cy, 250)
        fill = radial(cx, cy, 250, col, col)
        acc = screen(acc, fill, aa(sd) * 0.82)
        acc = screen(acc, hexc(col), blur(aa(sd), 50) * 0.35)
    img = acc
    for cx, cy, _ in centers:
        sd = circle(cx, cy, 250)
        img = glass(img, sd, op=0.0, rim_w=9, rim=0.55, shade=False, drop=0)
    img = spec(img, circle(512, 540, 380), 470, 330, 110, 70, 0.0)
    return img


def icon_haven():
    img = lin("#0B3D5C", "#0F6F86", 80)
    img = mesh(img, [(200, 120, 700, "#3DD6C6", 0.5), (860, 900, 760, "#FF9A4D", 0.7), (120, 900, 560, "#2B6BFF", 0.45)])
    roof = polygon([(512, 218), (812, 500), (212, 500)], radius=40)
    body = rrect(512, 640, 460, 340, 52)
    house = np.minimum(roof, body)
    img = glass(img, house, op=0.19)
    # glowing doorway
    door = rrect(512, 700, 118, 200, 38)
    glow = blur(aa(rrect(512, 700, 118, 200, 38)), 40)
    img = screen(img, hexc("#FFB04A"), glow * 0.9 * aa(house))
    img = over(img, lin("#FFE9B8", "#FFB04A", 90), aa(door))
    img = glass(img, door, op=0.0, rim_w=7, rim=0.5, shade=False, drop=0)
    img = spec(img, house, 420, 340, 180, 110, 0.28)
    return img


ICONS = [("AppIcon", "Prism", icon_prism), ("Lumen", "Lumen", icon_lumen), ("Switch", "Switch", icon_switch),
         ("Orbit", "Orbit", icon_orbit), ("Haven", "Haven", icon_haven)]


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
