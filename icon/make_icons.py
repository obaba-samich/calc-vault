"""Draws the app icon (a small keypad under a display) in light, dark and tinted versions."""
from pathlib import Path
from PIL import Image, ImageDraw

OUT = Path(__file__).parent.parent / "Sources/Assets.xcassets/AppIcon.appiconset"
SCALE = 4
VARIANTS = {  # background, display, digits, functions, operators
    "light": ("#1c1c1e", "#d9e2d0", "#505054", "#a5a5a8", "#ff9f0a"),
    "dark": ("#000000", "#aab5a0", "#333336", "#8a8a8d", "#e88f05"),
    "tinted": ("#000000", "#e6e6e6", "#5a5a5a", "#9a9a9a", "#ffffff"),
}

for name, (back, display, digit, function, operator) in VARIANTS.items():
    image = Image.new("RGB", (1024 * SCALE,) * 2, back)
    draw = ImageDraw.Draw(image)

    def box(x, y, w, h, r, color):
        draw.rounded_rectangle([v * SCALE for v in (x, y, x + w, y + h)], r * SCALE, fill=color)

    left, size, gap = 172, 146, 32
    box(left, 150, size * 4 + gap * 3, 156, 40, display)
    for row in range(3):
        for col in range(4):
            color = operator if col == 3 else function if row == 0 else digit
            box(left + col * (size + gap), 352 + row * (size + gap), size, size, size / 2, color)
    image.resize((1024, 1024), Image.LANCZOS).save(OUT / f"icon-{name}.png")
