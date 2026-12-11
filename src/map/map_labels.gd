extends Node2D

const MARKER := preload("res://scenes/settlement_marker.tscn")
const GOLD := Color("#e3be7b")
const CREAM := Color("#f8edce")
const RIVER := Color("#b9dae4")

var world: WorldDefinition
var camera: Camera2D
var campaign: CampaignPreview
var selected_id := ""
var labels_enabled := true
var water_enabled := true
var order_enabled := false
var label_hits: Dictionary = {}
var placements: Array[Rect2] = []
var markers: Dictionary = {}
var _label_plate: StyleBoxTexture
var _selected_plate: StyleBoxTexture


func configure(data: WorldDefinition, map_camera: Camera2D, preview: CampaignPreview) -> void:
	world = data
	camera = map_camera
	campaign = preview
	_label_plate = VisualStyle.plate(VisualStyle.BUTTON, 4.0)
	_selected_plate = VisualStyle.plate(VisualStyle.HOVER, 4.0)
	var painter_order := world.cities.duplicate()
	painter_order.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return a["position"].y < b["position"].y)
	for city in painter_order:
		var marker := MARKER.instantiate() as SettlementMarker
		marker.configure(city)
		markers[city["id"]] = marker
		add_child(marker)


func _process(_delta: float) -> void:
	if world == null:
		return
	var transform := get_viewport().get_canvas_transform()
	var area: Rect2 = camera.map_area()
	var ratio: float = camera.zoom.x / camera.fit_zoom
	for city in world.cities:
		var marker: SettlementMarker = markers[city["id"]]
		var anchor: Vector2 = transform * city["position"]
		var visible_in_view := labels_enabled and area.grow(29).has_point(anchor)
		marker.visible = visible_in_view
		if visible_in_view:
			marker.update_frame(anchor, ratio, campaign.controls(city["cell_id"]), city["id"] == selected_id)
	queue_redraw()


func label_at(position: Vector2) -> Dictionary:
	if labels_enabled:
		for id in label_hits:
			if label_hits[id].has_point(position):
				return world.cities_by_id[id]
	return {}


func art_at(position: Vector2) -> Dictionary:
	if labels_enabled:
		var closest: SettlementMarker
		var max_distance := INF
		for marker: SettlementMarker in markers.values():
			if marker.visible and marker.shape_at_screen.has_point(position):
				var distance := position.distance_squared_to(marker.position)
				if distance < max_distance:
					closest = marker
					max_distance = distance
		if closest != null:
			return world.cities_by_id[closest.id]
	return {}


func _draw() -> void:
	if world == null:
		return
	var transform := get_viewport().get_canvas_transform()
	var area: Rect2 = camera.map_area()
	placements.clear()
	label_hits.clear()
	_draw_compass(area)
	_draw_scale(area)
	if camera.zoom.x < camera.fit_zoom * 1.1:
		_draw_region_title(area)
	if water_enabled and camera.zoom.x / camera.fit_zoom >= 1.48:
		_draw_lake_references(transform, area)
	if labels_enabled:
		if not selected_id.is_empty():
			_draw_city(world.cities_by_id[selected_id], transform, area)
		for city in world.cities:
			if city["id"] != selected_id:
				_draw_city(city, transform, area)
	if water_enabled:
		_draw_water(transform, area)
	if order_enabled:
		for index in mini(18, world.expansion_order.size()):
			var cell: Dictionary = world.cells_by_id[world.expansion_order[index]]
			_note(str(index + 1), transform * cell["position"], area, CREAM, 15)


