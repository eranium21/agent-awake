#!/usr/bin/env python3
from __future__ import annotations

import math
import shutil
import subprocess
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter


ROOT = Path(__file__).resolve().parents[1]
RESOURCES = ROOT / "Resources"
ICONSET = RESOURCES / "AppIcon.iconset"
ICNS = RESOURCES / "AppIcon.icns"


ICON_SPECS = {
    "icon_16x16.png": 16,
    "icon_16x16@2x.png": 32,
    "icon_32x32.png": 32,
    "icon_32x32@2x.png": 64,
    "icon_128x128.png": 128,
    "icon_128x128@2x.png": 256,
    "icon_256x256.png": 256,
    "icon_256x256@2x.png": 512,
    "icon_512x512.png": 512,
    "icon_512x512@2x.png": 1024,
}


def rounded_rect_mask(size: int, radius: int) -> Image.Image:
    mask = Image.new("L", (size, size), 0)
    draw = ImageDraw.Draw(mask)
    draw.rounded_rectangle((0, 0, size - 1, size - 1), radius=radius, fill=255)
    return mask


def bolt_points(scale: float) -> list[tuple[float, float]]:
    return [
        (286 * scale, 122 * scale),
        (140 * scale, 290 * scale),
        (238 * scale, 290 * scale),
        (214 * scale, 430 * scale),
        (382 * scale, 240 * scale),
        (278 * scale, 240 * scale),
    ]


def draw_icon(size: int) -> Image.Image:
    scale = size / 512
    canvas = Image.new("RGBA", (size, size), (0, 0, 0, 0))

    shadow = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    shadow_draw = ImageDraw.Draw(shadow)
    radius = round(112 * scale)
    inset = round(22 * scale)
    shadow_draw.rounded_rectangle(
        (inset, inset + round(8 * scale), size - inset, size - inset + round(8 * scale)),
        radius=radius,
        fill=(0, 0, 0, 85),
    )
    shadow = shadow.filter(ImageFilter.GaussianBlur(round(16 * scale)))
    canvas.alpha_composite(shadow)

    body = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    body_draw = ImageDraw.Draw(body)
    for y in range(size):
        t = y / max(1, size - 1)
        r = round(18 + 8 * t)
        g = round(28 + 42 * t)
        b = round(39 + 53 * t)
        body_draw.line((0, y, size, y), fill=(r, g, b, 255))

    mask = rounded_rect_mask(size, radius)
    body.putalpha(mask)
    canvas.alpha_composite(body)

    draw = ImageDraw.Draw(canvas)
    pad = round(58 * scale)
    draw.rounded_rectangle(
        (pad, pad, size - pad, size - pad),
        radius=round(84 * scale),
        outline=(255, 255, 255, 44),
        width=max(2, round(5 * scale)),
    )

    # Subtle "agent circuit" tracks.
    track_color = (116, 233, 190, 92)
    track_width = max(2, round(8 * scale))
    draw.line(
        [
            (round(132 * scale), round(150 * scale)),
            (round(204 * scale), round(150 * scale)),
            (round(246 * scale), round(204 * scale)),
        ],
        fill=track_color,
        width=track_width,
        joint="curve",
    )
    draw.line(
        [
            (round(364 * scale), round(360 * scale)),
            (round(302 * scale), round(360 * scale)),
            (round(268 * scale), round(310 * scale)),
        ],
        fill=track_color,
        width=track_width,
        joint="curve",
    )
    for cx, cy in [(132, 150), (364, 360)]:
        draw.ellipse(
            (
                round((cx - 12) * scale),
                round((cy - 12) * scale),
                round((cx + 12) * scale),
                round((cy + 12) * scale),
            ),
            fill=(116, 233, 190, 170),
        )

    bolt_shadow = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    bolt_shadow_draw = ImageDraw.Draw(bolt_shadow)
    bolt_shadow_points = [(x + 10 * scale, y + 12 * scale) for x, y in bolt_points(scale)]
    bolt_shadow_draw.polygon(bolt_shadow_points, fill=(0, 0, 0, 105))
    bolt_shadow = bolt_shadow.filter(ImageFilter.GaussianBlur(max(1, round(8 * scale))))
    canvas.alpha_composite(bolt_shadow)
    draw.polygon(bolt_points(scale), fill=(255, 232, 112, 255))

    active_dot_radius = 35 * scale
    active_dot_center = (385 * scale, 132 * scale)
    draw.ellipse(
        (
            active_dot_center[0] - active_dot_radius,
            active_dot_center[1] - active_dot_radius,
            active_dot_center[0] + active_dot_radius,
            active_dot_center[1] + active_dot_radius,
        ),
        fill=(44, 220, 140, 255),
    )
    draw.ellipse(
        (
            active_dot_center[0] - active_dot_radius * 0.48,
            active_dot_center[1] - active_dot_radius * 0.48,
            active_dot_center[0] + active_dot_radius * 0.48,
            active_dot_center[1] + active_dot_radius * 0.48,
        ),
        fill=(237, 255, 246, 255),
    )

    highlight = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    highlight_draw = ImageDraw.Draw(highlight)
    highlight_draw.arc(
        (round(82 * scale), round(72 * scale), round(430 * scale), round(410 * scale)),
        205,
        300,
        fill=(255, 255, 255, 58),
        width=max(2, round(7 * scale)),
    )
    canvas.alpha_composite(highlight)

    return canvas


def main() -> None:
    RESOURCES.mkdir(parents=True, exist_ok=True)
    if ICONSET.exists():
        shutil.rmtree(ICONSET)
    ICONSET.mkdir()

    for name, size in ICON_SPECS.items():
        draw_icon(size).save(ICONSET / name)

    subprocess.run(["/usr/bin/iconutil", "-c", "icns", str(ICONSET), "-o", str(ICNS)], check=True)
    print(ICNS)


if __name__ == "__main__":
    main()
