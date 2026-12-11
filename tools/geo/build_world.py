"""Build the offline playable atlas from checked-in, WGS84 source features."""
from __future__ import annotations

import argparse
import csv
import hashlib
import heapq
import json
import math
from pathlib import Path

import shapely as sh
from pyproj import CRS, Transformer
from shapely.geometry import Polygon, mapping, shape
from shapely.ops import transform

ROOT = Path(__file__).resolve().parents[2]
REGION_ID = "kz_pvl"
CAPITAL = "kz_pvl_pavlodar"
METERS_PER_UNIT = 500
PROJECTION = "+proj=tmerc +lat_0=52.3 +lon_0=76.8 +k=1 +datum=WGS84 +units=m +no_defs"
CRS_LOCAL = CRS.from_proj4(PROJECTION)
FORWARD = Transformer.from_crs("EPSG:4326", CRS_LOCAL, always_xy=True)
INVERSE = Transformer.from_crs(CRS_LOCAL, "EPSG:4326", always_xy=True)
BORDER_TOLERANCE = 150
RIVER_TOLERANCE = 65
LAKE_TOLERANCE = 35
MIN_SHARED_EDGE = 25
MIN_CELL_AREA = 30_000_000  # square metres
SOURCE = ROOT / "data/geo/source"


def parts(geometry, kind):
    if geometry.is_empty:
        return []
    if geometry.geom_type == kind:
        return [geometry]
    return [item for child in getattr(geometry, "geoms", ()) for item in parts(child, kind)]


def polygons(geometry):
    return parts(geometry, "Polygon")


def project(geometry):
    return transform(FORWARD.transform, geometry)


def to_world(x, y):
    return [round(x / METERS_PER_UNIT, 5), round(-y / METERS_PER_UNIT, 5)]


def path(coordinates):
    return [to_world(x, y) for x, y, *_ in coordinates]


def rings(geometry):
    return [
        path(ring.coords)
        for polygon in polygons(geometry)
        for ring in (polygon.exterior, *polygon.interiors)
    ]


def triangles(geometry):
    result = []
    for polygon in polygons(geometry):
        for triangle in sh.constrained_delaunay_triangles(polygon).geoms:
            result.append(path(list(triangle.exterior.coords)[:-1]))
    return result


def source_feature(name):
    return json.loads((SOURCE / name).read_text(encoding="utf-8"))


def write_json(file, value):
    file.parent.mkdir(parents=True, exist_ok=True)
    with file.open("w", encoding="utf-8", newline="\n") as stream:
        json.dump(value, stream, ensure_ascii=False, separators=(",", ":"), allow_nan=False)
        stream.write("\n")


def prepared_geography():
    region_feature = source_feature("region.geojson")
    projected_region = sh.make_valid(project(shape(region_feature["geometry"])))
    region = sh.union_all(polygons(projected_region)).simplify(BORDER_TOLERANCE, preserve_topology=True)
    waters = source_feature("water.geojson")["features"]
    rivers, lakes = [], []
    for water in waters:
        properties = water["properties"]
        kind = properties["kind"]
        geometry = project(shape(water["geometry"]))
        tolerance = RIVER_TOLERANCE if kind == "river" else LAKE_TOLERANCE
        geometry = sh.make_valid(geometry).simplify(tolerance, preserve_topology=True).intersection(region)
        valid_parts = parts(geometry, "LineString" if kind == "river" else "Polygon")
        if valid_parts:
            (rivers if kind == "river" else lakes).append((properties, sh.union_all(valid_parts)))

    settlements = source_feature("settlements.geojson")["features"]
    return region, rivers, lakes, settlements


def hexagons(region, radius):
    step_x = 1.5 * radius
    step_y = math.sqrt(3) * radius
    offsets = [
        (radius, 0), (radius / 2, step_y / 2), (-radius / 2, step_y / 2),
        (-radius, 0), (-radius / 2, -step_y / 2), (radius / 2, -step_y / 2),
    ]
    min_x, min_y, max_x, max_y = region.bounds
    for column in range(math.floor(min_x / step_x) - 1, math.ceil(max_x / step_x) + 2):
        for row in range(math.floor(min_y / step_y) - 1, math.ceil(max_y / step_y) + 2):
            x, y = column * step_x, (row + 0.5 * (column % 2)) * step_y
            tile = Polygon([(x + dx, y + dy) for dx, dy in offsets])
            clipped = sh.union_all(polygons(tile.intersection(region)))
            if not clipped.is_empty and clipped.area > 0.01:
                yield f"{REGION_ID}_h{column:+03d}_{row:+03d}", clipped


