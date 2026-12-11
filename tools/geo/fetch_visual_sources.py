"""Rebuild the Stage 02 road selection and Bayanaul reference points."""
from pathlib import Path
import argparse
import json
import subprocess

from shapely.geometry import shape

from build_world import SOURCE, sha256, write_json

RAW = "https://raw.githubusercontent.com"
NE_REV = "f1890d9f152c896d250a77557a5751a93d494776"
CIVIC_REV = "d291b23f12698626d669a7a94b679e51c341cde1"
NATURE_REV = "1d23222244b1b4b9ba205dd78564f51a2f803a65"
NE_ROADS = f"{RAW}/nvkelso/natural-earth-vector/{NE_REV}/geojson/ne_10m_roads.geojson"
OSM_PART = f"{RAW}/Civic-Perks/civic-perks-osm-kz/{CIVIC_REV}/places/part-0014.json"
JASYBAY_REF = f"{RAW}/BayekeDEV/nature-kz/{NATURE_REV}/src/content/destinations.ts"


def download(cache, filename, url, digest):
    file = cache / filename
    if not file.exists():
        subprocess.run(["curl", "--fail", "--silent", "--show-error", "--location",
                        "--max-time", "180", "--output", str(file), url], check=True)
    if sha256(file) != digest:
        raise ValueError(f"Unexpected SHA-256 for {filename}")
    return file


def prepare(cache, output):
    cache.mkdir(parents=True, exist_ok=True)
    roads = download(cache, "ne_roads.geojson", NE_ROADS,
                     "66a0c7b438e92fd124822cc5921cfa11042f48c294ade5e0f03f2c6640fd0248")
    places = download(cache, "civic-part-0014.json", OSM_PART, "26b67338b011949cdf8f222b65cb9ac5d4437385152ab3cfa1d75732aa64817e")
    nature = download(cache, "nature-destinations.ts", JASYBAY_REF, "476103e34d4c291142a09e32673937c16a7f6bff838d65c0ad4325a6f81f5a0a")
    if "lat: 50.8176,\n      lon: 75.5917," not in nature.read_text(encoding="utf-8"):
        raise ValueError("Jasybay coordinate missing from the pinned citation")

    region = shape(json.loads((SOURCE / "region.geojson").read_bytes())["geometry"])
    result = []
    for index, feature in enumerate(json.loads(roads.read_bytes())["features"]):
        if shape(feature["geometry"]).intersects(region):
            result.append({"type": "Feature", "geometry": feature["geometry"], "properties": {
                "id": f"ne_v512_road_{index:05d}", "rank": feature["properties"]["scalerank"],
                "source_index": index,
            }})
    write_json(output / "roads.geojson", {"type": "FeatureCollection", "features": result})

    rows = {row[0]: row for row in json.loads(places.read_bytes())["places"]}
    sabyn, toray = (rows[key] for key in ("way/30434304", "node/846218871"))
    assert sabyn[-1] == "natural/water" and toray[-1] == "natural/spring"
    points = [
        ("jasybay", "Жасыбай", "relation/5992637", 50.8176, 75.5917, "mapped_lake_center", JASYBAY_REF),
        ("sabyndykol", "Сабындыколь", *sabyn[:3], "mapped_lake_center", OSM_PART),
        ("toraygyr", "Торайгыр", *toray[:3], "named_shore_spring", OSM_PART),
    ]
    write_json(output / "bayanaul_lakes.geojson", {"type": "FeatureCollection", "features": [
        {"type": "Feature", "geometry": {"type": "Point", "coordinates": [lon, lat]}, "properties": {
            "id": f"kz_pvl_lake_{slug}", "name": name, "feature": "lake_reference",
            "anchor_kind": kind, "source_id": osm_id, "source_url": f"https://www.openstreetmap.org/{osm_id}",
            "snapshot_url": citation, "license": "ODbL-1.0",
        }} for slug, name, osm_id, lat, lon, kind, citation in points
    ]})
    write_json(output / "visual_sources.json", {
        "retrieved": "2026-12-11",
        "sources": [
            {"url": NE_ROADS, "sha256": sha256(roads), "license": "Public Domain", "data": "Road lines"},
            {"url": OSM_PART, "sha256": sha256(places), "license": "ODbL-1.0", "data": "Sabyndykol and Toraygyr reference points"},
            {"url": JASYBAY_REF, "sha256": sha256(nature), "license": "ODbL-1.0 for cited OSM coordinate", "data": "Jasybay reference point"},
        ],
    })


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cache", required=True, type=Path)
    parser.add_argument("--out", default=SOURCE, type=Path)
    args = parser.parse_args()
    prepare(args.cache, args.out)
