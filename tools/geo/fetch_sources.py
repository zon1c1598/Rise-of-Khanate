"""Fetch pinned open sources and extract the features needed by the atlas."""
from __future__ import annotations

import argparse
import gzip
import json
from pathlib import Path
import struct
import subprocess

import numpy as np
from shapely.geometry import LineString, box, mapping, shape

from build_world import SOURCE, sha256, write_json

DATE = "2026-12-11"
RAW = "https://raw.githubusercontent.com"
WOF = f"{RAW}/whosonfirst-data/whosonfirst-data-admin-kz/65a9c3ae2290e0deac0b0d6e8867b04f0ba9bf57"
NE = f"{RAW}/nvkelso/natural-earth-vector/f1890d9f152c896d250a77557a5751a93d494776/geojson"
OSM = f"{RAW}/Civic-Perks/civic-perks-osm-kz/d291b23f12698626d669a7a94b679e51c341cde1"
HYDRO = f"{RAW}/Kirman442/hydrorivers_v2/e32376b81aa352679a14ea33f3b19cb380e2fc5f"
RIVER_SEED = 31133  # Irtysh at 79.4687° E, 50.6021° N, upstream of the regional window.
OSM_DATE = "2026-12-09"
OSM_CREDIT = "© OpenStreetMap contributors"
WOF_ID = 85672911
NE_REGION_ID = 1159314731

UPSTREAM = {
    "wof-85672911.geojson": (f"{WOF}/data/856/729/11/85672911.geojson",
                            "df223dc941c7b4708fdc379ce91f9a499f93579ae98910a49a5c8df321692f2e", "CC0-1.0"),
    "ne_10m_admin_1_states_provinces.geojson": (f"{NE}/ne_10m_admin_1_states_provinces.geojson",
                                               "22d0e3ad85eb3e27f17cabf8ba2d50e554fbc27a87796ff891d958185da62fb5", "Public domain"),
    "ne_10m_rivers_lake_centerlines.geojson": (f"{NE}/ne_10m_rivers_lake_centerlines.geojson",
                                              "bb854a900ecbd3b408df46d5e16e3e0f974ba55993f9d8b5c26e855273c0905a", "Public domain"),
    "ne_10m_lakes.geojson": (f"{NE}/ne_10m_lakes.geojson",
                             "2d036f53dedec578001c5c30c2959ee7d4eebc1306900fa4367c49929ec8f2d9", "Public domain"),
    "ob.bin": (f"{HYDRO}/site/data/si/ob.bin",
               "249cabc735d38900768057d23b2766dd58b73bd65550b211ac300d0682822639", "CC-BY-4.0"),
    "osm-kz-cities-2.json": (f"{OSM}/cities/part-0002.json",
                            "bc8c3a6f269d36ef8b1e1ceca49dce3eeafab795970519526c09ba1b60e58446", "ODbL-1.0"),
    "osm-kz-index.json": (f"{OSM}/index.json",
                         "1fb07373a6222f70198a29c48cf4d93e75016b07a3057fe3b8784d1acfc6c1b2", "ODbL-1.0"),
}

# The settlement place node is the anchor, even when the extract also has a named area.
# Keep the IDs and short Russian UI names given in WORLD_MAP.
SITE_SELECTION = [
    ("pavlodar", 240872918, "Павлодар", "Павлодар", "Павлодар", "Столица", "V"),
    ("atameken", 534085666, "Атамекен", "Атамекен (Ленинский)", "Атамекен", "Малая крепость", "I"),
    ("aksu", 293607451, "Аксу", "Аксу", "Ақсу", "Крепость", "IV"),
    ("ekibastuz", 537561303, "Экибастуз", "Экибастуз", "Екібастұз", "Крепость", "IV"),
    ("bayanaul", 547818309, "Баянаул", "Баянаул", "Баянауыл", "Горная крепость", "III"),
    ("aktogay", 3738885099, "Актогай", "Актогай", "Ақтоғай", "Крепость", "II"),
    ("irtyshsk", 481045720, "Иртышск", "Иртышск", "Ертіс", "Крепость", "III"),
    ("zhelezinka", 451519656, "Железинка", "Железинка", "Железинка", "Крепость", "III"),
    ("terenkol", 2564683044, "Теренколь", "Теренколь (Качиры)", "Тереңкөл", "Крепость", "II"),
    ("sharbakty", 534086367, "Шарбакты", "Шарбакты (Щербакты)", "Шарбақты", "Крепость", "II"),
    ("akku", 534085540, "Акку", "Акку (Лебяжье)", "Аққулы", "Крепость", "II"),
]

