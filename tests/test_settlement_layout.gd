extends SceneTree
## Runs the live atlas with an isolated slot. "before" records baseline defects.

const CAPITAL := "kz_pvl_pavlodar"
const SUBURB := "kz_pvl_atameken"
const AKSU := "kz_pvl_aksu"
const SHARBAKTY := "kz_pvl_sharbakty"
const ATLAS := preload("res://scenes/atlas.tscn")

var atlas: Node
var output := ""
var phase := "after"
var checks := 0
var failures := 0
var samples := 0
var seen := {}
var minimum_width := {}
var missing := {}
var max_jump := {}
var last_offset := {}
var label_heights := {}
var overlaps := {}
var worst_drift := 0.0


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var args := OS.get_cmdline_user_args()
	phase = args[0] if not args.is_empty() else "after"
	output = args[1] if args.size() > 1 else ""
	Engine.max_fps = 60
	var slot := "user://test_layout_" + CampaignSession.new_id() + "/active.json"
	await _open_atlas(slot)
	if args.size() > 2:
		_check("%dx%d" % [root.size.x, root.size.y] == args[2], "requested %s; actual %s" % [args[2], root.size])
	atlas._on_menu_action(&"new")
	await _wait(8)
	_check(atlas.campaign.count == 5 and not atlas.hud.menu_overlay.visible, "isolated live campaign starts")
	await _sample("01-overview")
	var cluster: Vector2 = (atlas.world.cities_by_id[CAPITAL]["position"] + atlas.world.cities_by_id[SUBURB]["position"]) * 0.5
	atlas.camera.focus_on(cluster, 1.65)
	await _sample("02-middle")
	atlas.camera.focus_on(cluster, 2.75)
	await _sample("03-close")
	await _zoom_sweep(cluster)
	var sharbakty: Vector2 = atlas.world.cities_by_id[SHARBAKTY]["position"]
	atlas.camera.focus_on(sharbakty, 2.75)
	await _sample("05-sharbakty")
	await _check_sharbakty_edges(sharbakty)
	for town in atlas.world.cities:
		atlas.camera.focus_on(town["position"], 2.75)
		await _wait(3)
		var marker: SettlementMarker = atlas.labels.markers[town["id"]]
		atlas.select_at(marker.geographic_screen)
		_check(atlas.selected_city.get("id") == town["id"], "select geographic anchor of " + town["id"])
		var rect: Rect2 = atlas.labels.label_hits.get(town["id"], Rect2())
		if rect.has_area() and atlas.camera.map_area().has_point(rect.get_center()):
			atlas.select_city(atlas.world.cities_by_id[SUBURB if town["id"] == CAPITAL else CAPITAL])
			await _wait(2)
			rect = atlas.labels.label_hits.get(town["id"], Rect2())
			atlas.select_at(rect.get_center())
			_check(atlas.selected_city.get("id") == town["id"], "select label of " + town["id"])
		_audit()
	atlas.focus_city(SUBURB)
	atlas.hud.expansion_requested.emit()
	await create_timer(1.05).timeout
	var suburb_cell: String = atlas.world.cities_by_id[SUBURB]["cell_id"]
	_check(atlas.campaign.count == 6 and atlas.campaign.controls(suburb_cell), "capture changes Atameken allegiance")
	await _sample("06-atameken-captured")
	atlas._on_layer_changed(&"settlements", false)
	await _wait(3)
	_check(not atlas.labels.markers[SUBURB].visible and atlas.labels.label_hits.is_empty(), "settlement layer hides art and labels together")
	atlas._on_layer_changed(&"settlements", true)
	await _wait(3)
	_check(atlas.labels.markers[SUBURB].visible, "settlement layer restores visible anchor")
	var view: Dictionary = atlas.camera.save_view()
	atlas._on_save_action(&"manual", "")
	for frame in 180:
		if atlas.session.presentation.get("camera") == view and not atlas.session.save_in_progress():
			break
		await process_frame
	await _open_atlas(slot)
	atlas._on_menu_action(&"resume")
	await _wait(8)
	_check(atlas.camera.save_view() == view and atlas.campaign.controls(suburb_cell), "manual save restores camera and allegiance")
	await _sample("07-camera-restored")
	print("Settlement layout %s | %d anchors checked | %d cities" % [phase, samples, seen.size()])
	print("Maximum geographic drift: %.5f screen px" % worst_drift)
	print("Minimum marker widths: ", minimum_width)
	print("Missing plates for visible anchors: ", missing)
	print("Maximum frame-to-frame plate jumps: ", max_jump)
	print("Plate heights: ", label_heights.keys(), "; plate overlaps: ", overlaps)
	_check(seen.size() == 11, "all 11 projected settlements sampled")
	if phase != "before":
		_check(label_heights.size() == 1, "all city plates have one height")
		_check(missing.is_empty() and overlaps.is_empty(), "all interior city plates are present and disjoint")
		_check(worst_drift <= 1.0, "all marker foundations remain at their geographic points")
		for id: String in seen:
			_check(minimum_width[id] >= (18.0 if id == CAPITAL else 14.0), "readable marker footprint of " + id)
			_check(max_jump.get(id, 0.0) <= 3.0, "smooth label offset of " + id)
	print("Settlement layout | %d/%d checks passed" % [checks - failures, checks])
	quit(int(failures > 0))


