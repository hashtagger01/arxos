#!/usr/bin/env python3
"""Generate 6 unique ArxOS desktop wallpapers (1920x1080)."""

import os
import math
import random
import numpy as np
from PIL import Image, ImageDraw, ImageFilter

output_dir = os.path.join(
    os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
    "assets",
    "wallpapers",
)
os.makedirs(output_dir, exist_ok=True)
W, H = 1920, 1080


def create_midnight():
    """Deep dark blue geometric hexagonal grid."""
    img = Image.new("RGBA", (W, H), (8, 12, 24, 255))
    draw = ImageDraw.Draw(img)
    hex_size = 48
    h_dist = hex_size * math.sqrt(3)
    v_dist = hex_size * 1.5
    for r in range(-2, int(H / v_dist) + 3):
        for c in range(-2, int(W / h_dist) + 3):
            cx = c * h_dist + (r % 2) * (h_dist / 2)
            cy = r * v_dist
            points = [
                (cx + hex_size * math.sin(math.radians(a)),
                 cy + hex_size * math.cos(math.radians(a)))
                for a in range(0, 360, 60)
            ]
            draw.polygon(points, outline=(24, 38, 70, 45), width=1)
    overlay = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    d = ImageDraw.Draw(overlay)
    d.polygon([(0, H), (W * 0.4, H * 0.3), (W, H)], fill=(15, 25, 55, 120))
    d.polygon([(W * 0.2, 0), (W * 0.85, 0), (W * 0.5, H * 0.6)], fill=(20, 35, 75, 80))
    d.polygon([(W * 0.6, H * 0.4), (W, H * 0.1), (W, H)], fill=(30, 50, 100, 90))
    img = Image.alpha_composite(img, overlay)
    img.convert("RGB").save(os.path.join(output_dir, "arxos-midnight.png"), quality=95)
    print("  [1/6] arxos-midnight.png")


def create_aurora():
    """Northern lights aurora borealis."""
    img = Image.new("RGB", (W, H), (5, 8, 18))
    draw = ImageDraw.Draw(img)
    random.seed(123)
    for _ in range(400):
        x, y = random.randint(0, W), random.randint(0, int(H * 0.8))
        b = random.randint(120, 255)
        r = random.choice([1, 1, 1, 2])
        draw.ellipse([x, y, x + r, y + r], fill=(b, b, b))
    aurora = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    a_draw = ImageDraw.Draw(aurora)
    for i in range(12):
        y_base = H * 0.35 + i * 15
        pts = []
        for x in range(0, W + 40, 20):
            y = y_base + math.sin(x * 0.003 + i * 0.4) * 110 + math.sin(x * 0.007) * 45
            pts.append((x, y))
        pts.extend([(W, H), (0, H)])
        col = (0, 230 - i * 10, 160 + i * 6, 25) if i % 2 == 0 else (120 + i * 8, 30, 200, 22)
        a_draw.polygon(pts, fill=col)
    aurora = aurora.filter(ImageFilter.GaussianBlur(35))
    final = Image.alpha_composite(img.convert("RGBA"), aurora)
    final.convert("RGB").save(os.path.join(output_dir, "arxos-aurora.png"), quality=95)
    print("  [2/6] arxos-aurora.png")


def create_circuit():
    """Cyberpunk circuit board traces with teal glow."""
    img = Image.new("RGBA", (W, H), (10, 14, 20, 255))
    draw = ImageDraw.Draw(img)
    random.seed(42)
    for _ in range(70):
        x = random.randint(50, W - 50)
        y = random.randint(50, H - 50)
        col = random.choice([(0, 220, 210, 160), (0, 180, 255, 140), (20, 90, 140, 100)])
        w = random.choice([1, 2, 3])
        draw.ellipse([x - 4, y - 4, x + 4, y + 4], fill=col)
        pts = [(x, y)]
        cx, cy = x, y
        for _ in range(random.randint(2, 6)):
            d = random.choice([(1, 0), (0, 1), (-1, 0), (0, -1), (1, 1), (-1, -1)])
            dist = random.choice([40, 70, 110])
            cx = max(10, min(W - 10, cx + d[0] * dist))
            cy = max(10, min(H - 10, cy + d[1] * dist))
            pts.append((cx, cy))
            if random.random() < 0.4:
                draw.ellipse([cx - 3, cy - 3, cx + 3, cy + 3], fill=col)
        draw.line(pts, fill=col, width=w)
    img.convert("RGB").save(os.path.join(output_dir, "arxos-circuit.png"), quality=95)
    print("  [3/6] arxos-circuit.png")


