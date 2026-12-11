extends Node2D

const MARKER := preload("res://scenes/settlement_marker.tscn")
const RIDGE_SCOUT := preload("res://assets/polish/ui/ridge_banner.png")
const CAPITAL := "kz_pvl_pavlodar"
const GOLD := Color("#e3be7b")
const CREAM := Color("#f8edce")
const RIVER := Color("#b9dae4")

var world: WorldDefinition
var camera: Camera2D
var campaign: CampaignVisual
var selected_id := ""
var labels_enabled := true
var water_enabled := true
var order_enabled := false
var surroundings: Dictionary = {}
var label_hits: Dictionary = {}
var placements: Array[Rect2] = []
var markers: Dictionary = {}
var _label_plate: StyleBoxTexture
var _selected_plate: StyleBoxTexture
var _owned_plate: StyleBoxTexture
var _scout := Sprite2D.new()
var _previous_transform := Transform2D()
var _previous_area := Rect2()
var _previous_state := ""
var _model_dirty := true


func configure(data: WorldDefinition, map_camera: Camera2D, preview: CampaignVisual) -> void:
	world = data
	camera = map_camera
	campaign = preview
	_label_plate = VisualStyle.plate(VisualStyle.BUTTON, 4.0)
	_selected_plate = VisualStyle.plate(VisualStyle.HOVER, 4.0)
	_owned_plate = VisualStyle.plate(VisualStyle.PRESSED, 4.0)
	_scout.texture = RIDGE_SCOUT
	_scout.centered = false
	_scout.z_index = -3
	_scout.modulate = Color(0.93, 0.86, 0.73, 0.90)
	add_child(_scout)
	campaign.animation_changed.connect(_update_allegiance)
	campaign.changed.connect(func(_before: int, _after: int) -> void: queue_redraw())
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
	var state := "%s/%s/%s/%s/%d" % [selected_id, labels_enabled, water_enabled, order_enabled, campaign.count]
	var view_changed := not _previous_transform.is_equal_approx(transform) or not _previous_area.is_equal_approx(area)
	if not view_changed and _previous_state == state and not _model_dirty:
		return
	_previous_transform = transform
	_previous_area = area
	_previous_state = state
	_model_dirty = false
	_layout_markers(transform, area)
	_update_allegiance()
	queue_redraw()


func _update_allegiance() -> void:
	for city in world.cities:
		var marker: SettlementMarker = markers[city["id"]]
		marker.update_allegiance(campaign.visual_control(city["cell_id"]), city["id"] == selected_id)


func _layout_markers(transform: Transform2D, area: Rect2) -> void:
	var ratio: float = camera.zoom.x / camera.fit_zoom
	_scout.visible = ratio <= 1.14
	var scout_scale := minf(298.0 / RIDGE_SCOUT.get_width(), 242.0 / RIDGE_SCOUT.get_height())
	_scout.scale = Vector2.ONE * scout_scale
	_scout.position = Vector2(111, get_viewport_rect().size.y - 108 - RIDGE_SCOUT.get_height() * scout_scale)
	var visible_markers: Array[SettlementMarker] = []
	var anchors: Dictionary = {}
	var widths: Dictionary = {}
	for city in world.cities:
		var marker: SettlementMarker = markers[city["id"]]
		var anchor: Vector2 = transform * city["position"]
		anchors[marker] = anchor
		widths[marker] = marker.preferred_width(ratio)
		marker.visible = labels_enabled and area.grow(29).has_point(anchor)
		if marker.visible:
			visible_markers.append(marker)
	# The source order gives the capital priority. Shrinking never introduces a
	# new overlap, so a single pass over the pairs is enough.
	for i in visible_markers.size():
		var first := visible_markers[i]
		for j in range(i + 1, visible_markers.size()):
			var second := visible_markers[j]
			var a := first.art_rect(anchors[first], widths[first])
			var b := second.art_rect(anchors[second], widths[second])
			if not a.grow(1.0).intersects(b):
				continue
			_fit_pair(first, second, anchors, widths)
	for marker: SettlementMarker in markers.values():
		marker.place(anchors[marker], widths[marker])


func _fit_pair(first: SettlementMarker, second: SettlementMarker, anchors: Dictionary, widths: Dictionary) -> void:
	var anchor_a: Vector2 = anchors[first]
	var anchor_b: Vector2 = anchors[second]
	var width_a: float = widths[first]
	var width_b: float = widths[second]
	# A smaller neighboring tower is preferable to scaling down the capital.
	var shrink_first := first.art_rect(anchor_a, width_a).grow(1.0).intersects(second.art_rect(anchor_b, minf(width_b, 12.0)))
	var low := 0.0
	var high := 1.0
	for step in 10:
		var scale := (low + high) * 0.5
		var a := first.art_rect(anchor_a, width_a * scale if shrink_first else width_a)
		var b := second.art_rect(anchor_b, width_b * scale)
		if a.grow(1.0).intersects(b):
			high = scale
		else:
			low = scale
	widths[second] = maxf(width_b * low, 2.0)
	if shrink_first:
		widths[first] = maxf(width_a * low, 2.0)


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
	if camera.zoom.x < camera.fit_zoom * 1.14:
		_draw_region_title(area)
		_draw_context_titles(transform, area)
	if labels_enabled:
		_reserve_art()
	if water_enabled and camera.zoom.x / camera.fit_zoom >= 1.48:
		_draw_lake_references(transform, area)
	if labels_enabled:
		if not selected_id.is_empty():
			_draw_city(world.cities_by_id[selected_id], area)
		for city in world.cities:
			if city["id"] != selected_id:
				_draw_city(city, area)
	if water_enabled:
		_draw_water(transform, area)
	if order_enabled:
		for index in mini(18, world.expansion_order.size()):
			var cell: Dictionary = world.cells_by_id[world.expansion_order[index]]
			_note(str(index + 1), transform * cell["position"], area, CREAM, 15)


