extends Node2D

const WATER_TEXTURE := preload("res://src/map/water.gdshader")
const BRIDGE := preload("res://assets/stage02/map/bridge.png")
const WATER_PALETTE := [
	Color("#504d32"), Color("#8a8a56"), Color("#469591"),
	Color("#2d7a91"), Color("#348ba0"), Color("#53a6a4"), Color("#9c9e61"),
]
const RIVER_BANDS := [-1.18, -1.0, -0.72, 0.03, 0.65, 0.89, 1.14]
const ROAD_BANDS := [-1.0, -0.83, -0.50, -0.29, 0.0, 0.29, 0.50, 0.83, 1.0]
const ROAD_PALETTE := [
	Color(0.24, 0.21, 0.14, 0), Color(0.24, 0.21, 0.14, 0.73), Color(0.35, 0.25, 0.14, 0.78),
	Color(0.86, 0.69, 0.43, 0.87), Color(0.94, 0.80, 0.52, 0.94),
	Color(0.86, 0.69, 0.43, 0.87), Color(0.35, 0.25, 0.14, 0.78),
	Color(0.24, 0.21, 0.14, 0.73), Color(0.24, 0.21, 0.14, 0),
]

var world: WorldDefinition
var campaign: CampaignVisual
var scenery: SceneryTiles
var surroundings: Dictionary = {}
var grid_layer: Node2D
var water_layer: Node2D
var boundary_layer: Node2D
var start_layer: Node2D
var road_layer: Node2D
var selection_layer: Node2D
var selected_cell: Dictionary = {}
var selection_visible := true
var _river_mesh: ArrayMesh
var _water_material: ShaderMaterial
var _river_flow := 0.0
var _lake_mesh: ArrayMesh
var _road_mesh: ArrayMesh
var _context_dashes := PackedVector2Array()
var _cell_meshes: Dictionary = {}
var _owned_mesh: ArrayMesh
var _common_mesh: ArrayMesh
var _recent_mesh: ArrayMesh
var _final_outline: Array[PackedVector2Array] = []
var _previous_outline: Array[PackedVector2Array] = []
var _plan_layer: Node2D
var _plan_ids: Array = []
var _plan_affordable := false


func configure(data: WorldDefinition, presentation: CampaignVisual) -> void:
	world = data
	campaign = presentation
	_build_meshes()
	scenery = SceneryTiles.new()
	scenery.name = &"Scenery"
	add_child(scenery)
	if not scenery.configure():
		push_error("Missing baked landscape tile index")
	var context := FileAccess.open("res://data/visual/surroundings.json", FileAccess.READ)
	if context != null:
		surroundings = JSON.parse_string(context.get_as_text())
	_prepare_context_dashes()
	_add_layer(&"ContextBoundaries", _draw_context)
	start_layer = _add_layer(&"CampaignTerritory", _draw_territory)
	_plan_layer = _add_layer(&"ExpansionPreview", _draw_plan)
	grid_layer = _add_layer(&"TerritoryGrid", _draw_grid)
	grid_layer.visible = false
	water_layer = _add_layer(&"Water", _draw_water)
	_water_material = ShaderMaterial.new()
	_water_material.shader = WATER_TEXTURE
	water_layer.material = _water_material
	road_layer = _add_layer(&"RoadsAndCrossings", _draw_roads)
	boundary_layer = _add_layer(&"RegionalBoundary", _draw_boundary)
	selection_layer = _add_layer(&"CellSelection", _draw_selected_cell)
	campaign.animation_changed.connect(start_layer.queue_redraw)
	campaign.changed.connect(_update_territory)
	_update_territory(campaign.count, campaign.count)


func set_layer(layer_id: StringName, enabled: bool) -> void:
	match layer_id:
		&"grid":
			grid_layer.visible = enabled
		&"water":
			water_layer.visible = enabled
			road_layer.queue_redraw()
		&"boundary":
			boundary_layer.visible = enabled
		&"start":
			start_layer.visible = enabled
			_plan_layer.visible = enabled
		&"roads":
			road_layer.visible = enabled


func _add_layer(layer_name: StringName, draw_content: Callable) -> Node2D:
	var layer := Node2D.new()
	layer.name = layer_name
	layer.draw.connect(draw_content.bind(layer))
	add_child(layer)
	return layer


func select_cell(cell: Dictionary, show_outline: bool = true) -> void:
	selected_cell = cell
	selection_visible = show_outline
	selection_layer.queue_redraw()


func update_water_motion(relative_zoom: float, reduced_motion: bool) -> void:
	var amount := 0.58 if relative_zoom >= 1.50 and not reduced_motion else 0.0
	if not is_equal_approx(_river_flow, amount):
		_river_flow = amount
		_water_material.set_shader_parameter("flow_amount", amount)