def create_mountain():
    """Minimalist dark mountain landscape with stars."""
    img = Image.new("RGB", (W, H), (14, 18, 32))
    draw = ImageDraw.Draw(img)
    random.seed(77)
    for _ in range(300):
        draw.point((random.randint(0, W), random.randint(0, int(H * 0.65))),
                    fill=(200, 215, 255))
    draw.polygon(
        [(0, H * 0.7), (W * 0.3, H * 0.38), (W * 0.6, H * 0.72),
         (W, H * 0.5), (W, H), (0, H)],
        fill=(28, 25, 48))
    draw.polygon(
        [(0, H * 0.8), (W * 0.18, H * 0.5), (W * 0.45, H * 0.78),
         (W * 0.75, H * 0.44), (W, H * 0.65), (W, H), (0, H)],
        fill=(20, 30, 55))
    draw.polygon(
        [(0, H * 0.88), (W * 0.35, H * 0.62), (W * 0.65, H * 0.85),
         (W * 0.9, H * 0.7), (W, H * 0.82), (W, H), (0, H)],
        fill=(12, 18, 35))
    img.save(os.path.join(output_dir, "arxos-mountain.png"), quality=95)
    print("  [4/6] arxos-mountain.png")


def create_gradient():
    """Clean navy-to-teal gradient with subtle noise."""
    c1 = np.array([10, 18, 38], dtype=float)
    c2 = np.array([6, 42, 54], dtype=float)
    y_f = np.linspace(0, 1, H)[:, None, None]
    x_f = np.linspace(0, 1, W)[None, :, None]
    w = y_f * 0.6 + x_f * 0.4
    arr = (c1 * (1 - w) + c2 * w).astype(np.float32)
    noise = np.random.default_rng(99).normal(0, 2.5, (H, W, 3))
    arr = np.clip(arr + noise, 0, 255).astype(np.uint8)
    Image.fromarray(arr).save(os.path.join(output_dir, "arxos-gradient.png"), quality=95)
    print("  [5/6] arxos-gradient.png")


def create_nebula():
    """Deep space nebula in purple/blue/magenta."""
    random.seed(55)
    arr = np.zeros((H, W, 3), dtype=np.float32)
    arr[:] = [8, 6, 16]
    for _ in range(8):
        cx = random.randint(int(W * 0.2), int(W * 0.8))
        cy = random.randint(int(H * 0.2), int(H * 0.8))
        sx = random.randint(250, 500)
        sy = random.randint(180, 350)
        y, x = np.ogrid[:H, :W]
        g = np.exp(-(((x - cx) ** 2) / (2 * sx ** 2) + ((y - cy) ** 2) / (2 * sy ** 2)))
        tint = random.choice([[90, 25, 110], [30, 45, 120], [130, 20, 80], [20, 80, 110]])
        for ch in range(3):
            arr[:, :, ch] += g * tint[ch]
    arr = np.clip(arr, 0, 255).astype(np.uint8)
    img = Image.fromarray(arr)
    draw = ImageDraw.Draw(img)
    for _ in range(500):
        draw.point(
            (random.randint(0, W), random.randint(0, H)),
            fill=(random.randint(180, 255), random.randint(180, 255), 255))
    img.save(os.path.join(output_dir, "arxos-nebula.png"), quality=95)
    print("  [6/6] arxos-nebula.png")


if __name__ == "__main__":
    print("Generating ArxOS wallpapers (1920x1080)...")
    create_midnight()
    create_aurora()
    create_circuit()
    create_mountain()
    create_gradient()
    create_nebula()
    print(f"Done! {len(os.listdir(output_dir))} wallpapers saved to {output_dir}")