LAKES = {
    1159114787: "Селетытениз",
    1159120805: "Маралды",
    1159121201: "Кызылкак",
    1159121215: "Жалаулы",
    1159121231: "Шурексор",
    1159121307: "Улькен Ажиболат",
}


def feature(geometry, properties):
    return {"type": "Feature", "geometry": geometry, "properties": properties}


def hydro_trace(file):
    """Read the HRB1 reach topology and follow the main Irtysh stem downstream."""
    payload = gzip.decompress(file.read_bytes())
    if payload[:4] != b"HRB1":
        raise ValueError("Unrecognized HydroRIVERS mirror format")
    header_size = struct.unpack_from("<I", payload, 4)[0]
    header = json.loads(payload[8:8 + header_size])
    offset = (8 + header_size + 3) & ~3
    arrays = {}
    for name, kind, length in header["arrays"]:
        dtype = np.dtype(kind).newbyteorder("<")
        if name in {"start", "x0y0", "dxy", "d"}:
            arrays[name] = np.frombuffer(payload, dtype, length, offset)
        offset += (length * dtype.itemsize + 3) & ~3

    offsets = arrays["start"]
    origins = arrays["x0y0"].reshape(-1, 2)
    deltas = arrays["dxy"].reshape(-1, 2)
    downstream = arrays["d"]
    coordinates, visited = [], set()
    reach = RIVER_SEED
    while reach >= 0:
        if reach in visited:
            raise ValueError("Cycle in HydroRIVERS reach graph")
        visited.add(reach)
        vertices = (origins[reach] + deltas[offsets[reach]:offsets[reach + 1]]).tolist()
        if coordinates and coordinates[-1] != vertices[0]:
            raise ValueError(f"Discontinuous Irtysh near upstream index {reach}")
        coordinates.extend(vertices if not coordinates else vertices[1:])
        reach = int(downstream[reach])

    scale = header["scale"]["p"]
    return LineString([(round(x * scale, 4), round(y * scale, 4)) for x, y in coordinates])