func _open_atlas(slot: String) -> void:
	if is_instance_valid(atlas):
		atlas.queue_free()
		await _wait(2)
	atlas = ATLAS.instantiate()
	atlas.slot_path = slot
	root.add_child(atlas)
	root.title = "Rise of Khanate VIS — " + phase
	await _wait(5)


func _zoom_sweep(cluster: Vector2) -> void:
	atlas.camera.focus_on(cluster, 1.0)
	last_offset.clear()
	await _wait(3)
	var pivot: Vector2 = atlas.camera.map_area().get_center()
	for direction in [MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN]:
		for step in 11:
			_mouse(direction, pivot, true)
			for frame in 12:
				await process_frame
				_audit(true)
			if phase == "after" and step in [1, 3, 5, 8]:
				await _capture("zoom-%s-%02d" % ["in" if direction == MOUSE_BUTTON_WHEEL_UP else "out", step])
		if direction == MOUSE_BUTTON_WHEEL_UP:
			await _sample("04-maximum")
			_check(is_equal_approx(atlas.camera.zoom.x, maxf(atlas.camera.fit_zoom * 5.8, 3.0)), "mouse wheel reaches maximum zoom")
	var before_drag: Vector2 = atlas.camera.global_position
	_mouse(MOUSE_BUTTON_RIGHT, pivot, true)
	for step in 24:
		var event := InputEventMouseMotion.new()
		event.position = pivot + Vector2(4, -2) * (step + 1)
		event.relative = Vector2(4, -2)
		root.push_input(event, true)
		await process_frame
		_audit(true)
	_mouse(MOUSE_BUTTON_RIGHT, pivot + Vector2(96, -48), false)
	_check(atlas.camera.global_position.distance_to(before_drag) > 10.0, "right-button drag pans the camera")


func _check_sharbakty_edges(city_position: Vector2) -> void:
	atlas.camera.restore_view({"x": city_position.x, "y": city_position.y, "zoom_ratio": 100.0, "overview": false})
	await _sample("sharbakty-max")
	var area: Rect2 = atlas.camera.map_area()
	var marker: SettlementMarker = atlas.labels.markers[SHARBAKTY]
	for point in [Vector2(area.get_center().x, area.position.y + 8.0),
			Vector2(area.end.x - 8.0, area.get_center().y),
			Vector2(area.get_center().x, area.end.y - 8.0),
			Vector2(area.position.x + 26.0, area.get_center().y)]:
		atlas.camera.pan(point - marker.geographic_screen)
		await _wait(3)
		_check(marker.geographic_screen.distance_to(point) <= 1.0
			and marker.visible and marker.shape_at_screen.intersection(area).size.x >= 12.0,
			"Sharbakty remains visible at map edge %s" % point)
		_audit()
		if point.y == area.position.y + 8.0:
			await _capture("sharbakty-top")


func _mouse(button: MouseButton, at: Vector2, pressed: bool) -> void:
	var event := InputEventMouseButton.new()
	event.button_index = button
	event.position = at
	event.pressed = pressed
	root.push_input(event, true)


func _audit(track_motion := false) -> void:
	var transform := root.get_canvas_transform()
	var area: Rect2 = atlas.camera.map_area()
	var current_offsets := {}
	var plates: Array[Rect2] = []
	for town in atlas.world.cities:
		var id: String = town["id"]
		var at: Vector2 = transform * town["position"]
		if not area.has_point(at):
			continue
		var marker: SettlementMarker = atlas.labels.markers[id]
		var foundation := marker.shape_at_screen.position + marker.shape_at_screen.size * SettlementMarker.FOUNDATION
		var screen := root.get_screen_transform()
		worst_drift = maxf(worst_drift, (screen * at).distance_to(screen * foundation))
		seen[id] = true
		samples += 1
		minimum_width[id] = minf(minimum_width.get(id, INF), marker.shape_at_screen.size.x if marker.visible else 0.0)
		var rect: Rect2 = atlas.labels.label_hits.get(id, Rect2())
		if not rect.has_area():
			if area.grow(-112).has_point(at):
				missing[id] = missing.get(id, 0) + 1
			continue
		if phase != "before":
			for other in plates:
				if other.intersects(rect):
					overlaps[id] = overlaps.get(id, 0) + 1
		plates.append(rect)
		label_heights[rect.size.y] = true
		current_offsets[id] = rect.get_center() - at
		if track_motion and last_offset.has(id):
			max_jump[id] = maxf(max_jump.get(id, 0.0), current_offsets[id].distance_to(last_offset[id]))
	if track_motion:
		last_offset = current_offsets


func _sample(name: String) -> void:
	await _wait(4)
	_audit()
	await _capture(name)


func _capture(name: String) -> void:
	if output.is_empty() or DisplayServer.get_name() == "headless":
		return
	await RenderingServer.frame_post_draw
	var image := root.get_texture().get_image()
	var size := "%dx%d" % [image.get_width(), image.get_height()]
	var path := output.path_join("%s-%s-%s.jpg" % [phase, name, size])
	_check(image.get_size() == root.size and image.save_jpg(path, 0.92) == OK, "saved frame " + name + " at " + size)


func _wait(frames: int) -> void:
	for frame in frames:
		await process_frame


func _check(ok: bool, message: String) -> void:
	checks += 1
	if not ok:
		failures += 1
		push_error(message)
