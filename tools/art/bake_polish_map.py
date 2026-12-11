"""Bake independent ground and scenery textures in the unchanged world projection."""
from __future__ import annotations

import json
import math
from pathlib import Path
import random
import sys

import numpy as np
from PIL import Image, ImageDraw, ImageFilter
from shapely.geometry import LineString, Point, box, shape
from shapely.ops import unary_union

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools/geo"))
from build_world import METERS_PER_UNIT, project

ART = ROOT / "assets/polish/map"
TILES = ROOT / "assets/polish/tiles"
WORLD = ROOT / "data/world"
VISUAL = ROOT / "data/visual"
TILE_SIZE = 512


def smooth(lo, hi, value):
    t = np.clip((value - lo) / (hi - lo), 0, 1)
    return t * t * (3 - 2 * t)


def gaussian(x, y, px, py, rx, ry):
    return np.exp(-((x - px) / rx) ** 2 - ((y - py) / ry) ** 2)


def harmonics(x, y, span):
    ux, vy = x / span, y / span
    return (
        0.36 * np.sin(ux + vy * 0.64)
        + 0.25 * np.cos(ux * 0.53 - vy * 1.19 + 0.7)
        + 0.23 * np.sin(ux * 1.51 + vy * 1.86 + 1.09)
        + 0.16 * np.cos(ux * 2.78 - vy * 2.12)
    )


def height(x, y):
    uplands = gaussian(x, y, -181, 318, 136, 105)
    shoulders = gaussian(x, y, -332, 418, 269, 125)
    embankment = gaussian(x, y, 304, 357, 234, 212)
    rugged = 0.50 + 0.50 * harmonics(x, y, 29.0)
    return (0.95 * uplands + 0.44 * shoulders + 0.35 * embankment) * rugged + 0.20 * harmonics(x, y, 85)


def mirror_index(pixel, size):
    phase = (pixel % (2 * size)).astype(np.int32)
    return np.minimum(phase, 2 * size - phase - 1)


def swatch(image, x, y, period, orientation, shift):
    width, height_px = image.shape[1], image.shape[0]
    dx = x * orientation[0] + y * orientation[1] + shift
    dy = x * -orientation[1] + y * orientation[0] + shift * 0.47
    return image[mirror_index(dy * height_px / period, height_px), mirror_index(dx * width / period, width)].astype("float32")


def mask_for_area(n, x0, y0, polygons, rivers):
    factor = n / TILE_SIZE

    def local(coords, gutter=0):
        return [((x - x0) * factor + gutter, (y - y0) * factor + gutter) for x, y in coords]

    region = Image.new("L", (n, n))
    painter = ImageDraw.Draw(region)
    for polygon in polygons:
        painter.polygon(local(polygon.exterior.coords), fill=255)
        for ring in polygon.interiors:
            painter.polygon(local(ring.coords), fill=0)
    shore = 50
    drain = Image.new("L", (n + 2 * shore, n + 2 * shore))
    painter = ImageDraw.Draw(drain)
    for line in rivers:
        painter.line(local(line.coords, shore), fill=255, width=max(2, round(25 * factor)))
    wet = drain.filter(ImageFilter.GaussianBlur(15 * factor)).crop((shore, shore, shore + n, shore + n))
    return np.asarray(region, dtype="float32") / 255, np.asarray(wet, dtype="float32") / 255


