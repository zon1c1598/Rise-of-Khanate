// Emit only the geography and rule values the Worker needs. No geometry is sent to the isolate.
import {readFileSync, writeFileSync} from "node:fs";
const read = path => JSON.parse(readFileSync(new URL("../../../" + path, import.meta.url), "utf8"));
function economy(version) {
  const current = read("data/economy/v" + version + ".json");
  return current.inherits ? {...economy(current.inherits), ...current} : current;
}
const {cells, start_ids: core} = read("data/world/cells.json");
const {settlements: cities} = read("data/world/geography.json");
const construction = read("data/construction/v2.json");
const capital = cities.find(city => city.id === construction.capital);
const f = Math.fround;
// Godot Standard uses float32 Vector2 points and distances.
const distance = ({center}) => {
  const [x, y] = center.map((value, i) => f(f(value) - f(capital.position[i])));
  return f(f(x*x) + f(y*y));
};
cells.sort((a,b) => distance(a) - distance(b) || (a.id < b.id ? -1 : 1));
const {caps, opening, capture, convoy, nutrition_daily, strength_weekly, cardio_weekly, passive_weekly, fortresses, building_provisions} = economy(8);
const pack = {map: read("data/world/manifest.json").map_version, core:core.sort(), capital:capital.cell_id,
  cells: cells.map(({id, neighbor_ids, claimable}) => [id, neighbor_ids, claimable]),
  cities: cities.map(({id, cell_id, rank}) => [id, cell_id, rank]), construction,
  economy:{caps, opening, capture, convoy, nutrition_daily, strength_weekly, cardio_weekly, passive_weekly, fortresses, building_provisions}};
const output = JSON.stringify(pack) + "\n";
const path = new URL("../src/inline-data.json", import.meta.url);
if (process.argv.includes("--check")) {
  if (readFileSync(path, "utf8") !== output) throw Error("Worker rule pack must be regenerated");
} else writeFileSync(path, output);