func _prepare_context_dashes() -> void:
	for path in surroundings.get("lines", []):
		var line := WorldDefinition.points(path)
		for index in range(1, line.size()):
			var start := line[index - 1]
			var end := line[index]
			var direction := start.direction_to(end)
			var length := start.distance_to(end)
			for distance in range(0, ceili(length), 16):
				_context_dashes.append(start + direction * distance)
				_context_dashes.append(start + direction * minf(distance + 8, length))


func _draw_context(layer: Node2D) -> void:
	if not _context_dashes.is_empty():
		layer.draw_multiline(_context_dashes, Color(0.78, 0.72, 0.53, 0.31), 1.35, true)


func _build_meshes() -> void:
	_river_mesh = _make_route_mesh(true)
	_road_mesh = _make_route_mesh(false)
	var lake_triangles := []
	for lake in world.lakes:
		lake_triangles.append_array(lake["triangles"])
	_lake_mesh = _triangles_mesh(lake_triangles)

	for cell: Dictionary in world.cells:
		_cell_meshes[cell["id"]] = _triangles_mesh(cell["triangles"])


func _triangles_mesh(triangles: Array) -> ArrayMesh:
	var vertices := PackedVector2Array()
	for triangle: PackedVector2Array in triangles:
		vertices.append_array(triangle)
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return mesh


func _make_route_mesh(river: bool) -> ArrayMesh:
	var vertices := PackedVector2Array()
	var pigments := PackedColorArray()
	var indices := PackedInt32Array()
	var routes := world.rivers if river else world.roads
	for route in routes:
		var width := 0.0 if river else (1.92 if int(route["rank"]) > 5 else 2.48)
		for line: PackedVector2Array in route["lines"]:
			_append_route_strip(line, width, vertices, pigments, indices)
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_COLOR] = pigments
	arrays[Mesh.ARRAY_INDEX] = indices
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return mesh


func _append_route_strip(line: PackedVector2Array, width: float, vertices: PackedVector2Array,
		pigments: PackedColorArray, indices: PackedInt32Array) -> void:
	var river := is_zero_approx(width)
	var lateral := RIVER_BANDS if river else ROAD_BANDS
	var palette := WATER_PALETTE if river else ROAD_PALETTE
	var bands := lateral.size()
	var bank_span := 2 if river else 1
	var base := vertices.size()
	for index in line.size():
		var point := line[index]
		var before := line[maxi(0, index - bank_span)]
		var after := line[mini(line.size() - 1, index + bank_span)]
		var normal := before.direction_to(after).orthogonal()
		var half_width := width
		if river:
			half_width = 2.65 + 0.56 * sin(point.x * 0.024 + point.y * 0.013)
			half_width += 0.31 * sin(point.y * 0.091 - point.x * 0.043)
		for band in bands:
			vertices.append(point + normal * half_width * lateral[band])
			pigments.append(palette[band])
		if index == 0:
			continue
		var right := base + index * bands
		var left := right - bands
		for band in bands - 1:
			var a := left + band
			var b := right + band
			indices.append_array(PackedInt32Array([a, b, b + 1, a, b + 1, a + 1]))


func _draw_water(layer: Node2D) -> void:
	for lake in world.lakes:
		for ring: PackedVector2Array in lake["rings"]:
			layer.draw_polyline(ring, Color("#3d442b"), 3.9, true)
			layer.draw_polyline(ring, Color("#8e9363"), 2.7, true)
	layer.draw_mesh(_lake_mesh, null, Transform2D.IDENTITY, Color("#2f7486"))
	for lake in world.lakes:
		for ring: PackedVector2Array in lake["rings"]:
			layer.draw_polyline(ring, Color("#83b5a2"), 1.05, true)
	layer.draw_mesh(_river_mesh, null)


func _draw_roads(layer: Node2D) -> void:
	layer.draw_mesh(_road_mesh, null)
	if water_layer.visible:
		for crossing in world.crossings:
			layer.draw_set_transform(crossing["position"], clampf(float(crossing["heading"]) * 0.25, -0.50, 0.5))
			layer.draw_texture_rect(BRIDGE, Rect2(-13, -9, 26, 17), false)
		layer.draw_set_transform(Vector2.ZERO)


func _draw_grid(layer: Node2D) -> void:
	for cell in world.cells:
		for ring: PackedVector2Array in cell["polygons"]:
			layer.draw_polyline(ring, Color(0.97, 0.91, 0.67, 0.31), 1.0, true)


func show_plan(ids: Array, affordable: bool) -> void:
	_plan_ids = ids.duplicate()
	_plan_affordable = affordable
	_plan_layer.queue_redraw()