def paint_ground(n, x0, y0, polygons, rivers, palette):
    steps = (np.arange(n, dtype="float32") + .5) * TILE_SIZE / n
    x, y = np.meshgrid(x0 + steps, y0 + steps)
    playable, wet = mask_for_area(n, x0, y0, polygons, rivers)
    patch = (harmonics(x, y, 69) + 0.47 * harmonics(x - 71, y + 81, 36)) / 1.47
    dry_zone = 0.23 + .43 * gaussian(x, y, -265, 118, 237, 178) + .42 * gaussian(x, y, 275, 237, 187, 278)
    dryness = smooth(0.24, 0.70, dry_zone + patch * .28)
    rocky = smooth(0.26, 0.74, height(x, y) + patch * .21)
    moisture = np.clip(wet * 2.05, 0, .92)
    olive = swatch(palette["olive"], x, y, 244, (.945, .327), 55)
    dry = swatch(palette["dry"], x, y, 218, (.866, -.5), 41)
    ground = olive * (1 - dryness[:, :, None]) + dry * dryness[:, :, None]
    stone = swatch(palette["granite"], x, y, 174, (.778, .628), 93)
    ground = ground * (1 - rocky[:, :, None]) + stone * rocky[:, :, None]
    meadow = swatch(palette["meadow"], x, y, 183, (.921, -.39), -62)
    ground = ground * (1 - moisture[:, :, None]) + meadow * moisture[:, :, None]

    relief = np.clip((height(x + 10, y + 8) - height(x - 10, y - 8)) * 1.04, -.29, .26)
    day = 1 + relief + patch * .14
    day += .08 * gaussian(x, y, -144, -42, 303, 275)
    ground *= day[:, :, None] * np.array([1.05, 1.08, .98], dtype="float32")
    outside = 1 - playable
    night = np.array([14, 29, 29], dtype="float32")
    ground = ground * (1 - .41 * outside[:, :, None]) + night * (.32 * outside[:, :, None])
    mist = smooth(.20, .79, harmonics(x - 50, y + 81, 73))
    mist *= outside * (.13 * gaussian(x, y, 503, 388, 390, 160) +
                       .12 * gaussian(x, y, -545, -197, 290, 263) +
                       .07 * gaussian(x, y, 351, -434, 349, 265))
    ground = ground * (1 - mist[:, :, None]) + (
        np.array([167, 160, 139], dtype="float32") * mist[:, :, None]
    )
    return Image.fromarray(np.clip(ground, 0, 255).astype("uint8"))


def world_shape(geojson):
    from shapely import transform
    geometry = project(shape(geojson))
    return transform(geometry, lambda a: a * np.array([1, -1]) / METERS_PER_UNIT)


def scenery_layout(geography, region, rivers):
    rng = random.Random(26021)
    towns = {c["id"]: Point(c["position"]) for c in geography["settlements"]}
    reference_water = [Point(f["anchor"]).buffer(5) for f in geography["lake_references"]]
    basins = [LineString(ring).buffer(5) for lake in geography["lakes"] for ring in lake["rings"]]
    roads = [LineString(line).buffer(1.8) for road in geography["roads"] for line in road["lines"]]
    exclusion = unary_union(roads + basins + reference_water + [r.buffer(8) for r in rivers]
                            + [pos.buffer(13) for pos in towns.values()])
    forest = ["dark_pines", "dark_pines", "birch_larch", "sunlit_grove", "reeds", "scree"]
    output = []

    def place(x, y, name, width, check=True):
        point = Point(x, y)
        if check and exclusion.covers(point):
            return
        output.append((x, y, name, width, region.covers(point)))

    # Patches follow the illustrated terrain around the Irtysh valley, saline steppe, and Bayanaul foothills.
    stands = [
        (-255, -424, 45, 43, 16), (-294, -317, 67, 53, 21), (-112, -366, 43, 65, 25),
        (5, -254, 59, 83, 34), (117, -165, 92, 84, 18), (-204, -122, 78, 59, 20),
        (-337, -75, 61, 44, 19), (-178, 31, 52, 82, 19), (49, 34, 81, 94, 34),
        (105, 166, 56, 77, 22), (261, 198, 67, 83, 18), (64, 282, 62, 101, 24),
        (-139, 303, 43, 41, 41), (-209, 322, 53, 41, 39), (-161, 382, 60, 43, 28),
        (-245, 422, 76, 54, 33), (-320, 371, 52, 74, 16), (130, 412, 43, 60, 19),
        (-474, -366, 120, 79, 33), (-596, -189, 90, 89, 36), (-538, 65, 93, 117, 37),
        (-509, 246, 96, 117, 29), (-328, 542, 125, 89, 40), (-135, 601, 120, 83, 35),
        (281, 558, 115, 82, 36), (438, 373, 112, 97, 39), (489, 202, 92, 124, 35),
        (429, -47, 113, 90, 32), (374, -283, 123, 137, 45), (138, -540, 125, 95, 34),
    ]
    for x, y, sx, sy, count in stands:
        for _ in range(count):
            px, py = rng.gauss(x, sx * .70), rng.gauss(y, sy * .70)
            name = rng.choice(forest)
            size = rng.uniform(18, 58) * (0.75 if name in ("reeds", "scree") else 1.0)
            place(px, py, name, size)
    slopes = [
        (-228, 299, "crags", 145), (-193, 294, "crags", 126),
        (-213, 327, "shelf", 156), (-176, 319, "shoulder", 105),
        (-232, 359, "crags", 125), (-202, 379, "shelf", 134), (-109, 358, "shoulder", 106),
        (-93, 410, "shelf", 154), (-270, 416, "shoulder", 176), (60, 361, "shelf", 139),
        (-473, 298, "shoulder", 171), (-448, 462, "crags", 157), (-577, 332, "shelf", 158),
        (352, 407, "crags", 137), (469, 499, "shoulder", 162), (308, 542, "shelf", 175),
        (-404, -110, "shoulder", 132), (-363, -196, "shelf", 136), (407, -245, "shoulder", 139),
        (70, -532, "shoulder", 133), (-301, -522, "shelf", 177),
    ]
    for x, y, name, size in slopes:
        place(x, y, name, size)
    for name, town in towns.items():
        spread = 11 if name.endswith("bayanaul") else 24
        for _ in range(4):
            place(town.x + rng.gauss(0, spread), town.y + rng.gauss(19, spread), "fields", rng.uniform(18, 38))
    return sorted(output, key=lambda value: value[1])


