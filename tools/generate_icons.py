#!/usr/bin/env python3
"""Draws the five Switchboard app icons and writes them into the asset catalog.

    python3 tools/generate_icons.py

Requires numpy and Pillow. Icons are 1024x1024, opaque, with no rounded corners (iOS masks them).
"""
import json, os
import numpy as np
from PIL import Image

N = 1024
ROOT = os.path.join(os.path.dirname(__file__), "..", "Switchboard", "Assets.xcassets")
yy, xx = np.mgrid[0:N, 0:N].astype(np.float32)


def hexc(h):
    h = h.lstrip("#")
    return np.array([int(h[i:i + 2], 16) / 255 for i in (0, 2, 4)], dtype=np.float32)


def aa(d):
    """Signed distance (px, negative inside) -> 0..1 coverage."""
    return np.clip(0.5 - d, 0, 1)


def circle(cx, cy, r):
    return np.hypot(xx - cx, yy - cy) - r


def rrect(cx, cy, w, h, r):
    qx = np.abs(xx - cx) - (w / 2 - r)
    qy = np.abs(yy - cy) - (h / 2 - r)
    return np.hypot(np.maximum(qx, 0), np.maximum(qy, 0)) + np.minimum(np.maximum(qx, qy), 0) - r


def lin(c0, c1, angle_deg=90):
    a = np.deg2rad(angle_deg)
    t = ((xx - N / 2) * np.cos(a) + (yy - N / 2) * np.sin(a)) / N + 0.5
    t = np.clip(t, 0, 1)[..., None]
    return hexc(c0) * (1 - t) + hexc(c1) * t


def radial(cx, cy, r, inner, outer, power=1.0):
    t = np.clip(np.hypot(xx - cx, yy - cy) / r, 0, 1) ** power
    t = t[..., None]
    return hexc(inner) * (1 - t) + hexc(outer) * t


def over(base, color, alpha):
    a = alpha[..., None] if alpha.ndim == 2 else alpha
    col = color if color.ndim == 3 else np.broadcast_to(color, base.shape)
    return base * (1 - a) + col * a


def glow(base, cx, cy, r, color, strength):
    t = np.clip(1 - np.hypot(xx - cx, yy - cy) / r, 0, 1) ** 2 * strength
    return over(base, hexc(color), t)


def gloss(img):
    """Soft specular sheen across the top, for the glass look."""
    t = np.clip(1 - yy / (N * 0.55), 0, 1) ** 1.6 * 0.20
    img = over(img, np.array([1, 1, 1], dtype=np.float32), t)
    edge = np.clip(1 - np.minimum(np.minimum(xx, N - xx), np.minimum(yy, N - yy)) / 6, 0, 1) * 0.08
    return over(img, np.array([1, 1, 1], dtype=np.float32), edge)


def shadow(base, mask_sd, dy=22, blur=26, strength=0.45):
    from PIL import ImageFilter
    m = Image.fromarray((aa(np.roll(mask_sd, dy, axis=0)) * 255).astype(np.uint8)).filter(ImageFilter.GaussianBlur(blur))
    return over(base, np.zeros(3, dtype=np.float32), np.asarray(m, dtype=np.float32) / 255 * strength)


def bulb_sd():
    head = circle(512, 450, 235)
    neck = rrect(512, 640, 250, 150, 60)
    base1 = rrect(512, 735, 210, 54, 27)
    base2 = rrect(512, 805, 130, 54, 27)
    return np.minimum.reduce([head, neck, base1, base2]), head, neck, base1, base2


def icon_ember():
    img = lin("#1A0E06", "#3B1C08", 90)
    img = glow(img, 512, 450, 720, "#FF8A2A", 0.85)
    sd, head, neck, b1, b2 = bulb_sd()
    img = shadow(img, sd)
    body = radial(512, 380, 330, "#FFF6DC", "#FFB547", 1.0)
    img = over(img, body, aa(np.minimum(head, neck)))
    img = over(img, hexc("#FFE3A8") * 0.85 + 0.15, aa(b1))
    img = over(img, hexc("#FFD38A"), aa(b2))
    img = over(img, np.array([1, 1, 1], dtype=np.float32), aa(circle(430, 360, 70)) * 0.35)
    return gloss(img)


def icon_aurora():
    img = lin("#1B1464", "#00B7D8", 60)
    img = glow(img, 220, 200, 700, "#B07CFF", 0.8)
    img = glow(img, 900, 900, 600, "#00E1C6", 0.5)
    sd, head, neck, b1, b2 = bulb_sd()
    ring = np.maximum(np.minimum(head, neck), -np.minimum(circle(512, 450, 235 - 44), rrect(512, 640, 250 - 88, 150, 30)))
    img = shadow(img, ring, strength=0.3)
    img = over(img, np.array([1, 1, 1], dtype=np.float32), aa(ring))
    img = over(img, np.array([1, 1, 1], dtype=np.float32), aa(b1) * 0.95)
    img = over(img, np.array([1, 1, 1], dtype=np.float32), aa(b2) * 0.95)
    img = over(img, np.array([1, 1, 1], dtype=np.float32), aa(circle(512, 450, 190)) * 0.10)
    return gloss(img)