def prepare(cache, output):
    cache.mkdir(parents=True, exist_ok=True)
    raw = {}
    for filename, (url, digest, _) in UPSTREAM.items():
        local = cache / filename
        if not local.is_file():
            subprocess.run(["curl", "--fail", "--silent", "--show-error", "--location", "--retry", "2",
                            "--max-time", "120", "--output", str(local), url], check=True)
        if sha256(local) != digest:
            raise ValueError(f"Unexpected SHA-256 for {local}")
        if local.suffix in (".geojson", ".json"):
            raw[filename] = json.loads(local.read_bytes())

    wof = raw["wof-85672911.geojson"]
    assert wof["properties"]["wof:id"] == WOF_ID
    assert wof["properties"]["src:geom"] == "meso"
    write_json(output / "region.geojson", feature(wof["geometry"], {
        "id": "kz_pvl", "name": "Павлодарская область", "source_id": str(WOF_ID),
        "source_url": UPSTREAM["wof-85672911.geojson"][0], "source_date": DATE,
        "license": "CC0-1.0", "source": "Who's On First / Mesoshapes",
    }))
    ref = next(f for f in raw["ne_10m_admin_1_states_provinces.geojson"]["features"]
               if f["properties"]["ne_id"] == NE_REGION_ID)
    write_json(output / "reference_boundary.geojson", feature(ref["geometry"], {
        "id": "KZ-PAV", "source_id": str(NE_REGION_ID), "source": "Natural Earth 1:10m",
        "source_url": UPSTREAM["ne_10m_admin_1_states_provinces.geojson"][0],
    }))

    regional_shape = shape(wof["geometry"])
    reference_rivers = []
    river_file = "ne_10m_rivers_lake_centerlines.geojson"
    for item in raw[river_file]["features"]:
        props = item["properties"]
        if props["name"] in ("Ertis", "Irtysh") and regional_shape.intersects(shape(item["geometry"])):
            reference_rivers.append(feature(item["geometry"], {
                "id": "irtysh", "name": "Иртыш", "kind": "river",
                "source_id": props["dissolve"], "source_name": props["name"],
                "source_url": UPSTREAM[river_file][0],
            }))
    assert len(reference_rivers) == 1
    write_json(output / "reference_irtysh.geojson", reference_rivers[0])

    min_x, min_y, max_x, max_y = regional_shape.bounds
    crop = box(min_x - 0.15, min_y - 0.15, max_x + 0.15, max_y + 0.15)
    mainstem = hydro_trace(cache / "ob.bin").intersection(crop)
    rivers = [feature(mapping(mainstem), {
        "id": "irtysh", "name": "Иртыш", "kind": "river",
        "source_id": f"Ob HRB1 index {RIVER_SEED}; downstream chain",
        "source_name": "HydroRIVERS v1.0", "source_url": UPSTREAM["ob.bin"][0],
        "license": "CC-BY-4.0",
    })]

    lakes = []
    lake_file = "ne_10m_lakes.geojson"
    for item in raw[lake_file]["features"]:
        props = item["properties"]
        lake_id = props["ne_id"]
        if lake_id in LAKES:
            assert regional_shape.intersects(shape(item["geometry"]))
            lakes.append(feature(item["geometry"], {
                "id": f"ne_{lake_id}", "name": LAKES[lake_id], "kind": "lake",
                "source_id": str(lake_id), "source_name": props["name"],
                "source_url": UPSTREAM[lake_file][0],
            }))
    assert len(lakes) == len(LAKES)
    write_json(output / "water.geojson", {"type": "FeatureCollection", "features": rivers + lakes})

    civ = raw["osm-kz-cities-2.json"]
    assert civ["license"] == "ODbL-1.0"
    assert raw["osm-kz-index.json"]["at"].startswith(OSM_DATE)
    rows = {record[0]: record for record in civ["cities"]}
    settlements = []
    for slug, node_id, name, display_name, kk, role, rank in SITE_SELECTION:
        source_id = f"node/{node_id}"
        _, lat, lon, osm_name, kind = rows[source_id]
        properties = {
            "id": f"kz_pvl_{slug}", "name": name, "display_name": display_name, "name_kk": kk,
            "role": role, "rank": rank, "source_id": source_id, "source_kind": kind,
            "source_name": osm_name, "source_date": OSM_DATE, "retrieved": DATE,
            "source_url": f"https://www.openstreetmap.org/{source_id}",
            "snapshot_url": UPSTREAM["osm-kz-cities-2.json"][0],
        }
        settlements.append(feature({"type": "Point", "coordinates": [lon, lat]}, properties))
    write_json(output / "settlements.geojson", {"type": "FeatureCollection", "features": settlements})

    write_json(output / "sources.json", {
        "retrieved": DATE, "crs": "WGS84 (EPSG:4326; longitude, latitude)", "upstream": {
            key: {"url": url, "sha256": digest, "license": license_}
            for key, (url, digest, license_) in UPSTREAM.items()
        },
        "licensing": {
            "settlements": {"license": "ODbL-1.0", "attribution": OSM_CREDIT,
                            "url": "https://www.openstreetmap.org/copyright"},
            "region": {"license": "CC0-1.0", "attribution": "Data from Who’s On First / Mesoshapes",
                       "url": "https://github.com/whosonfirst-data/whosonfirst-data-admin-kz/blob/65a9c3ae2290e0deac0b0d6e8867b04f0ba9bf57/LICENSE.md"},
            "river": {"license": "CC-BY-4.0", "attribution": "HydroRIVERS v1.0 (Lehner & Grill, 2013); Flussströmung HRB1 encoding",
                      "url": "https://www.hydrosheds.org/products/hydrorivers"},
            "lakes_and_reference": {"license": "Public domain", "attribution": "Natural Earth 1:10m",
                                    "url": "https://www.naturalearthdata.com/about/terms-of-use/"},
        },
    })


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cache", required=True, type=Path)
    parser.add_argument("--out", default=SOURCE, type=Path)
    args = parser.parse_args()
    prepare(args.cache, args.out)