func _draw_plan(layer: Node2D) -> void:
	var edge := Color("#f4d58c") if _plan_affordable else Color("#c6977d")
	for id: String in _plan_ids:
		layer.draw_mesh(_cell_meshes[id], null, Transform2D.IDENTITY, Color(edge, 0.24))
		for ring: PackedVector2Array in world.cells_by_id[id]["polygons"]:
			layer.draw_polyline(ring, Color(edge, 0.28), 8.0, true)
			layer.draw_polyline(ring, edge, 2.25, true)


func _update_territory(previous: int, target: int) -> void:
	_owned_mesh = _mesh_for(campaign.owned.keys())
	_final_outline = _outline(campaign.owned)
	_common_mesh = _mesh_for(campaign.common.keys()) if campaign.animating() else null
	_previous_outline = _outline(campaign.before) if campaign.animating() else _final_outline
	_recent_mesh = _mesh_for(campaign.difference) if target > previous and not campaign.reduced_motion else null
	start_layer.queue_redraw()


func _mesh_for(ids: Array) -> ArrayMesh:
	if ids.is_empty():
		return null
	var triangles := []
	for id: String in ids:
		triangles.append_array(world.cells_by_id[id]["triangles"])
	return _triangles_mesh(triangles)


func _outline(holdings: Dictionary) -> Array[PackedVector2Array]:
	if campaign is CampaignPreview:
		return world.preview_boundaries[holdings.size()]
	var paths: Array[PackedVector2Array] = []
	for edge in world.territory_edges:
		if holdings.has(edge["inside"]) != holdings.has(edge["outside"]):
			paths.append_array(edge["paths"])
	return paths


func _draw_territory(layer: Node2D) -> void:
	var blend := smoothstep(0.0, 1.0, campaign.progress())
	var fill := Color(0.06, 0.49, 0.48, 0.35)
	if not campaign.animating():
		if _owned_mesh != null:
			layer.draw_mesh(_owned_mesh, null, Transform2D.IDENTITY, fill)
		if campaign.showing_recent() and _recent_mesh != null:
			layer.draw_mesh(_recent_mesh, null, Transform2D.IDENTITY, Color(1.0, 0.69, 0.23, campaign.recent_intensity() * 0.25))
		_draw_owned_border(layer, _final_outline, 1.0)
		return

	var acquired := campaign.count > campaign.previous_count
	if _common_mesh != null:
		layer.draw_mesh(_common_mesh, null, Transform2D.IDENTITY, fill)
	for id in campaign.difference:
		var phase := campaign.phase_for(id)
		var coverage := phase if acquired else 1.0 - phase
		var tint := Color(fill, fill.a * coverage)
		var flash := sin(phase * PI)
		var edge := Color(1.0, 0.78, 0.34, flash * 0.92) if acquired else Color(0.92, 0.37, 0.24, flash * 0.88)
		tint = tint.lerp(edge, flash * 0.56)
		if flash > 0.025:
			for ring: PackedVector2Array in world.cells_by_id[id]["polygons"]:
				layer.draw_polyline(ring, Color(edge, edge.a * 0.26), 6.0, true)
				layer.draw_polyline(ring, edge, 2.1, true)
		if tint.a > 0.003:
			layer.draw_mesh(_cell_meshes[id], null, Transform2D.IDENTITY, tint)
	_draw_owned_border(layer, _previous_outline, 1.0 - blend)
	_draw_owned_border(layer, _final_outline, blend)


func _draw_owned_border(layer: Node2D, paths: Array[PackedVector2Array], alpha: float) -> void:
	for ring in paths:
		layer.draw_polyline(ring, Color(0.98, 0.62, 0.20, alpha * 0.26), 10, true)
		layer.draw_polyline(ring, Color(0.33, 0.18, 0.06, alpha * 0.87), 5.5, true)
		layer.draw_polyline(ring, Color(1.00, 0.79, 0.35, alpha), 2.7, true)


func _draw_boundary(layer: Node2D) -> void:
	for ring in world.borders:
		layer.draw_polyline(ring, Color(0.08, 0.12, 0.07, 0.78), 7.5, true)
		layer.draw_polyline(ring, Color("#8b6738"), 4.0, true)
		layer.draw_polyline(ring, Color("#dac286"), 1.9, true)


func _draw_selected_cell(layer: Node2D) -> void:
	if not selection_visible or selected_cell.is_empty():
		return
	for ring: PackedVector2Array in selected_cell["polygons"]:
		layer.draw_polyline(ring, Color(0.99, 0.85, 0.43, 0.30), 6, true)
		layer.draw_polyline(ring, Color("#fbd58a"), 2.25, true)
