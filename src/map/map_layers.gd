extends Node2D

const TERRAIN := preload("res://src/map/terrain.gdshader")
const WATER_TEXTURE := preload("res://src/map/water.gdshader")
const GROUND := preload("res://assets/stage02/map/steppe.webp")
const TERRAIN_SPRITES := {
	"granite": preload("res://assets/stage02/map/granite.png"),
	"hills": preload("res://assets/stage02/map/hills.png"),
	"ridge": preload("res://assets/stage02/map/ridge.png"),
	"pinewood": preload("res://assets/stage02/map/pinewood.png"),
	"grove": preload("res://assets/stage02/map/grove.png"),
	"tree": preload("res://assets/stage02/map/tree.png"),
	"brush": preload("res://assets/stage02/map/brush.png"),
	"pines": preload("res://assets/stage02/map/pines.png"),
	"bridge": preload("res://assets/stage02/map/bridge.png"),
}

var world: WorldDefinition
var campaign: CampaignPreview
var land_layer: Node2D
var grid_layer: Node2D
var water_layer: Node2D
var boundary_layer: Node2D
var start_layer: Node2D
var road_layer: Node2D
var selection_layer: Node2D
var selected_cell: Dictionary = {}
var selection_visible := true
var _decorations: Array[Dictionary] = []
var _land_mesh: ArrayMesh
var _lake_mesh: ArrayMesh
var _cell_meshes: Dictionary = {}
var _snapshot_meshes: Dictionary = {}


func configure(data: WorldDefinition, preview: CampaignPreview) -> void:
	world = data
	campaign = preview
	_build_decorations()
	_build_meshes()
	var surroundings := _add_layer(&"SurroundingSteppe", _draw_surroundings)
	surroundings.material = _terrain_material(true)
	land_layer = _add_layer(&"PaintedSteppe", _draw_land)
	land_layer.material = _terrain_material(false)
	_add_layer(&"ReliefAndVegetation", _draw_decorations)
	start_layer = _add_layer(&"CampaignTerritory", _draw_territory)
	grid_layer = _add_layer(&"TerritoryGrid", _draw_grid)
	grid_layer.visible = false
	water_layer = _add_layer(&"Water", _draw_water)
	var water_material := ShaderMaterial.new()
	water_material.shader = WATER_TEXTURE
	water_layer.material = water_material
	road_layer = _add_layer(&"RoadsAndCrossings", _draw_roads)
	boundary_layer = _add_layer(&"RegionalBoundary", _draw_boundary)
	selection_layer = _add_layer(&"CellSelection", _draw_selected_cell)
	campaign.animation_changed.connect(start_layer.queue_redraw)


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
		&"roads":
			road_layer.visible = enabled


func _add_layer(layer_name: StringName, draw_content: Callable) -> Node2D:
	var layer := Node2D.new()
	layer.name = layer_name
	layer.draw.connect(draw_content.bind(layer))
	add_child(layer)
	return layer


func _terrain_material(surroundings: bool) -> ShaderMaterial:
	var material := ShaderMaterial.new()
	material.shader = TERRAIN
	material.set_shader_parameter("ground", GROUND)
	material.set_shader_parameter("surroundings", surroundings)
	return material


func select_cell(cell: Dictionary, show_outline: bool = true) -> void:
	selected_cell = cell
	selection_visible = show_outline
	selection_layer.queue_redraw()


func _draw_surroundings(layer: Node2D) -> void:
	layer.draw_rect(world.bounds.grow(2000), Color.WHITE)


func _draw_land(layer: Node2D) -> void:
	layer.draw_mesh(_land_mesh, null)


func _build_meshes() -> void:
	_land_mesh = _triangles_mesh(world.land)
	var lake_triangles := []
	for lake in world.lakes:
		lake_triangles.append_array(lake["triangles"])
	_lake_mesh = _triangles_mesh(lake_triangles)

	var acquired := []
	for index in world.expansion_order.size():
		var id := world.expansion_order[index]
		var triangles: Array = world.cells_by_id[id]["triangles"]
		_cell_meshes[id] = _triangles_mesh(triangles)
		acquired.append_array(triangles)
		if index + 1 in CampaignPreview.STATES:
			_snapshot_meshes[index + 1] = _triangles_mesh(acquired)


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


