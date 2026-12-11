"""Prepare non-interactive geographic annotations from pinned Natural Earth vectors."""
from __future__ import annotations

import argparse
import json
from pathlib import Path

from shapely import union_all
from shapely.geometry import Point, box, shape

from build_world import ROOT, SOURCE, parts, path, project, to_world, write_json
from fetch_visual_sources import NE_REV, RAW, download

URL = f"{RAW}/nvkelso/natural-earth-vector/{NE_REV}/geojson/ne_10m_admin_1_states_provinces.geojson"
SHA256 = "22d0e3ad85eb3e27f17cabf8ba2d50e554fbc27a87796ff891d958185da62fb5"
LABELS = {
    "KZ-SEV": (73.40, 53.90, "Северо-Казахстанская область"),
    "KZ-AKM": (73.10, 52.50, "Акмолинская область"),
    "KZ-KAR": (74.00, 50.40, "Карагандинская область"),
    "RU-ALT": (79.80, 51.70, "Россия"),
}


def prepare(cache: Path, output: Path) -> None:
    cache.mkdir(parents=True, exist_ok=True)
    data = json.loads(download(cache, "ne_10m_admin_1_states_provinces.geojson", URL, SHA256).read_bytes())
    region = project(shape(json.loads((SOURCE / "region.geojson").read_bytes())["geometry"]))
    clip = box(71.0, 48.7, 82.1, 55.7)
    neighbors, labels = [], []
    for feature in data["features"]:
        props = feature["properties"]
        code = props.get("iso_3166_2")
        if props.get("admin") not in ("Kazakhstan", "Russia") or code == "KZ-PAV":
            continue
        polygon = shape(feature["geometry"])
        if not polygon.intersects(clip):
            continue
        boundary = polygon.boundary.intersection(clip)
        if not boundary.is_empty:
            neighbors.append(project(boundary))
        if code in LABELS:
            longitude, latitude, title = LABELS[code]
            point = Point(longitude, latitude)
            if not polygon.covers(point) or region.covers(project(point)):
                raise ValueError(f"Unverified annotation position: {title}")
            labels.append({"region_iso": code, "name": title, "longitude": longitude, "latitude": latitude,
                           "position": to_world(*project(point).coords[0])})

    if len(labels) != len(LABELS):
        raise ValueError("Incomplete context labels")
    boundary = union_all(neighbors).difference(region.buffer(9000)).simplify(1300, preserve_topology=True)
    write_json(output, {
        "source": {"dataset": "Natural Earth 1:10m admin 1", "version": "5.1.2", "url": URL,
                   "sha256": SHA256, "license": "Public Domain",
                   "terms": "https://www.naturalearthdata.com/about/terms-of-use/"},
        "labels": labels,
        "lines": [path(line.coords) for line in parts(boundary, "LineString") if line.length >= 18000],
    })


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cache", type=Path, required=True)
    parser.add_argument("--out", type=Path, default=ROOT / "data/visual/surroundings.json")
    args = parser.parse_args()
    prepare(args.cache, args.out)