def icon_toggle():
    img = lin("#FFC25C", "#FF7A2A", 70)
    img = glow(img, 200, 120, 700, "#FFF1C9", 0.7)
    track = rrect(512, 512, 640, 330, 165)
    img = shadow(img, track, dy=26, blur=30, strength=0.35)
    img = over(img, hexc("#FFFFFF"), aa(track) * 0.28)
    inner = rrect(512, 512, 640 - 10, 330 - 10, 160)
    img = over(img, lin("#FFFFFF", "#FFE9C4", 90), aa(inner) * 0.22)
    knob = circle(512 + 155, 512, 132)
    img = shadow(img, knob, dy=14, blur=18, strength=0.4)
    img = over(img, lin("#FFFFFF", "#FFF0D6", 90), aa(knob))
    return gloss(img)


def icon_dial():
    img = lin("#06122B", "#0C3A5E", 80)
    img = glow(img, 512, 512, 700, "#17B4D8", 0.55)
    r_out, r_in = 330, 262
    d = np.hypot(xx - 512, yy - 512)
    ring_sd = np.maximum(d - r_out, r_in - d)
    img = over(img, np.array([1, 1, 1], dtype=np.float32), aa(ring_sd) * 0.14)
    ang = (np.degrees(np.arctan2(yy - 512, xx - 512)) + 135) % 360  # 0 at lower-left, clockwise
    sweep = 270 * 0.72
    arc_mask = (ang <= sweep) & (ang <= 270)
    arc = aa(ring_sd) * arc_mask
    ca, cb = hexc("#5AF0FF"), hexc("#2B8CFF")
    t = np.clip(ang / 270, 0, 1)[..., None]
    img = over(img, ca * (1 - t) + cb * t, arc)
    for a in (0, sweep):  # round caps
        rad = np.deg2rad(a - 135)
        cx, cy = 512 + (r_out + r_in) / 2 * np.cos(rad), 512 + (r_out + r_in) / 2 * np.sin(rad)
        col = ca if a == 0 else ca * (1 - sweep / 270) + cb * (sweep / 270)
        img = over(img, col, aa(circle(cx, cy, (r_out - r_in) / 2)))
    core = circle(512, 512, 120)
    img = shadow(img, core, dy=10, blur=16, strength=0.35)
    img = over(img, radial(512, 480, 130, "#FFFFFF", "#BFE9FF"), aa(core))
    return gloss(img)


def icon_spectrum():
    img = lin("#0B0A12", "#1B1830", 90)
    r = 340
    d = np.hypot(xx - 512, yy - 512)
    ang = (np.arctan2(yy - 512, xx - 512) / (2 * np.pi)) % 1.0
    import colorsys
    lut = np.array([colorsys.hsv_to_rgb(h, 1, 1) for h in np.linspace(0, 1, 721)], dtype=np.float32)
    wheel = lut[(ang * 720).astype(int)]
    sat = np.clip(d / r, 0, 1) ** 1.15
    wheel = np.ones_like(wheel) * (1 - sat[..., None]) + wheel * sat[..., None]
    disc = circle(512, 512, r)
    img = glow(img, 512, 512, 620, "#8B6CFF", 0.45)
    img = shadow(img, disc, dy=24, blur=30, strength=0.5)
    img = over(img, wheel, aa(disc))
    ring = np.maximum(disc, -circle(512, 512, r - 12))
    img = over(img, np.array([1, 1, 1], dtype=np.float32), aa(ring) * 0.55)
    return gloss(img)


ICONS = [("AppIcon", "Ember", icon_ember), ("Aurora", "Aurora", icon_aurora),
         ("Toggle", "Toggle", icon_toggle), ("Dial", "Dial", icon_dial), ("Spectrum", "Spectrum", icon_spectrum)]


def write_json(path, obj):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        json.dump(obj, f, indent=2)


def main():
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
        # In-app preview (alternate icon sets cannot be loaded with UIImage(named:)).
        pd = os.path.join(ROOT, f"Preview{title}.imageset")
        os.makedirs(pd, exist_ok=True)
        im.resize((256, 256), Image.LANCZOS).save(os.path.join(pd, "preview.png"))
        write_json(os.path.join(pd, "Contents.json"), {
            "images": [{"filename": "preview.png", "idiom": "universal"}],
            "info": {"author": "xcode", "version": 1}})
        print("wrote", set_name)


if __name__ == "__main__":
    main()