def paint_scenery(n, x0, y0, layout, sprites):
    result = Image.new("RGBA", (n, n))
    factor = n / TILE_SIZE
    for x, y, name, width, playable in layout:
        image = sprites[name]
        height_px = width * image.height / image.width
        left, top = x - width * .5, y - height_px * .78
        if left > x0 + TILE_SIZE or left + width < x0 or top > y0 + TILE_SIZE or top + height_px < y0:
            continue
        extent = max(1, round(width * factor)), max(1, round(height_px * factor))
        scaled = image.resize(extent, Image.Resampling.LANCZOS)
        a = np.array(scaled)
        tint = np.array([.96, .98, .87]) if playable else np.array([.65, .73, .69])
        a[:, :, :3] = np.clip(a[:, :, :3] * tint, 0, 255)
        a[:, :, 3] = a[:, :, 3] * (.96 if playable else .79)
        result.alpha_composite(Image.fromarray(a), (round((left - x0) * factor), round((top - y0) * factor)))
    return result


def main():
    TILES.mkdir(parents=True, exist_ok=True)
    world_map = json.loads((WORLD / "geography.json").read_text())
    backdrop = json.loads((ROOT / "data/geo/region.geojson").read_text())["geometry"]
    region = world_shape(backdrop)
    polygons = [region] if region.geom_type == "Polygon" else list(region.geoms)
    rivers = [LineString(coords) for river in world_map["rivers"] for coords in river["lines"]]
    palette = {name: np.asarray(Image.open(ART / f"{name}.webp").convert("RGB"))
               for name in ("olive", "dry", "granite", "meadow")}
    layout = scenery_layout(world_map, region, rivers)
    sprites = {path.stem: Image.open(path).convert("RGBA")
               for path in ART.glob("*.png") if path.stem != "keep_shadow"}
    details = box(*region.bounds).buffer(108)
    manifest = {"tile_size": TILE_SIZE, "decorations": len(layout), "layers": {"ground": [], "scenery": []}}
    for row in range(-3, 3):
        for col in range(-3, 3):
            x, y = col * TILE_SIZE, row * TILE_SIZE
            near = details.intersects(box(x, y, x + TILE_SIZE, y + TILE_SIZE))
            stem = f"{col:+d}_{row:+d}"
            n = 896 if near else 416
            ground = paint_ground(n, x, y, polygons, rivers, palette)
            ground_path = f"ground_{stem}.webp"
            ground.save(TILES / ground_path, quality=86 if near else 82, method=4)
            manifest["layers"]["ground"].append({"x": x, "y": y, "file": ground_path, "pixels": n})
            n = 1024 if near else 512
            scenery = paint_scenery(n, x, y, layout, sprites)
            if scenery.getbbox():
                scenery_path = f"scenery_{stem}.webp"
                scenery.save(TILES / scenery_path, quality=86, method=4)
                manifest["layers"]["scenery"].append({"x": x, "y": y, "file": scenery_path, "pixels": n})
    (VISUAL / "landscape.json").write_text(json.dumps(manifest, separators=(",", ":")) + "\n")
    print(f"{len(layout)} art instances baked into "
          f"{len(manifest['layers']['ground'])} ground and {len(manifest['layers']['scenery'])} scenery tiles.")


if __name__ == "__main__":
    main()