func _build_decorations() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 24502
	var mountains: Vector2 = world.cities_by_id["kz_pvl_bayanaul"]["position"]
	var groves := ["pinewood", "grove", "tree", "brush", "pines"]
	# Clusters provide foreground/background rhythm and keep the southeast visibly open.
	for index in 760:
		var at := world.bounds.position + Vector2(rng.randf(), rng.randf()) * world.bounds.size
		var near_mountains := at.distance_to(mountains + Vector2(-24, -13)) < 125
		var density := 0.46 + 0.25 * sin(at.x * 0.014 - at.y * 0.021) + 0.12 * sin(at.y * 0.026)
		if not near_mountains and rng.randf() > density:
			continue
		if not world.bounds.has_point(at) or world.city_at(at, 19).size() > 0:
			continue
		if world.cell_at(at).is_empty():
			continue
		if _near_river(at, 7.0):
			continue
		var name: String = groves[rng.randi_range(0, groves.size() - 1)]
		var size := rng.randf_range(16.0, 43.0) if near_mountains else rng.randf_range(11.0, 35.0)
		_decorations.append({"position": at, "sprite": name, "size": size,
			"color": Color(0.80, 0.85, 0.74, rng.randf_range(0.73, 0.94))})

	var ridges := [
		[Vector2(-57, -25), "granite", 112.0], [Vector2(-51, 3), "ridge", 102.0],
		[Vector2(-39, 23), "hills", 88.0], [Vector2(33, -13), "ridge", 75.0],
		[Vector2(-25, 34), "granite", 92.0], [Vector2(31, 30), "hills", 83.0],
		[Vector2(-75, 41), "hills", 70.0],
	]
	for ridge in ridges:
		_decorations.append({"position": mountains + ridge[0], "sprite": ridge[1],
			"size": ridge[2], "color": Color("#dbd1b7")})
	_decorations.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return a["position"].y < b["position"].y)


func _near_river(at: Vector2, distance: float) -> bool:
	for river in world.rivers:
		for line: PackedVector2Array in river["lines"]:
			for index in range(0, line.size(), 3):
				if line[index].distance_squared_to(at) <= distance * distance:
					return true
	return false


func _draw_decorations(layer: Node2D) -> void:
	for entry in _decorations:
		var texture: Texture2D = TERRAIN_SPRITES[entry["sprite"]]
		var width: float = entry["size"]
		var size := Vector2(width, width * texture.get_height() / float(texture.get_width()))
		var anchor: Vector2 = entry["position"]
		layer.draw_texture_rect(texture, Rect2(anchor - size * Vector2(0.50, 0.72), size), false, entry["color"])


func _draw_water(layer: Node2D) -> void:
	for lake in world.lakes:
		for ring: PackedVector2Array in lake["rings"]:
			layer.draw_polyline(ring, Color("#4e4928"), 3.5, true)
			layer.draw_polyline(ring, Color("#b9a160"), 2.1, true)
	layer.draw_mesh(_lake_mesh, null, Transform2D.IDENTITY, Color("#275c70"))
	for lake in world.lakes:
		for ring: PackedVector2Array in lake["rings"]:
			layer.draw_polyline(ring, Color("#74ac9b"), 0.85, true)
	for river in world.rivers:
		for line: PackedVector2Array in river["lines"]:
			layer.draw_polyline(line, Color("#2e301e"), 9.0, true)
			layer.draw_polyline(line, Color("#83906a"), 7.2, true)
			layer.draw_polyline(line, Color("#337e91"), 5.5, true)
			layer.draw_polyline(line, Color("#285e7a"), 3.8, true)
			layer.draw_polyline(line, Color(0.43, 0.75, 0.78, 0.44), 1.0, true)


