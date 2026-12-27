#!/usr/bin/env python3
"""Erzeugt die PWA-Icons für das HA-Backup-Server-Dashboard (ohne externe Assets)."""
from __future__ import annotations

from pathlib import Path

from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "app" / "frontend" / "public" / "icons"
TEAL = (15, 118, 110, 255)
TEAL_DARK = (11, 94, 88, 255)
WHITE = (255, 255, 255, 255)
AMBER = (250, 204, 21, 255)

SHIELD = [
    (256, 86),
    (398, 136),
    (398, 266),
    (366, 348),
    (256, 430),
    (146, 348),
    (114, 266),
    (114, 136),
]
CHECK = [(186, 260), (236, 310), (330, 204)]


def render(size: int, *, maskable: bool = False) -> Image.Image:
    scale = 4
    big = size * scale
    img = Image.new("RGBA", (big, big), (0, 0, 0, 0))
    draw = ImageDraw.Draw(img)
    radius = 0 if maskable else int(big * 0.22)
    if radius:
        draw.rounded_rectangle([0, 0, big - 1, big - 1], radius=radius, fill=TEAL)
    else:
        draw.rectangle([0, 0, big, big], fill=TEAL)
    # dezenter dunkler Kreis im Hintergrund
    draw.ellipse([int(big * -0.25), int(big * 0.55), int(big * 0.55), int(big * 1.35)], fill=TEAL_DARK)

    factor = (0.68 if maskable else 0.78) * big / 512
    offset = (big - 512 * factor) / 2

    def p(point: tuple[int, int]) -> tuple[int, int]:
        return (int(offset + point[0] * factor), int(offset + point[1] * factor))

    draw.polygon([p(pt) for pt in SHIELD], fill=WHITE)
    width = max(2, int(34 * factor))
    draw.line([p(pt) for pt in CHECK], fill=TEAL_DARK, width=width, joint="curve")
    # runde Enden der Check-Linie
    r = width // 2
    for pt in (CHECK[0], CHECK[-1]):
        x, y = p(pt)
        draw.ellipse([x - r, y - r, x + r, y + r], fill=TEAL_DARK)
    # kleiner Amber-Punkt oben rechts im Schild als Backup-Akzent
    dot = (int(offset + 334 * factor), int(offset + 152 * factor))
    rd = max(2, int(20 * factor))
    draw.ellipse([dot[0] - rd, dot[1] - rd, dot[0] + rd, dot[1] + rd], fill=AMBER)

    return img.resize((size, size), Image.LANCZOS)


def main() -> None:
    OUT.mkdir(parents=True, exist_ok=True)
    jobs = {
        "icon-192.png": render(192),
        "icon-512.png": render(512),
        "icon-maskable-512.png": render(512, maskable=True),
        "apple-touch-icon-180.png": render(180),
        "favicon-32.png": render(32),
    }
    for name, image in jobs.items():
        image.save(OUT / name, optimize=True)
        print(f"geschrieben: {OUT / name} ({image.size[0]}x{image.size[1]})")


if __name__ == "__main__":
    main()
