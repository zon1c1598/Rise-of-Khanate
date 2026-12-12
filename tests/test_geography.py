"""Automated geography checks for the published atlas snapshot."""
from __future__ import annotations

import hashlib
import json
from pathlib import Path
import sys
import tempfile
import unittest

import shapely as sh
from shapely.geometry import Point, Polygon, shape

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools/geo"))
import build_world as atlas

DATA = atlas.ROOT / "data"


def load_file(relative_path):
    return json.loads((DATA / relative_path).read_bytes())


def connected(start, graph, allowed):
    seen = {start}
    frontier = [start]
    while frontier:
        for neighbor in graph[frontier.pop()]:
            if neighbor in allowed and neighbor not in seen:
                seen.add(neighbor)
                frontier.append(neighbor)
    return seen


class GeographyTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.manifest = load_file("world/manifest.json")
        cls.geography = load_file("world/geography.json")
        cls.world = load_file("world/cells.json")
        cls.region, cls.rivers, cls.lakes, cls.source_sites = atlas.prepared_geography()
        cls.water = sh.union_all([g for _, g in cls.lakes])
        cls.sites = {c["id"]: c for c in cls.geography["settlements"]}
        cls.cells = {c["id"]: c for c in cls.world["cells"]}
        cls.graph = {id_: c["neighbor_ids"] for id_, c in cls.cells.items()}
        cls.rendered_cells = {}
        for id_, cell in cls.cells.items():
            cls.rendered_cells[id_] = sh.union_all([Polygon(t) for t in cell["triangles"]])

    def test_exact_counts_and_unique_ids(self):
        self.assertEqual(len(self.world["cells"]), 160)
        self.assertEqual(len(self.cells), 160)
        self.assertEqual(len(self.geography["settlements"]), 11)
        self.assertEqual(len(self.sites), 11)
        self.assertEqual(len({site["source_id"] for site in self.sites.values()}), 11)
        self.assertEqual(len({site["cell_id"] for site in self.sites.values()}), 11)

    def test_identifiers_and_capital_only_start(self):
        ids = "\n".join(sorted(self.cells)).encode()
        self.assertEqual(hashlib.sha256(ids).hexdigest(),
                         "0f6fd26cdc8084d2c81c8d198ee046bf180603c3c42810329d8f4fd1fc0410c0")
        starting_fortresses = {
            self.cells[id_]["settlement_id"] for id_ in self.world["start_ids"]
            if self.cells[id_]["settlement_id"] is not None
        }
        self.assertEqual(starting_fortresses, {atlas.CAPITAL})
        for slug in ("atameken", "aksu"):
            self.assertNotIn(self.sites[f"kz_pvl_{slug}"]["cell_id"], self.world["start_ids"])

    def test_demo_states_are_connected_with_a_visible_outline(self):
        for count in (5, 40, 80, 160):
            owned = set(self.world["expansion_order"][:count])
            self.assertEqual(len(owned), count)
            self.assertEqual(connected(self.world["start_ids"][0], self.graph, owned), owned)
            self.assertTrue(self.world["preview_boundaries"][str(count)])
        self.assertLessEqual({site["cell_id"] for site in self.sites.values()}, set(self.world["expansion_order"]))

    def test_local_water_references_maintain_source_positions(self):
        local = load_file("geo/source/bayanaul_lakes.geojson")["features"]
        output = {item["id"]: item for item in self.geography["lake_references"]}
        self.assertEqual({item["name"] for item in output.values()}, {"Жасыбай", "Сабындыколь", "Торайгыр"})
        self.assertEqual(len(local), 3)
        for feature in local:
            point = atlas.project(shape(feature["geometry"]))
            self.assertTrue(self.region.covers(point))
            props = feature["properties"]
            self.assertEqual(output[props["id"]]["anchor"], atlas.to_world(*point.coords[0]))
            self.assertEqual(output[props["id"]]["source_id"], props["source_id"])

    def test_main_roads_and_crossings(self):
        roads = load_file("geo/roads.geojson")["features"]
        self.assertEqual(len(roads), 41)
        self.assertEqual(len({road["properties"]["id"] for road in roads}), len(roads))
        lines = [atlas.project(shape(road["geometry"])) for road in roads]
        self.assertTrue(all(line.length > 0 and self.region.buffer(0.01).covers(line) for line in lines))
        network = sh.union_all(lines)
        for slug in ("pavlodar", "ekibastuz", "bayanaul", "aksu", "irtyshsk", "sharbakty"):
            city = self.sites[f"kz_pvl_{slug}"]
            point = Point(atlas.FORWARD.transform(city["longitude"], city["latitude"]))
            self.assertLess(network.distance(point), 15_000)
        crossing = self.geography["crossings"]
        self.assertEqual(len(crossing), self.manifest["counts"]["drawn_crossings"])
        self.assertTrue(crossing)

    def test_source_coordinates_preserved_and_inside_assigned_cell(self):
        for record in self.source_sites:
            id_ = record["properties"]["id"]
            site = self.sites[id_]
            cell = self.cells[site["cell_id"]]
            lon, lat = record["geometry"]["coordinates"]
            self.assertEqual((site["longitude"], site["latitude"]), (lon, lat))
            self.assertEqual(site["position"], atlas.to_world(*atlas.FORWARD.transform(lon, lat)))
            self.assertEqual(cell["settlement_id"], id_)
            self.assertTrue(self.rendered_cells[cell["id"]].covers(Point(site["position"])))
            self.assertTrue(self.region.covers(atlas.project(shape(record["geometry"]))))

    def test_same_named_places_and_capital_cluster(self):
        expected = {
            "atameken": (76.78, 76.80, 52.25, 52.27),
            "aksu": (76.92, 76.95, 52.02, 52.05),
            "aktogay": (75.96, 76.00, 53.00, 53.02),
            "terenkol": (76.08, 76.12, 53.05, 53.08),
            "sharbakty": (78.14, 78.18, 52.47, 52.51),
            "akku": (77.76, 77.81, 51.45, 51.48),
        }
        for slug, (west, east, south, north) in expected.items():
            site = self.sites[f"kz_pvl_{slug}"]
            self.assertLess(west, site["longitude"])
            self.assertLess(site["longitude"], east)
            self.assertLess(south, site["latitude"])
            self.assertLess(site["latitude"], north)
        capital, atameken = (self.sites[f"kz_pvl_{slug}"] for slug in ("pavlodar", "atameken"))
        self.assertLess(Point(capital["position"]).distance(Point(atameken["position"])) * atlas.METERS_PER_UNIT, 12_000)
        self.assertIn(atameken["cell_id"], self.graph[capital["cell_id"]])

    def test_cells_cover_land_excluding_water(self):
        projected = self.region.difference(self.water)
        region_world = sh.transform(projected, lambda x: x * [1 / atlas.METERS_PER_UNIT, -1 / atlas.METERS_PER_UNIT])
        merged = sh.union_all(list(self.rendered_cells.values()))
        discrepancy = merged.symmetric_difference(region_world).area * atlas.METERS_PER_UNIT ** 2
        self.assertLess(discrepancy / projected.area, 1e-7)
        self.assertLess(sum(c.area for c in self.rendered_cells.values()) - merged.area, 0.01)
        self.assertTrue(all(c.is_valid and c.area > 0 for c in self.rendered_cells.values()))

    def test_links_have_shared_edge_and_are_symmetric(self):
        for id_, neighbors in self.graph.items():
            self.assertEqual(len(neighbors), len(set(neighbors)))
            self.assertNotIn(id_, neighbors)
            for other in neighbors:
                self.assertIn(id_, self.graph[other])
                shared_edge = sh.intersection(
                    self.rendered_cells[id_].boundary, self.rendered_cells[other].boundary,
                    grid_size=0.00005,
                )
                self.assertGreaterEqual(shared_edge.length * atlas.METERS_PER_UNIT, 24.9)

    def test_start_and_expansion_graph(self):
        start = self.world["start_ids"]
        order = self.world["expansion_order"]
        capital = self.sites[atlas.CAPITAL]["cell_id"]
        self.assertEqual(len(set(start)), 5)
        self.assertEqual(start, order[:5])
        self.assertEqual(set(start), {c["id"] for c in self.cells.values() if c["is_start"]})
        self.assertEqual(connected(capital, self.graph, set(start)), set(start))
        self.assertEqual(connected(capital, self.graph, set(self.cells)), set(self.cells))
        self.assertEqual((len(order), order[0], set(order)), (160, capital, set(self.cells)))
        claimed = {capital}
        for id_ in order[1:]:
            self.assertTrue(claimed.intersection(self.graph[id_]))
            claimed.add(id_)

    def test_crossings(self):
        count = 0
        graph = {key: c["river_crossing_ids"] for key, c in self.cells.items()}
        for key, ids in graph.items():
            self.assertTrue(set(ids) <= set(self.graph[key]))
            for other in ids:
                self.assertIn(key, graph[other])
            count += len(ids)
        self.assertGreaterEqual(count // 2, 10)
        self.assertEqual(count // 2, self.manifest["counts"]["river_links"])

    def test_hydrography_and_reference_boundary(self):
        self.assertEqual(len(self.rivers), 1)
        self.assertEqual(len(self.lakes), 6)
        river = self.rivers[0][1]
        self.assertTrue(river.is_valid)
        self.assertTrue(self.region.buffer(0.01).covers(river))
        self.assertGreater(river.length, 550_000)
        self.assertLess(river.length, 650_000)
        for _, water in self.lakes:
            self.assertTrue(self.region.buffer(0.01).covers(water))
            self.assertTrue(water.is_valid and water.area > 0)
        for slug in ("pavlodar", "zhelezinka", "irtyshsk", "terenkol", "aktogay", "aksu"):
            site = self.sites[f"kz_pvl_{slug}"]
            point = Point(atlas.FORWARD.transform(site["longitude"], site["latitude"]))
            self.assertLess(river.distance(point), 4_000)
            self.assertGreater(river.distance(point), 300)
        reference = atlas.project(shape(load_file("geo/source/reference_boundary.geojson")["geometry"]))
        self.assertGreater(self.region.intersection(reference).area / self.region.union(reference).area, 0.96)

    def test_projection_round_trip_and_published_checksums(self):
        for site in self.sites.values():
            x, y = site["position"]
            lon, lat = atlas.INVERSE.transform(x * atlas.METERS_PER_UNIT, -y * atlas.METERS_PER_UNIT)
            self.assertAlmostEqual(lon, site["longitude"], places=7)
            self.assertAlmostEqual(lat, site["latitude"], places=7)
        for key in ("sources", "generated_sha256"):
            for path, expected in self.manifest[key].items():
                self.assertEqual(atlas.sha256(DATA / path), expected)

    def test_byte_for_byte_offline_rebuild(self):
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory)
            atlas.build(output, self.manifest["grid"]["radius_m"])
            for filename in sorted(self.manifest["generated_sha256"].keys() | {"world/manifest.json"}):
                with self.subTest(filename=filename):
                    self.assertEqual((output / filename).read_bytes(), (DATA / filename).read_bytes())


if __name__ == "__main__":
    unittest.main(verbosity=2)
