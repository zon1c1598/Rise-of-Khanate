"""Derive drawable interfaces and the administrative frontier from the published map."""
import json
from pathlib import Path

from shapely import union_all
from shapely.geometry import LineString, Polygon

ROOT = Path(__file__).resolve().parents[2]
DATA = ROOT / "data"
TOLERANCE = 0.00025  # World units, covers rounding at five decimal places.


def paths(geometry):
    if geometry.geom_type == "LineString" and geometry.length > 0.01:
        return [[[round(x, 5), round(y, 5)] for x, y in geometry.coords]]
    return [path for part in getattr(geometry, "geoms", []) for path in paths(part)]


def main():
    world = DATA / "world"
    version = json.loads((world / "manifest.json").read_text())["map_version"]
    cells = json.loads((world / "cells.json").read_text())["cells"]
    rings = json.loads((world / "geography.json").read_text())["border_rings"]
    regional_border = union_all([LineString(ring) for ring in rings]).buffer(0.12)
    boundaries = {
        cell["id"]: union_all([Polygon(ring).boundary for ring in cell["polygons"]])
        for cell in cells
    }
    edges = []
    perimeter = []
    for cell in cells:
        cell_id = cell["id"]
        boundary = boundaries[cell_id]
        neighbors = cell["neighbor_ids"]
        adjacent = [boundaries[neighbor].buffer(TOLERANCE, quad_segs=1) for neighbor in neighbors]
        outer = boundary.difference(union_all(adjacent))
        if outer.intersection(regional_border).length > 1.0:
            perimeter.append(cell_id)
        outer_paths = paths(outer)
        if outer_paths:
            edges.append([cell_id, "", outer_paths])
        for neighbor, band in zip(neighbors, adjacent, strict=True):
            if cell_id < neighbor:
                common = paths(boundary.intersection(band))
                if not common:
                    raise ValueError(f"Missing interface: {cell_id} and {neighbor}")
                edges.append([cell_id, neighbor, common])
    output = {"map_version": version, "perimeter": perimeter, "edges": edges}
    (DATA / "territory" / "topology.json").write_text(
        json.dumps(output, ensure_ascii=False, separators=(",", ":")) + "\n", encoding="utf-8"
    )


if __name__ == "__main__":
    main()
