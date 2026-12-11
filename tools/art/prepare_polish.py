"""Prepare editable polish artwork from the isolated source sheets."""
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw, ImageFilter

from prepare_stage02 import save_sprite

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "art_source/polish"
ART = ROOT / "assets/polish"
FORTS = ("aksu", "ekibastuz", "atameken", "watch", "granary", "palisade")
NATURE = ("crags", "shelf", "shoulder", "dark_pines", "birch_larch",
          "sunlit_grove", "reeds", "scree", "fields")
BIOMES = ("olive", "dry", "granite", "meadow")


def split(sheet, columns, rows):
    art = Image.open(SOURCE / f"{sheet}.png").convert("RGBA")
    for y in range(rows):
        for x in range(columns):
            yield art.crop((x * art.width // columns, y * art.height // rows,
                           (x + 1) * art.width // columns, (y + 1) * art.height // rows))


def clean_matte(image):
    """Remove the translucent background field while retaining the painted soft edge."""
    color = np.array(image)
    alpha = color[:, :, 3].astype("float32")
    border = np.concatenate((alpha[0], alpha[-1], alpha[:, 0], alpha[:, -1]))
    matte = min(105, max(17, float(np.percentile(border, 56)) + 11))
    color[:, :, 3] = np.clip((alpha - matte) * (255 / (247 - matte)), 0, 255).astype("uint8")
    return Image.fromarray(color)


def brass_frame(name, top, bottom, brass, size, character):
    """Paint a scalable beveled rim, leaving the ornament in the frame gutter."""
    width, height = size
    img = Image.new("RGBA", size)
    draw = ImageDraw.Draw(img)
    count = max(1, height - 1)
    corner = character
    for y in range(height):
        mix = y / count
        rgb = tuple(round(a * (1 - mix) + b * mix) for a, b in zip(top, bottom))
        cut = max(0, corner - min(y, height - 1 - y))
        draw.line((cut, y, width - 1 - cut, y), fill=(*rgb, 251), width=1)

    def trace(inset, cut, color, line=1):
        left, right, upper, lower = inset, width - inset - 1, inset, height - inset - 1
        coords = [(left + cut, upper), (right - cut, upper), (right, upper + cut),
                  (right, lower - cut), (right - cut, lower), (left + cut, lower),
                  (left, lower - cut), (left, upper + cut)]
        draw.line(coords + coords[:1], fill=color, width=line, joint="curve")

    trace(1, corner, (14, 13, 11, 255), 3)
    trace(3, max(2, corner - 2), (98, 68, 37, 255))
    trace(5, max(2, corner - 2), (*brass, 255), 2 if name == "panel" else 1)
    trace(8, max(1, corner - 5), (38, 28, 18, 255))
    trace(9, max(1, corner - 6), (*brass, 144))
    if name == "panel":
        for cx, cy, dx, dy in [(4, 4, 1, 1), (width - 5, 4, -1, 1),
                               (4, height - 5, 1, -1), (width - 5, height - 5, -1, -1)]:
            for path in (((0, 25), (4, 18), (8, 15), (12, 8), (18, 4), (24, 1)),
                         ((6, 25), (8, 20), (13, 17), (15, 13), (20, 8), (25, 6)),
                         ((11, 19), (16, 17), (19, 11))):
                draw.line([(cx + dx * x, cy + dy * y) for x, y in path], fill=(*brass, 183), width=1)
    img.save(ART / "ui" / (name + ".png"), optimize=True)


def make_shadow():
    shadow = Image.new("RGBA", (192, 88))
    draw = ImageDraw.Draw(shadow)
    draw.ellipse((20, 22, 170, 62), fill=(14, 20, 15, 147))
    draw.ellipse((40, 25, 150, 59), fill=(9, 13, 11, 190))
    shadow.filter(ImageFilter.GaussianBlur(9)).save(ART / "map/keep_shadow.png", optimize=True)


def main():
    for folder in ("castles", "portraits", "map", "ui"):
        (ART / folder).mkdir(parents=True, exist_ok=True)
    for name, image in zip(FORTS, split("strongholds", 3, 2), strict=True):
        save_sprite(clean_matte(image), ART / "castles" / f"{name}.png", (560, 470))
    for name, image in zip(FORTS[:4], split("views", 2, 2), strict=True):
        w, h = image.size
        image = image.crop((0, round(h * .13), w, round(h * .89)))
        image.convert("RGB").save(ART / "portraits" / f"{name}.webp", quality=90)
    for name, image in zip(NATURE, split("land", 3, 3), strict=True):
        save_sprite(clean_matte(image), ART / "map" / f"{name}.png", (526, 380))
    for name, texture in zip(BIOMES, split("surfaces", 2, 2), strict=True):
        texture.convert("RGB").resize((512, 512), Image.Resampling.LANCZOS).save(
            ART / "map" / f"{name}.webp", quality=89)
    save_sprite(Image.open(SOURCE / "ridge_banner.png").convert("RGBA"),
                ART / "ui/ridge_banner.png", (680, 480))
    make_shadow()
    brass_frame("panel", (26, 34, 33), (8, 15, 17), (220, 175, 100), (192, 192), 18)
    brass_frame("button", (48, 48, 38), (20, 26, 25), (188, 143, 74), (100, 60), 10)
    brass_frame("hover", (96, 74, 42), (37, 38, 29), (254, 208, 122), (100, 60), 10)
    brass_frame("pressed", (40, 89, 87), (16, 48, 54), (241, 191, 110), (100, 60), 10)
    brass_frame("disabled", (36, 40, 37), (18, 23, 23), (107, 94, 66), (100, 60), 10)


if __name__ == "__main__":
    main()