func _draw_city(city: Dictionary, transform: Transform2D, area: Rect2) -> void:
	var anchor: Vector2 = transform * city["position"]
	if not area.grow(22).has_point(anchor):
		return
	var id: String = city["id"]
	var capital := id == "kz_pvl_pavlodar"
	var selected := id == selected_id
	var font_size := 23 if capital else (20 if selected else 17)
	var title: String = city["name"]
	var size := Vector2(VisualStyle.HEADING.get_string_size(title, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x + 23, font_size + 10)
	var down := Vector2(-size.x * 0.5, 10)
	var left := Vector2(-size.x - 13, 9)
	var right := Vector2(13, 7)
	var candidates := [down, right, left, Vector2(-size.x - 13, -size.y - 8), Vector2(13, -size.y-8)]
	match id:
		"kz_pvl_atameken", "kz_pvl_aktogay":
			candidates = [left, down, right, Vector2(-size.x - 17, -size.y-12)]
		"kz_pvl_pavlodar", "kz_pvl_terenkol":
			candidates = [right, down, left, Vector2(15, -size.y-4)]
		"kz_pvl_aksu":
			candidates = [down + Vector2(10, 13), right, left, down]
	for offset: Vector2 in candidates:
		var rect := Rect2(anchor + offset, size)
		if not area.grow(15).encloses(rect) or _overlaps(rect):
			continue
		placements.append(rect)
		label_hits[id] = rect
		draw_style_box(_selected_plate if selected else _label_plate, rect)
		var color := CREAM if selected or capital else Color("#ecdfbd")
		var baseline := rect.position + Vector2(11.5, size.y * 0.5 - VisualStyle.HEADING.get_height(font_size) * 0.5
			+ VisualStyle.HEADING.get_ascent(font_size))
		draw_string(VisualStyle.HEADING, baseline, title, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, color)
		return


func _overlaps(rect: Rect2) -> bool:
	for reserved in placements:
		if reserved.grow(3).intersects(rect):
			return true
	return false


func _draw_water(transform: Transform2D, area: Rect2) -> void:
	for river in world.rivers:
		for anchor: Vector2 in river["anchors"]:
			if _note(river["name"], transform * anchor + Vector2(9, -5), area, RIVER, 20):
				break
	for lake in world.lakes:
		var label: String = lake["name"]
		for shift: Vector2 in [Vector2(7, -6), Vector2(-42, -11), Vector2(3, 19)]:
			if _note(label, transform * lake["anchor"] + shift, area, RIVER, 14):
				break


func _draw_lake_references(transform: Transform2D, area: Rect2) -> void:
	var offsets := {
		"Жасыбай": Vector2(-93, -4),
		"Сабындыколь": Vector2(21, 29),
		"Торайгыр": Vector2(17, -20),
	}
	var targets := []
	for reference in world.lake_references:
		var at: Vector2 = transform * reference["anchor"]
		if area.has_point(at):
			targets.append([reference["name"], at])
			placements.append(Rect2(at - Vector2(7, 7), Vector2(14, 14)))
	for target in targets:
		var label: String = target[0]
		var at: Vector2 = target[1]
		draw_circle(at, 6.2, Color("#18363b"), true, -1.0, true)
		draw_arc(at, 5.3, 0.0, TAU, 22, Color("#a9d5cf"), 1.25, true)
		draw_line(at + Vector2(-3, 1), at + Vector2(3, 1), RIVER, 1.1, true)
		for shift: Vector2 in [offsets[label], Vector2(23, -14), Vector2(-103, -17), Vector2(17, 36), Vector2(-90, 42)]:
			if _note(label, at + shift, area, RIVER, 16, at):
				break


func _note(title: String, at: Vector2, area: Rect2, color: Color, size: int, leader := Vector2.INF) -> bool:
	var measured := VisualStyle.HEADING.get_string_size(title, HORIZONTAL_ALIGNMENT_LEFT, -1, size)
	var rect := Rect2(at - Vector2(0, measured.y), measured)
	if not area.encloses(rect) or _overlaps(rect) or title.is_empty():
		return false
	if leader != Vector2.INF:
		var end := leader.clamp(rect.position, rect.end)
		draw_line(leader + leader.direction_to(end) * 7.0, end, Color(0.65, 0.86, 0.86, 0.7), 1.0, true)
	draw_string_outline(VisualStyle.HEADING, at, title, HORIZONTAL_ALIGNMENT_LEFT, -1, size, 5, Color("#233934"))
	draw_string(VisualStyle.HEADING, at, title, HORIZONTAL_ALIGNMENT_LEFT, -1, size, color)
	placements.append(rect)
	return true


func _draw_region_title(area: Rect2) -> void:
	var at := area.position + Vector2(22, 63)
	for row in [["Павлодарская", 0.0], ["область", 35.0]]:
		var baseline := at + Vector2(0, row[1])
		draw_string_outline(VisualStyle.HEADING, baseline, row[0], HORIZONTAL_ALIGNMENT_LEFT, -1, 31, 5, Color("#283726"))
		draw_string(VisualStyle.HEADING, baseline, row[0], HORIZONTAL_ALIGNMENT_LEFT, -1, 31, Color("#dcca9d"))
	var divider := at + Vector2(0, 52)
	draw_line(divider, divider + Vector2(124, 0), Color(0.83, 0.64, 0.36, 0.52), 1, true)


func _draw_compass(area: Rect2) -> void:
	var center := Vector2(area.end.x - 48, area.position.y + 76)
	placements.append(Rect2(center - Vector2(56, 58), Vector2(112, 115)))
	draw_circle(center, 27, Color(0.04, 0.08, 0.06, 0.39), true, -1.0, true)
	draw_arc(center, 27, 0, TAU, 60, Color(0.87, 0.69, 0.36, 0.69), 1.4, true)
	draw_arc(center, 21, 0, TAU, 60, Color(0.87, 0.69, 0.36, 0.42), 1, true)
	for index in 8:
		var axis := Vector2.UP.rotated(index * TAU / 8)
		var length := 36.0 if index % 2 == 0 else 22.0
		var edge := axis.orthogonal() * (6.5 if index % 2 == 0 else 4.0)
		draw_colored_polygon(PackedVector2Array([center + axis * length, center + edge, center]), GOLD)
		draw_colored_polygon(PackedVector2Array([center + axis * length, center, center - edge]), Color("#8e6533"))
	for label in [["С", -5, -42], ["Ю", -7, 53], ["З", -53, 6], ["В", 42, 6]]:
		draw_string_outline(VisualStyle.HEADING, center + Vector2(label[1], label[2]), label[0], HORIZONTAL_ALIGNMENT_LEFT, -1, 15, 3, Color("#24342a"))
		draw_string(VisualStyle.HEADING, center + Vector2(label[1], label[2]), label[0], HORIZONTAL_ALIGNMENT_LEFT, -1, 15, GOLD)


func _draw_scale(area: Rect2) -> void:
	var units_per_screen := world.meters_per_unit / camera.zoom.x
	var distance := 2
	for option: int in [5, 10, 25, 50, 100]:
		if option * 1000.0 / units_per_screen <= 100:
			distance = option
	var width := distance * 1000.0 / units_per_screen
	var at := Vector2(area.end.x - width - 14, area.end.y - 12)
	var right := at + Vector2(width, 0)
	draw_line(at, right, GOLD, 2, true)
	draw_line(at - Vector2(0, 4), at + Vector2(0, 4), GOLD, 1, true)
	draw_line(right - Vector2(0, 4), right + Vector2(0, 4), GOLD, 1, true)
	draw_string_outline(VisualStyle.BODY, at + Vector2(0, -9), "%d км" % distance, HORIZONTAL_ALIGNMENT_LEFT, -1, 12, 4, Color("#29382d"))
	draw_string(VisualStyle.BODY, at + Vector2(0, -9), "%d км" % distance, HORIZONTAL_ALIGNMENT_LEFT, -1, 12, CREAM)