def partition(tile, owned, extent):
    """Clip by site bisectors, preserving every original settlement anchor."""
    for id_, point in owned:
        piece = tile
        for other_id, other in owned:
            if other_id == id_:
                continue
            dx, dy = other.x - point.x, other.y - point.y
            length = math.hypot(dx, dy)
            ux, uy = dx / length, dy / length
            vx, vy = -uy, ux
            mx, my = (point.x + other.x) / 2, (point.y + other.y) / 2
            half_plane = Polygon([
                (mx - vx * extent, my - vy * extent),
                (mx + vx * extent, my + vy * extent),
                (mx + (vx - ux) * extent, my + (vy - uy) * extent),
                (mx - (vx + ux) * extent, my - (vy + uy) * extent),
            ])
            piece = sh.union_all(polygons(piece.intersection(half_plane)))
        yield id_, piece


def create_layout(land, city_points, radius):
    extent = 2 * math.hypot(land.bounds[2] - land.bounds[0], land.bounds[3] - land.bounds[1])
    assigned, geometries = {}, {}
    for tile_id, tile in hexagons(land, radius):
        owned = [(id_, point) for id_, point in city_points.items() if tile.covers(point)]
        if len(owned) <= 1:
            geometries[tile_id] = tile
            for id_, _ in owned:
                assigned[id_] = tile_id
            continue
        for index, (id_, piece) in enumerate(partition(tile, owned, extent)):
            cell_id = tile_id if index == 0 else f"{tile_id}_{id_.removeprefix(REGION_ID + '_')}"
            if piece.is_empty:
                raise ValueError(f"Empty settlement cell for {id_}")
            geometries[cell_id] = piece
            assigned[id_] = cell_id
    if city_points.keys() != assigned.keys():
        raise ValueError(f"Settlements outside map or inside lake: {city_points.keys() - assigned.keys()}")
    merge_border_slivers(geometries, set(assigned.values()))
    return geometries, assigned


def shared_border(first, second):
    # Snap to one millimetre so coincident clipped hex edges compare reliably.
    return sh.intersection(first.boundary, second.boundary, grid_size=0.001)


def merge_border_slivers(geometries, city_cells):
    """Absorb small uninhabited edge cells into the neighbor with the longest border."""
    candidates = sorted(
        (geometry.area, id_) for id_, geometry in geometries.items()
        if id_ not in city_cells and geometry.area < MIN_CELL_AREA
    )
    for _, id_ in candidates:
        geometry = geometries[id_]
        if geometry.area >= MIN_CELL_AREA:
            continue
        neighbors = []
        for other_id, other in geometries.items():
            if id_ != other_id and geometry.dwithin(other, 0.002):
                length = shared_border(geometry, other).length
                if length >= MIN_SHARED_EDGE:
                    neighbors.append((-length, other_id))
        if not neighbors:
            raise ValueError(f"Border fragment has no adjacent cell: {id_}")
        _, target = min(neighbors)
        geometries[target] = sh.union_all([geometry, geometries[target]], grid_size=0.001)
        del geometries[id_]


def build_adjacency(geometry_by_id, river):
    ids = list(geometry_by_id)
    geometries = list(geometry_by_id.values())
    neighbor_ids = {key: [] for key in ids}
    crossing_ids = {key: [] for key in ids}
    index = sh.STRtree(geometries)
    for a, first in enumerate(geometries):
        for b in sorted(index.query(first.buffer(0.002))):
            if a >= b:
                continue
            second = geometries[b]
            shared = shared_border(first, second)
            if shared.length < MIN_SHARED_EDGE:
                continue
            neighbor_ids[ids[a]].append(ids[b])
            neighbor_ids[ids[b]].append(ids[a])
            if shared.intersects(river):
                crossing_ids[ids[a]].append(ids[b])
                crossing_ids[ids[b]].append(ids[a])
    return neighbor_ids, crossing_ids


def expansion_order(geometry_by_id, neighbors, start_id, capital):
    frontier = [(0, start_id)]
    queued = {start_id}
    ordered = []
    while frontier:
        _, current = heapq.heappop(frontier)
        ordered.append(current)
        for neighbor in neighbors[current]:
            if neighbor not in queued:
                queued.add(neighbor)
                distance = geometry_by_id[neighbor].representative_point().distance(capital)
                heapq.heappush(frontier, (distance, neighbor))
    if len(ordered) != len(geometry_by_id):
        unreachable = sorted(geometry_by_id.keys() - queued)
        raise ValueError(f"Disconnected claimable land: {unreachable}")
    return ordered


def geographic_feature(geometry, properties):
    geographic = transform(INVERSE.transform, geometry)
    return {"type": "Feature", "properties": properties, "geometry": mapping(geographic)}


