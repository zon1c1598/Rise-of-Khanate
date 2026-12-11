"""Slice the original art sheets and paint the reusable brass UI frames."""
from pathlib import Path
import random

import numpy as np
from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parents[2]
SHEETS = ROOT / "art_source/stage02"
ART = ROOT / "assets/stage02"


def split(sheet, columns, rows):
    image = Image.open(SHEETS / f"{sheet}.png").convert("RGBA")
    for y in range(rows):
        for x in range(columns):
            yield image.crop((x * image.width // columns, y * image.height // rows,
                              (x + 1) * image.width // columns, (y + 1) * image.height // rows))


def save_sprite(image, path, size, pale_matte=False):
    rgba = np.array(image)
    if pale_matte:
        color = rgba[:, :, :3].astype("int16")
        chroma = color.max(axis=2) - color.min(axis=2)
        light = color.max(axis=2)
        rgba[:, :, 3] = np.clip(np.maximum((chroma - 14) * 13, (191 - light) * 10), 0, 255)
    else:
        rgba[:, :, 3][rgba[:, :, 3] < 14] = 0
    image = Image.fromarray(rgba, "RGBA")
    image = image.crop(image.getbbox())
    image.thumbnail(size, Image.Resampling.LANCZOS)
    canvas = Image.new("RGBA", (image.width + 8, image.height + 8))
    canvas.paste(image, (4, 4))
    canvas.save(path, optimize=True)


def panel_frame(path, style):
    side = 192
    rng = random.Random(79)
    image = Image.new("RGBA", (side, side))
    palette = {
        "panel": ((19, 28, 27), (7, 14, 14), (207, 160, 82)),
        "button": ((43, 42, 30), (18, 24, 23), (146, 110, 62)),
        "hover": ((76, 63, 39), (36, 36, 26), (245, 198, 105)),
        "pressed": ((37, 77, 78), (17, 38, 41), (224, 177, 94)),
    }
    top, bottom, metal = palette[style]
    pixels = image.load()
    for y in range(side):
        for x in range(side):
            if min(x, side-1-x) + min(y, side-1-y) < 22 or min(x, y, side-1-x, side-1-y) < 3:
                continue
            ratio = y / (side - 1)
            grain = rng.gauss(0, 1.55) + (x % 9 == 1) * 0.7
            color = tuple(int(max(0, a * (1 - ratio) + b * ratio + grain)) for a, b in zip(top, bottom))
            pixels[x, y] = (*color, 253)
    draw = ImageDraw.Draw(image)

    def octagon(inset, cut, fill, width):
        end = side - 1 - inset
        points = [(inset + cut, inset), (end-cut, inset), (end, inset+cut), (end, end-cut),
                  (end-cut, end), (inset+cut, end), (inset, end-cut), (inset, inset+cut)]
        draw.line(points + points[:1], fill=fill, width=width, joint="curve")

    octagon(3, 19, "#080a09", 5)
    octagon(5, 17, metal, 2)
    octagon(8, 14, "#45341f", 2)
    octagon(11, 13, tuple(int(channel * 0.73) for channel in metal), 1)
    for x, y, sx, sy in [(6, 6, 1, 1), (185, 6, -1, 1), (6, 185, 1, -1), (185, 185, -1, -1)]:
        for points in (
            [(3, 28), (6, 20), (13, 19), (17, 13), (20, 6), (28, 3)],
            [(10, 24), (15, 15), (24, 10)], [(20, 18), (24, 17), (20, 23)],
        ):
            line = [(x+sx*dx, y+sy*dy) for dx, dy in points]
            draw.line(line, fill=metal, width=1)
        center = (x+sx*14, y+sy*14)
        cx, cy = center
        draw.polygon([(cx, cy-3), (cx+3, cy), (cx, cy+3), (cx-3, cy)], fill=metal)
    if style != "panel":
        image = image.resize((96, 56), Image.Resampling.LANCZOS)
    image.save(path, optimize=True)


def main():
    for folder in ("map", "castles", "portraits", "ui"):
        (ART / folder).mkdir(parents=True, exist_ok=True)
    castles = ("capital", "fortress", "outpost", "mountain")
    for name, image in zip(castles, split("fortresses", 2, 2), strict=True):
        save_sprite(image, ART / "castles" / f"{name}.png", (616, 616))
    for name, image in zip(castles, split("portraits", 2, 2), strict=True):
        width, height = image.size
        image = image.crop((0, round(height * 0.22), width, round(height * 0.76)))
        image.convert("RGB").save(ART / "portraits" / f"{name}.webp", quality=88)
    nature = ("granite", "hills", "ridge", "pinewood", "grove", "tree", "brush", "pines", "bridge")
    for name, image in zip(nature, split("nature", 3, 3), strict=True):
        save_sprite(image, ART / "map" / f"{name}.png", (500, 320))
    icons = ("gold", "grain", "force", "horse", "crest", "banner")
    for name, image in zip(icons, split("emblems", 3, 2), strict=True):
        size = (240, 340) if name == "banner" else (152, 152)
        save_sprite(image, ART / "ui" / f"{name}.png", size, pale_matte=True)
    image = Image.open(SHEETS / "steppe.png").convert("RGB")
    image.resize((1024, 1024), Image.Resampling.LANCZOS).save(ART / "map/steppe.webp", quality=92)
    for style in ("panel", "button", "hover", "pressed"):
        panel_frame(ART / "ui" / f"{style}.png", style)


if __name__ == "__main__":
    main()