func _draw_roads(layer: Node2D) -> void:
	for road in world.roads:
		var width := 1.25 if int(road["rank"]) > 5 else 2.1
		for line: PackedVector2Array in road["lines"]:
			layer.draw_polyline(line, Color(0.23, 0.18, 0.12, 0.78), width + 2.2, true)
			layer.draw_polyline(line, Color(0.82, 0.63, 0.34, 0.88), width, true)
			layer.draw_polyline(line, Color(0.93, 0.78, 0.47, 0.42), maxf(width * 0.33, 0.52), true)
	if water_layer.visible:
		var bridge: Texture2D = TERRAIN_SPRITES["bridge"]
		for crossing in world.crossings:
			layer.draw_set_transform(crossing["position"], clampf(float(crossing["heading"]) * 0.25, -0.50, 0.5))
			layer.draw_texture_rect(bridge, Rect2(-10, -7, 20, 13), false)
		layer.draw_set_transform(Vector2.ZERO)


func _draw_grid(layer: Node2D) -> void:
	for cell in world.cells:
		for ring: PackedVector2Array in cell["polygons"]:
			layer.draw_polyline(ring, Color(0.97, 0.91, 0.67, 0.31), 1.0, true)


func _draw_territory(layer: Node2D) -> void:
	var previous := campaign.previous_count
	var target := campaign.count
	var progress := campaign.progress()
	var blend := smoothstep(0.0, 1.0, progress)
	var fill := Color(0.06, 0.50, 0.53, 0.44)
	if not campaign.animating():
		layer.draw_mesh(_snapshot_meshes[target], null, Transform2D.IDENTITY, fill)
		_draw_owned_border(layer, target, 1.0)
		return

	var acquired := target > previous
	var common := mini(previous, target)
	layer.draw_mesh(_snapshot_meshes[common], null, Transform2D.IDENTITY, fill)
	for index in range(common, maxi(previous, target)):
		var distance := float(index - common) / maxf(absf(target - previous), 1.0)
		var delay := distance * 0.32 if acquired else (1.0 - distance) * 0.32
		var phase := smoothstep(delay, delay + 0.64, progress)
		var coverage := phase if acquired else 1.0 - phase
		if coverage < 0.003:
			continue
		var id := world.expansion_order[index]
		var cell: Dictionary = world.cells_by_id[id]
		var tint := Color(fill, fill.a * coverage)
		var flash := sin(phase * PI)
		var edge := Color(1.0, 0.75, 0.25, flash * 0.8) if acquired else Color(0.84, 0.36, 0.17, flash * 0.8)
		tint = tint.lerp(edge, flash * 0.56)
		if flash > 0.025:
			for ring: PackedVector2Array in cell["polygons"]:
				layer.draw_polyline(ring, edge, 2.2, true)
		layer.draw_mesh(_cell_meshes[id], null, Transform2D.IDENTITY, tint)
	_draw_owned_border(layer, previous, 1.0 - blend)
	_draw_owned_border(layer, target, blend)


func _draw_owned_border(layer: Node2D, count: int, alpha: float) -> void:
	for ring: PackedVector2Array in world.preview_boundaries[count]:
		layer.draw_polyline(ring, Color(0.97, 0.52, 0.11, alpha * 0.21), 9, true)
		layer.draw_polyline(ring, Color(0.35, 0.19, 0.08, alpha * 0.88), 5, true)
		layer.draw_polyline(ring, Color(1.00, 0.78, 0.30, alpha), 2.4, true)


func _draw_boundary(layer: Node2D) -> void:
	for ring in world.borders:
		layer.draw_polyline(ring, Color(0.09, 0.10, 0.07, 0.75), 8.0, true)
		layer.draw_polyline(ring, Color("#ac753b"), 4.2, true)
		layer.draw_polyline(ring, Color("#e4bd70"), 1.7, true)


func _draw_selected_cell(layer: Node2D) -> void:
	if not selection_visible or selected_cell.is_empty():
		return
	for ring: PackedVector2Array in selected_cell["polygons"]:
		layer.draw_polyline(ring, Color(0.99, 0.85, 0.43, 0.30), 6, true)
		layer.draw_polyline(ring, Color("#fbd58a"), 2.25, true)
