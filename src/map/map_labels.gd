extends Node2D
## Display labels keep a readable screen size while markers stay on their world anchors.

const HEADING := preload("res://assets/fonts/alegreya/Alegreya.ttf")
const BODY := preload("res://assets/fonts/manrope/Manrope.ttf")
const GOLD := Color("#d7b779")
const CREAM := Color("#f2e4c7")

var world: WorldDefinition
var camera: Camera2D
var selected_id := ""
var labels_enabled := true
var water_enabled := true
var order_enabled := false
var label_hits: Dictionary = {}
var placements: Array[Rect2] = []


func configure(data: WorldDefinition, map_camera: Camera2D) -> void:
	world = data
	camera = map_camera


func _process(_delta: float) -> void:
	queue_redraw()


func label_at(screen_position: Vector2) -> Dictionary:
	if labels_enabled:
		for id in label_hits:
			if label_hits[id].has_point(screen_position):
				return world.cities_by_id[id]
	return {}


func _draw() -> void:
	if world == null:
		return
	var transform := get_viewport().get_canvas_transform()
	var area: Rect2 = camera.map_area()
	_draw_compass(area)
	_draw_scale(area)
	placements.clear()
	label_hits.clear()
	if labels_enabled:
		if not selected_id.is_empty():
			_draw_city(world.cities_by_id[selected_id], transform, area)
		for city in world.cities:
			if city["id"] != selected_id:
				_draw_city(city, transform, area)
	if water_enabled:
		_draw_water_labels(transform, area)
	if order_enabled:
		_draw_expansion_order(transform, area)


func _draw_city(city: Dictionary, transform: Transform2D, area: Rect2) -> void:
	var anchor: Vector2 = transform * city["position"]
	var capital: bool = city["id"] == "kz_pvl_pavlodar"
	var selected: bool = city["id"] == selected_id
	if not area.grow(28).has_point(anchor):
		return
	var radius := 7.5 if capital else 4.5
	if selected:
		draw_circle(anchor, radius + 6, Color(0.97, 0.78, 0.41, 0.20), true, -1.0, true)
		draw_arc(anchor, radius + 6, 0, TAU, 32, GOLD, 1.2, true)
	draw_circle(anchor, radius + 2, Color("#202421"), true, -1.0, true)
	draw_circle(anchor, radius, GOLD, true, -1.0, true)
	draw_circle(anchor, radius * 0.46, Color("#264a4a"), true, -1.0, true)

	var font_size := 20 if capital else 17
	var title: String = city["name"]
	var size := HEADING.get_string_size(title, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size) + Vector2(16, 4)
	var right := Vector2(13, -size.y * 0.5)
	var left := Vector2(-size.x - 13, -size.y * 0.5)
	var up := Vector2(-size.x * 0.5, -size.y - 16)
	var down := Vector2(-size.x * 0.5, 15)
	var candidates := [right, left, up, down, Vector2(16, 14), Vector2(-size.x - 17, -size.y - 12)]
	if city["id"] in ["kz_pvl_atameken", "kz_pvl_aktogay", "kz_pvl_bayanaul"]:
		candidates = [left, up, right, down] + candidates.slice(4)
	if city["id"] == "kz_pvl_aksu":
		candidates = [down, right, left, up] + candidates.slice(4)
	for offset: Vector2 in candidates:
		var rect := Rect2(anchor + offset, size)
		if not area.grow(12).encloses(rect) or _overlaps(rect):
			continue
		placements.append(rect)
		label_hits[city["id"]] = rect
		draw_rect(rect, Color("#263632") if selected else Color(0.065, 0.105, 0.105, 0.92))
		draw_rect(rect, GOLD if selected else Color(0.80, 0.68, 0.46, 0.45), false, 1)
		var baseline := rect.position + Vector2(8, (rect.size.y - HEADING.get_height(font_size)) * 0.5 + HEADING.get_ascent(font_size))
		draw_string(HEADING, baseline, title, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, CREAM)
		return


func _overlaps(rect: Rect2) -> bool:
	for reserved in placements:
		if reserved.grow(3).intersects(rect):
			return true
	return false


func _draw_water_labels(transform: Transform2D, area: Rect2) -> void:
	var water_text := Color("#a9d6de")
	for river in world.rivers:
		for anchor: Vector2 in river["anchors"]:
			if _draw_note(river["name"], transform * anchor + Vector2(9, -8), area, water_text, 15):
				break
	for lake in world.lakes:
		_draw_note(lake["name"], transform * lake["anchor"] + Vector2(7, -8), area, water_text, 12)


func _draw_expansion_order(transform: Transform2D, area: Rect2) -> void:
	for index in mini(world.expansion_order.size(), 18):
		var cell: Dictionary = world.cells_by_id[world.expansion_order[index]]
		var anchor: Vector2 = transform * cell["position"]
		var color := Color("#b9e2d9") if cell["is_start"] else CREAM
		for shift: Vector2 in [Vector2(-5, 5), Vector2(-16, 12), Vector2(-16, -10)]:
			if _draw_note(str(index + 1), anchor + shift, area, color, 13):
				break


func _draw_note(title: String, at: Vector2, area: Rect2, color: Color, size: int) -> bool:
	var text_size := BODY.get_string_size(title, HORIZONTAL_ALIGNMENT_LEFT, -1, size)
	var rect := Rect2(at - Vector2(0, text_size.y), text_size)
	if title.is_empty() or not area.encloses(rect) or _overlaps(rect):
		return false
	draw_string_outline(BODY, at, title, HORIZONTAL_ALIGNMENT_LEFT, -1, size, 4, Color("#1d3539"))
	draw_string(BODY, at, title, HORIZONTAL_ALIGNMENT_LEFT, -1, size, color)
	placements.append(rect)
	return true


func _draw_compass(area: Rect2) -> void:
	var center := Vector2(area.end.x - 39.0, area.position.y + 69.0)
	draw_arc(center, 21, 0, TAU, 40, Color(0.75, 0.63, 0.39, 0.52), 1, true)
	draw_line(center - Vector2(24, 0), center + Vector2(24, 0), GOLD, 1, true)
	draw_colored_polygon(PackedVector2Array([
		center + Vector2(0, -25), center + Vector2(6, 4),
		center, center + Vector2(-6, 4),
	]), GOLD)
	draw_line(center, center + Vector2(0, 24), GOLD, 1, true)
	draw_string(HEADING, center + Vector2(-5, -30), "С", HORIZONTAL_ALIGNMENT_LEFT, -1, 18, CREAM)


func _draw_scale(area: Rect2) -> void:
	var units_per_screen := world.meters_per_unit / camera.zoom.x
	var distance := 2
	for option: int in [5, 10, 25, 50, 100]:
		if option * 1000.0 / units_per_screen <= 104.0:
			distance = option
	var width := distance * 1000.0 / units_per_screen
	var at := Vector2(area.end.x - width - 29, area.end.y - 15)
	draw_line(at, at + Vector2(width, 0), GOLD, 2, true)
	draw_line(at - Vector2(0, 4), at + Vector2(0, 4), GOLD, 1, true)
	var right := at + Vector2(width, 0)
	draw_line(right - Vector2(0, 4), right + Vector2(0, 4), GOLD, 1, true)
	draw_string(BODY, at + Vector2(0, -9), "%d км" % distance, HORIZONTAL_ALIGNMENT_LEFT, -1, 13, CREAM)