def sha256(file):
    with file.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def build(output, radius):
    region, rivers, lakes, features = prepared_geography()
    lake_union = sh.union_all([geometry for _, geometry in lakes])
    land = region.difference(lake_union)
    points = {f["properties"]["id"]: project(shape(f["geometry"])) for f in features}
    geometry_by_id, assignments = create_layout(land, points, radius)
    river_union = sh.union_all([geometry for _, geometry in rivers])
    neighbors, crossings = build_adjacency(geometry_by_id, river_union)
    order = expansion_order(geometry_by_id, neighbors, assignments[CAPITAL], points[CAPITAL])
    initial = order[:5]

    settlements = []
    city_by_cell = {}
    for feature in features:
        item = dict(feature["properties"])
        lon, lat = feature["geometry"]["coordinates"]
        id_ = item["id"]
        cell_id = assignments[id_]
        item.update(longitude=lon, latitude=lat, position=to_world(*points[id_].coords[0]), cell_id=cell_id)
        settlements.append(item)
        city_by_cell[cell_id] = id_

    cells = []
    for id_, geometry in sorted(geometry_by_id.items()):
        center = geometry.representative_point()
        lon, lat = INVERSE.transform(center.x, center.y)
        cells.append({
            "id": id_, "region_id": REGION_ID, "center": to_world(center.x, center.y),
            "longitude": round(lon, 7), "latitude": round(lat, 7),
            "polygons": rings(geometry), "triangles": triangles(geometry),
            "neighbor_ids": sorted(neighbors[id_]), "river_crossing_ids": sorted(crossings[id_]),
            "terrain_type": "land", "claimable": True, "settlement_id": city_by_cell.get(id_),
            "is_start": id_ in initial,
        })
    write_json(output / "world/cells.json", {"cells": cells, "start_ids": initial, "expansion_order": order})
    write_json(output / "world/geography.json", {
        "land_triangles": triangles(region), "border_rings": rings(region), "settlements": settlements,
        "rivers": [
            {**properties, "lines": [path(line.coords) for line in parts(geometry, "LineString")],
             "anchors": [to_world(*geometry.interpolate(fraction, normalized=True).coords[0])
                         for fraction in (0.56, 0.36, 0.75)]}
            for properties, geometry in rivers
        ],
        "lakes": [
            {**properties, "triangles": triangles(geometry), "rings": rings(geometry),
             "anchor": to_world(*geometry.representative_point().coords[0])}
            for properties, geometry in lakes
        ],
    })
    write_json(output / "geo/region.geojson", geographic_feature(region, {"id": REGION_ID}))
    write_json(output / "geo/water.geojson", {
        "type": "FeatureCollection",
        "features": [geographic_feature(geometry, properties) for properties, geometry in rivers + lakes],
    })
    write_json(output / "geo/settlements.json", settlements)

    min_x, min_y, max_x, max_y = region.bounds
    bounds = to_world(min_x, max_y) + to_world(max_x - min_x, min_y - max_y)
    checksums = {
        name: sha256(output / name)
        for name in ("world/geography.json", "world/cells.json", "geo/region.geojson", "geo/water.geojson", "geo/settlements.json")
    }
    write_json(output / "world/manifest.json", {
        "schema_version": 1, "map_version": "0.1.0", "region_id": REGION_ID, "attribution": SOURCE_ATTRIBUTION,
        "projection": {
            "datum": "WGS84", "input_crs": "EPSG:4326", "axis_order": ["longitude", "latitude"],
            "projected_crs_proj4": PROJECTION, "meters_per_world_unit": METERS_PER_UNIT,
            "world_axis": {"x": "easting", "y": "negative northing"},
        },
        "grid": {"layout": "flat-top clipped axial offset", "radius_m": radius, "shared_edge_min_m": MIN_SHARED_EDGE,
                 "min_uninhabited_cell_area_m2": MIN_CELL_AREA},
        "simplification_m": {"region": BORDER_TOLERANCE, "river": RIVER_TOLERANCE, "lake": LAKE_TOLERANCE},
        "world_bounds": bounds,
        "counts": {"cells": len(cells), "start": len(initial), "settlements": len(settlements),
                   "rivers": len(rivers), "lakes": len(lakes), "river_links": sum(map(len, crossings.values())) // 2},
        "sources": {
            f"geo/source/{file.name}": sha256(file)
            for file in sorted(SOURCE.iterdir()) if file.suffix in (".geojson", ".json")
        },
        "generated_sha256": checksums,
    })
    return settlements, len(cells)


def write_coordinate_table(file, settlements):
    with file.open("w", encoding="utf-8", newline="") as stream:
        fields = ["id", "display_name", "name_kk", "latitude", "longitude", "source_url", "source_date", "cell_id"]
        writer = csv.DictWriter(stream, fieldnames=fields, extrasaction="ignore", lineterminator="\n")
        writer.writeheader()
        writer.writerows(settlements)


SOURCE_ATTRIBUTION = "© OpenStreetMap contributors · Who’s On First · HydroRIVERS · Natural Earth"
GRID_RADIUS = 19_200

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, default=ROOT / "data")
    parser.add_argument("--coordinate-table", type=Path)
    parser.add_argument("--radius", type=int, default=GRID_RADIUS)
    args = parser.parse_args()
    records, count = build(args.out, args.radius)
    if args.coordinate_table is not None:
        write_coordinate_table(args.coordinate_table, records)
    print(f"Built {len(records)} settlements and {count} cells.")