func _reserve_art() -> void:
	for marker: SettlementMarker in markers.values():
		if not marker.visible:
			continue
		placements.append(marker.shape_at_screen.grow(1.0))


func _draw_city(city: Dictionary, area: Rect2) -> void:
	var id: String = city["id"]
	var marker: SettlementMarker = markers[id]
	if not marker.visible:
		return
	var capital := id == CAPITAL
	var selected := id == selected_id
	var font_size := 24 if capital else (21 if selected else 18)
	var title: String = city["name"]
	var size := Vector2(VisualStyle.HEADING.get_string_size(title, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x + 24, font_size + 8)
	var art := marker.shape_at_screen
	var anchor := marker.position
	var below := Vector2(anchor.x - size.x * .5, art.end.y + 4.0)
	var right := Vector2(art.end.x + 8, anchor.y - 7)
	var left := Vector2(art.position.x - size.x - 8, anchor.y - 7)
	var choices: Array[Vector2] = [below, right, left, below + Vector2(-size.x * 0.53, size.y + 3.0),
		below + Vector2(size.x * 0.53, size.y + 3.0), left - Vector2(0, size.y + 5), right - Vector2(0, size.y + 5),
		Vector2(anchor.x - size.x * .5, art.position.y - size.y - 6),
		left - Vector2(0, (size.y + 5) * 2), left + Vector2(-8, size.y + 6), right + Vector2(8, size.y + 6),
		below + Vector2(-size.x, size.y + 12), below + Vector2(size.x, size.y + 12),
		right - Vector2(0, (size.y + 5) * 2), left - Vector2(22, size.y + 12),
		right + Vector2(22, 0), left - Vector2(25, 0)]
	if id == "kz_pvl_atameken":
		choices[0] = left
		choices[1] = below
		choices[2] = right
	# In a dense cluster the title may need a longer leader. Keep the artwork
	# fixed and try a few additional text locations in the open space.
	for distance: float in [62.0, 85.0, 108.0]:
		for direction: Vector2 in [Vector2.UP, Vector2.RIGHT, Vector2.LEFT, Vector2.DOWN,
				Vector2(0.7, -0.7), Vector2(-0.7, -0.7), Vector2(0.7, 0.7), Vector2(-0.7, 0.7)]:
			choices.append(anchor + direction * distance - size * 0.5)
	for candidate: Vector2 in choices:
		var rect := Rect2(candidate, size)
		if not area.grow(21).encloses(rect) or _overlaps(rect):
			continue
		placements.append(rect)
		label_hits[id] = rect
		var label_edge := art.get_center().clamp(rect.position, rect.end)
		var art_edge := label_edge.clamp(art.position, art.end)
		if art_edge.distance_to(label_edge) > 12.0:
			draw_line(art_edge, label_edge, Color(0.96, 0.79, 0.52, 0.70), 1.25, true)
		var controlled := campaign.controls(city["cell_id"])
		draw_style_box(_selected_plate if selected else (_owned_plate if controlled else _label_plate), rect)
		var color := Color("#fff3d2") if selected or capital else Color("#f1e8ce")
		var baseline := rect.position + Vector2(12.0, size.y * .5 - VisualStyle.HEADING.get_height(font_size) * .5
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
		"Жасыбай": Vector2(-146, -12),
		"Сабындыколь": Vector2(21, 29),
		"Торайгыр": Vector2(97, -29),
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
		for shift: Vector2 in [offsets[label], Vector2(23, -14), Vector2(-103, -17),
				Vector2(17, 36), Vector2(-90, 42), Vector2(98, 10), Vector2(-151, -35)]:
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
	var at := area.position + Vector2(43, 36)
	for row in [["Павлодарская", 10.0], ["область", 44.0]]:
		var baseline := at + Vector2(0, row[1])
		draw_string_outline(VisualStyle.HEADING, baseline, row[0], HORIZONTAL_ALIGNMENT_LEFT, -1, 31, 5, Color("#283726"))
		draw_string(VisualStyle.HEADING, baseline, row[0], HORIZONTAL_ALIGNMENT_LEFT, -1, 31, Color("#dcca9d"))
	placements.append(Rect2(at - Vector2(0, 34), Vector2(232, 85)))
	var divider := at + Vector2(0, 57)
	draw_line(divider, divider + Vector2(124, 0), Color(0.83, 0.64, 0.36, 0.52), 1, true)


func _draw_context_titles(transform: Transform2D, area: Rect2) -> void:
	var ink := Color("#b4b59a")
	for label in surroundings.get("labels", []):
		var center: Vector2 = transform * WorldDefinition.point(label["position"])
		var title := String(label["name"]).replace(" область", " обл.")
		var size := VisualStyle.HEADING.get_string_size(title, HORIZONTAL_ALIGNMENT_LEFT, -1, 18)
		_note(title, center - Vector2(size.x * 0.5, 0), area, ink, 18)


func _draw_compass(area: Rect2) -> void:
	var center := Vector2(area.end.x - 54, area.position.y + 85)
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
