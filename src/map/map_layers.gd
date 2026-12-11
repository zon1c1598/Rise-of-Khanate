extends Node2D

const TERRAIN := preload("res://src/map/terrain.gdshader")
const BORDER := Color("#d2b477")
const GRID := Color(0.87, 0.83, 0.64, 0.28)
const WATER := Color("#77b2c0")
const WATER_EDGE := Color("#254a52")

var world: WorldDefinition
var land_layer: Node2D
var grid_layer: Node2D
var water_layer: Node2D
var boundary_layer: Node2D
var start_layer: Node2D
var selected_cell: Dictionary = {}


func configure(data: WorldDefinition) -> void:
	world = data
	land_layer = _add_layer(&"Terrain", _draw_land)
	var material := ShaderMaterial.new()
	material.shader = TERRAIN
	land_layer.material = material
	start_layer = _add_layer(&"StartingTerritory", _draw_start)
	grid_layer = _add_layer(&"TerritoryGrid", _draw_grid)
	water_layer = _add_layer(&"Water", _draw_water)
	boundary_layer = _add_layer(&"RegionalBoundary", _draw_boundary)
	_add_layer(&"CellSelection", _draw_selected_cell)
	queue_redraw()


func set_layer(layer_id: StringName, enabled: bool) -> void:
	match layer_id:
		&"grid":
			grid_layer.visible = enabled
		&"water":
			water_layer.visible = enabled
		&"boundary":
			boundary_layer.visible = enabled
		&"start":
			start_layer.visible = enabled


func _add_layer(layer_name: StringName, draw_content: Callable) -> Node2D:
	var layer := Node2D.new()
	layer.name = layer_name
	layer.draw.connect(draw_content.bind(layer))
	add_child(layer)
	return layer


func select_cell(cell: Dictionary) -> void:
	selected_cell = cell
	get_node("CellSelection").queue_redraw()


func _draw() -> void:
	if world == null:
		return
	var interval := 50000.0 / world.meters_per_unit
	var area := world.bounds.grow(2800)
	var grid_color := Color(0.52, 0.64, 0.59, 0.11)
	for index in range(floori(area.position.x / interval), ceili(area.end.x / interval)):
		var x := index * interval
		draw_line(Vector2(x, area.position.y), Vector2(x, area.end.y), grid_color, 1)
	for index in range(floori(area.position.y / interval), ceili(area.end.y / interval)):
		var y := index * interval
		draw_line(Vector2(area.position.x, y), Vector2(area.end.x, y), grid_color, 1)


func _draw_land(layer: Node2D) -> void:
	for triangle in world.land:
		layer.draw_colored_polygon(triangle, Color.WHITE)


func _draw_water(layer: Node2D) -> void:
	for lake in world.lakes:
		for triangle: PackedVector2Array in lake["triangles"]:
			layer.draw_colored_polygon(triangle, Color("#477d86"))
		for ring: PackedVector2Array in lake["rings"]:
			layer.draw_polyline(ring, WATER, 1.0, true)
	for river in world.rivers:
		for line: PackedVector2Array in river["lines"]:
			layer.draw_polyline(line, WATER_EDGE, 5.0, true)
			layer.draw_polyline(line, WATER, 2.5, true)


func _draw_grid(layer: Node2D) -> void:
	for cell in world.cells:
		for ring: PackedVector2Array in cell["polygons"]:
			layer.draw_polyline(ring, GRID, 0.85, true)


func _draw_start(layer: Node2D) -> void:
	for id in world.start_ids:
		var cell: Dictionary = world.cells_by_id[id]
		for triangle: PackedVector2Array in cell["triangles"]:
			layer.draw_colored_polygon(triangle, Color(0.16, 0.56, 0.58, 0.52))
		for ring: PackedVector2Array in cell["polygons"]:
			layer.draw_polyline(ring, Color(0.46, 0.78, 0.75, 0.62), 1.3, true)


func _draw_boundary(layer: Node2D) -> void:
	for ring in world.borders:
		layer.draw_polyline(ring, Color(0, 0, 0, 0.45), 6.0, true)
		layer.draw_polyline(ring, BORDER, 2.0, true)


func _draw_selected_cell(layer: Node2D) -> void:
	if selected_cell.is_empty():
		return
	for ring: PackedVector2Array in selected_cell["polygons"]:
		layer.draw_polyline(ring, Color("#edcf8b"), 2.3, true)
