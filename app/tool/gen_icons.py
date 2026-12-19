#!/usr/bin/env python3
"""Generates the Android and iOS launcher icons, the Android notification icon and the
splash images from assets/icon-1024.png (the brand icon: rounded square, transparent
corners).

    cd app && python3 tool/gen_icons.py

Needs Pillow and numpy. Re-run it whenever assets/icon-1024.png changes and commit the
results (android/app/src/main/res, ios/Runner/Assets.xcassets).
"""

import json
import os

import numpy as np
from PIL import Image

HERE = os.path.dirname(os.path.abspath(__file__))
APP = os.path.dirname(HERE)
SRC = os.path.join(APP, "assets", "icon-1024.png")
RES = os.path.join(APP, "android", "app", "src", "main", "res")
IOS = os.path.join(APP, "ios", "Runner", "Assets.xcassets")

DENSITIES = {"mdpi": 1.0, "hdpi": 1.5, "xhdpi": 2.0, "xxhdpi": 3.0, "xxxhdpi": 4.0}

# The source icon: 1024 px, a ~12 px light border, corner radius ~240 px.
SIZE = 1024
INSET = 22  # inside the border
RADIUS = 216


def load():
    return np.asarray(Image.open(SRC).convert("RGBA")).astype(np.float32)


def full_bleed(src, size):
    """A square of `size` px (in source pixels, centered on the icon) with no transparent
    corners and no border: every pixel outside the icon's inner rounded rectangle takes
    the colour of the nearest pixel inside it. The background is a smooth gradient, so
    the extension is invisible; the logo is untouched."""
    half = size / 2.0
    ys, xs = np.mgrid[0:size, 0:size].astype(np.float32)
    # Source coordinates of each output pixel.
    sx = xs - half + SIZE / 2.0
    sy = ys - half + SIZE / 2.0
    lo, hi = INSET + RADIUS, SIZE - 1 - INSET - RADIUS
    # Nearest point of the inner rounded rectangle: clamp to the core rectangle, then
    # pull back onto the corner circle.
    cx = np.clip(sx, lo, hi)
    cy = np.clip(sy, lo, hi)
    dx, dy = sx - cx, sy - cy
    d = np.hypot(dx, dy)
    scale = np.where(d > RADIUS, RADIUS / np.maximum(d, 1e-6), 1.0)
    px = np.clip(np.rint(cx + dx * scale), 0, SIZE - 1).astype(int)
    py = np.clip(np.rint(cy + dy * scale), 0, SIZE - 1).astype(int)
    out = src[py, px].copy()
    out[..., 3] = 255
    return out


def silhouette(src):
    """White logo (ring + two bars) on transparent: the monochrome launcher layer and
    the notification icon. The logo is much brighter than its dark background."""
    peak = src[..., :3].max(axis=2)
    alpha = np.clip((peak - 80.0) / (150.0 - 80.0), 0.0, 1.0) * (src[..., 3] / 255.0)
    out = np.zeros_like(src)
    out[..., :3] = 255
    out[..., 3] = alpha * 255
    return out


def circle_mask(img, diameter):
    size = img.shape[0]
    ys, xs = np.mgrid[0:size, 0:size].astype(np.float32)
    d = np.hypot(xs - (size - 1) / 2.0, ys - (size - 1) / 2.0)
    a = np.clip(diameter / 2.0 - d + 0.5, 0.0, 1.0)
    out = img.copy()
    out[..., 3] = out[..., 3] * a
    return out


def pad(img, size):
    """Centers `img` on a transparent square of `size` px (cropping it if larger)."""
    n = img.shape[0]
    if size <= n:
        o = (n - size) // 2
        return img[o : o + size, o : o + size].copy()
    out = np.zeros((size, size, 4), np.float32)
    o = (size - n) // 2
    out[o : o + n, o : o + n] = img
    return out


def save(arr, path, px, mode="RGBA"):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    im = Image.fromarray(np.clip(np.rint(arr), 0, 255).astype(np.uint8), "RGBA")
    im = im.resize((px, px), Image.LANCZOS)
    if mode == "RGB":
        im = im.convert("RGB")
    im.save(path, optimize=True)


def main():
    src = load()
    ring = 640  # the logo's outer diameter in source px (ring ~197..827)

    # Android adaptive icon: 108 dp layers, the logo inside the 66 dp safe circle
    # (ring = 58 dp), background extended from the icon's own gradient.
    fg_src = full_bleed(src, int(round(ring * 108 / 58)))
    mono_src = pad(silhouette(src), int(round(ring * 108 / 58)))
    for name, k in DENSITIES.items():
        d = os.path.join(RES, f"mipmap-{name}")
        save(src, os.path.join(d, "ic_launcher.png"), round(48 * k))  # legacy (API < 26)
        save(fg_src, os.path.join(d, "ic_launcher_foreground.png"), round(108 * k))
        save(mono_src, os.path.join(d, "ic_launcher_monochrome.png"), round(108 * k))

    # Notification small icon: 24 dp, white on transparent, logo in the 20 dp live area.
    stat = pad(silhouette(src), int(round(ring * 24 / 21)))
    for name, k in DENSITIES.items():
        save(stat, os.path.join(RES, f"drawable-{name}", "ic_stat_solotube.png"), round(24 * k))

    # Splash, Android 12+: 288 dp canvas, the icon as a disc inside the 192 dp circle.
    disc = circle_mask(full_bleed(src, 780), 780)
    splash = pad(disc, int(round(780 * 288 / 192)))
    for name, k in DENSITIES.items():
        save(splash, os.path.join(RES, f"drawable-{name}", "splash_icon.png"), round(288 * k))
    # Splash, Android < 12: the icon itself, 112 dp, centered on the brand background.
    for name, k in DENSITIES.items():
        save(src, os.path.join(RES, f"drawable-{name}", "launch_logo.png"), round(112 * k))

    # iOS app icons: opaque and full bleed (iOS applies its own mask).
    ios_src = full_bleed(src, int(round(ring / 0.62)))
    icon_set = os.path.join(IOS, "AppIcon.appiconset")
    with open(os.path.join(icon_set, "Contents.json")) as f:
        contents = json.load(f)
    for img in contents["images"]:
        if "filename" not in img:
            continue
        pt = float(img["size"].split("x")[0])
        scale = int(img["scale"].rstrip("x"))
        save(ios_src, os.path.join(icon_set, img["filename"]), int(round(pt * scale)), mode="RGB")
    # iOS launch screen logo: 120 pt.
    launch = os.path.join(IOS, "LaunchImage.imageset")
    for suffix, scale in (("", 1), ("@2x", 2), ("@3x", 3)):
        save(src, os.path.join(launch, f"LaunchImage{suffix}.png"), 120 * scale)


if __name__ == "__main__":
    main()
