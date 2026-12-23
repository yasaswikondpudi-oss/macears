#!/usr/bin/env python3
"""Draws Resources/AppIcon.icns: one caught sample on the recorder's display.

Only needed to change the icon. Needs Pillow.
"""
import pathlib
from PIL import Image, ImageChops, ImageDraw, ImageFilter

INK, CLEAR, GAP = (0x26, 0x33, 0x0F), (0xBF, 0xD1, 0x4C), (0xCB, 0xDC, 0x60)
SMOOTH = 4      # drawn larger, then scaled down


def rounded(size, box, exponent=5.0):
    """The shape of Mac app icons: a superellipse."""
    mask = Image.new("L", (size, size), 0)
    x0, y0, x1, y1 = box
    cx, cy, rx, ry = (x0 + x1) / 2, (y0 + y1) / 2, (x1 - x0) / 2, (y1 - y0) / 2
    draw = ImageDraw.Draw(mask)
    for y in range(int(y0), int(y1)):
        half = rx * (1 - min(1, abs((y + 0.5 - cy) / ry)) ** exponent) ** (1 / exponent)
        draw.line([(cx - half, y), (cx + half, y)], fill=255)
    return mask


def pixels(cells):
    """The display's content, `cells` pixels wide and high: a sound caught in
    inverse pixels, with the moment before it, under the mark of the key."""
    if cells == 26: middle, height, left, start, wave = 14, 7, 4, 9, [6, 5, 6, 5, 4, 5, 3, 4, 3, 2, 3, 2, 1, 2, 1, 1]
    else: middle, height, left, start, wave = 6, 4, 2, 4, [3, 2, 3, 2, 1, 1]
    dark = [[False] * cells for _ in range(cells)]
    for y in range(middle - height, middle + height + 1):
        for x in range(left, cells): dark[y][x] = True
    for x in range(cells):
        reach = wave[x - start] if start <= x < start + len(wave) else 0
        for y in range(middle - reach, middle + reach + 1): dark[y][x] = not dark[y][x]
    if cells == 26:
        for row in range(3):
            for x in range(start - 2 + row, start + 3 - row): dark[middle - height - 4 + row][x] = True
    return dark


def icon(size):
    canvas = size * SMOOTH
    unit = canvas / 1024
    body = [100 * unit, 100 * unit, 924 * unit, 924 * unit]
    shape = rounded(canvas, body)
    image = Image.new("RGBA", (canvas, canvas), (0, 0, 0, 0))

    shadow = Image.new("L", (canvas, canvas), 0)
    shadow.paste(shape, (0, round(12 * unit)))
    shadow = shadow.filter(ImageFilter.GaussianBlur(14 * unit)).point(lambda v: v // 2)
    image.paste((0, 0, 0, 255), (0, 0), shadow)

    bezel = Image.new("RGB", (canvas, canvas))
    draw = ImageDraw.Draw(bezel)
    for y in range(canvas):
        light = 62 - 40 * max(0, min(1, (y - body[1]) / (body[3] - body[1])))
        draw.line([(0, y), (canvas, y)], fill=(round(light), round(light), round(light * 1.04)))
    image.paste(bezel, (0, 0), shape)

    cells = 26 if size > 32 else 13
    inset = (76 if size > 32 else 60) * unit
    side = body[2] - body[0] - 2 * inset
    cell = side / cells
    screen = Image.new("RGB", (canvas, canvas), GAP if size >= 128 else CLEAR)
    draw = ImageDraw.Draw(screen)
    gap = cell * 0.13 if size >= 128 else 0
    origin = body[0] + inset
    for y, line in enumerate(pixels(cells)):
        for x, dark in enumerate(line):
            at = (origin + x * cell, origin + y * cell)
            if dark or gap: draw.rectangle([at[0], at[1], at[0] + cell - gap - 1, at[1] + cell - gap - 1], fill=INK if dark else CLEAR)
    window = rounded(canvas, [origin, origin, origin + side, origin + side], 6.5)
    image.paste(screen, (0, 0), window)

    # Glass: a soft edge of shade along the top of the display.
    shade = ImageChops.subtract(window, ImageChops.offset(window.filter(ImageFilter.GaussianBlur(9 * unit)), 0, round(14 * unit)))
    image.paste((0, 0, 0, 255), (0, 0), shade.point(lambda v: v * 2 // 5))
    return image.resize((size, size), Image.LANCZOS)


if __name__ == "__main__":
    target = pathlib.Path(__file__).resolve().parent.parent / "Resources" / "AppIcon.icns"
    images = [icon(size) for size in (1024, 512, 256, 128, 64, 32)]
    images[0].save(target, append_images=images[1:])
    print(target, target.stat().st_size // 1024, "KB")
