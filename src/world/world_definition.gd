class_name WorldDefinition
extends RefCounted
## Read-only map data. The atlas keeps its selection and layer state separately.

const DATA_ROOT := "res://data/world/"

var manifest: Dictionary
var bounds: Rect2
var land: Array[PackedVector2Array] = []
var borders: Array[PackedVector2Array] = []
var rivers: Array[Dictionary] = []
var lakes: Array[Dictionary] = []
var lake_references: Array[Dictionary] = []
var roads: Array[Dictionary] = []
var crossings: Array[Dictionary] = []
var preview_boundaries: Dictionary = {}
var cities: Array[Dictionary] = []
var cells: Array[Dictionary] = []
var cities_by_id: Dictionary = {}
var cells_by_id: Dictionary = {}
var start_ids: Array[String] = []
var expansion_order: Array[String] = []
var territory_edges: Array[Dictionary] = []
var perimeter_cells: Dictionary = {}
var meters_per_unit: float


func load_map() -> bool:
	manifest = _read_object("manifest.json")
	var geography := _read_object("geography.json")
	var territory := _read_object("cells.json")
	if manifest.get("schema_version") != 1 or geography.is_empty() or territory.is_empty():
		push_error("Missing or incompatible atlas data. See docs/STAGE_01_RESULTS.md.")
		return false

	var box: Array = manifest["world_bounds"]
	bounds = Rect2(box[0], box[1], box[2], box[3])
	meters_per_unit = manifest["projection"]["meters_per_world_unit"]
	for polygon in geography["land_triangles"]:
		land.append(points(polygon))
	for ring in geography["border_rings"]:
		borders.append(points(ring))
	for river in geography["rivers"]:
		rivers.append({
			"name": river["name"], "lines": _paths(river["lines"]), "anchors": points(river["anchors"]),
		})
	for lake in geography["lakes"]:
		lakes.append({
			"name": lake["name"], "triangles": _paths(lake["triangles"]),
			"rings": _paths(lake["rings"]), "anchor": point(lake["anchor"]),
		})
	for reference in geography["lake_references"]:
		lake_references.append({"name": reference["name"], "anchor": point(reference["anchor"]),
			"anchor_kind": reference["anchor_kind"]})
	for road in geography["roads"]:
		roads.append({"rank": road["rank"], "lines": _paths(road["lines"])})
	for crossing in geography["crossings"]:
		crossings.append({"position": point(crossing["position"]), "heading": crossing["heading"]})
	for count in territory["preview_boundaries"]:
		preview_boundaries[int(count)] = _paths(territory["preview_boundaries"][count])
	for record in geography["settlements"]:
		var city: Dictionary = record.duplicate()
		city["position"] = point(record["position"])
		cities.append(city)
		cities_by_id[city["id"]] = city
	for record in territory["cells"]:
		var cell: Dictionary = record.duplicate()
		cell["position"] = point(record["center"])
		cell["polygons"] = _paths(record["polygons"])
		cell["triangles"] = _paths(record["triangles"])
		cells.append(cell)
		cells_by_id[cell["id"]] = cell
	start_ids.assign(territory["start_ids"])
	expansion_order.assign(territory["expansion_order"])
	var topology := FileAccess.open("res://data/territory/topology.json", FileAccess.READ)
	if topology == null:
		return false
	var compiled: Variant = JSON.parse_string(topology.get_as_text())
	if not compiled is Dictionary or compiled.get("map_version") != manifest["map_version"]:
		return false
	for id: String in compiled["perimeter"]:
		perimeter_cells[id] = true
	for edge: Array in compiled["edges"]:
		territory_edges.append({"inside": edge[0], "outside": edge[1], "paths": _paths(edge[2])})
	return true


func city_at(world_position: Vector2, radius: float) -> Dictionary:
	var nearest: Dictionary = {}
	var limit := radius * radius
	for city in cities:
		var distance := world_position.distance_squared_to(city["position"])
		if distance <= limit:
			nearest = city
			limit = distance
	return nearest


func cell_at(world_position: Vector2) -> Dictionary:
	for cell in cells:
		for triangle: PackedVector2Array in cell["triangles"]:
			if Geometry2D.is_point_in_polygon(world_position, triangle):
				return cell
	return {}


static func point(raw: Array) -> Vector2:
	return Vector2(raw[0], raw[1])


static func points(raw: Array) -> PackedVector2Array:
	var result := PackedVector2Array()
	result.resize(raw.size())
	for index in raw.size():
		result[index] = point(raw[index])
	return result


static func _paths(raw: Array) -> Array[PackedVector2Array]:
	var result: Array[PackedVector2Array] = []
	for path in raw:
		result.append(points(path))
	return result


static func _read_object(path: String) -> Dictionary:
	var file := FileAccess.open(DATA_ROOT + path, FileAccess.READ)
	if file == null:
		return {}
	var parser := JSON.new()
	if parser.parse(file.get_as_text()) != OK or not parser.data is Dictionary:
		push_error("Invalid world JSON: " + path)
		return {}
	return parser.data
