extends SceneTree
## Run headless for behavior checks, or with X11/Wayland for real window captures.

var failures := 0
var checks := 0


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var args := OS.get_cmdline_user_args()
	var destination := args[0] if not args.is_empty() else ""
	if not destination.is_empty() and DisplayServer.get_name() == "headless":
		push_error("Screenshots require a graphical display.")
		quit(1)
		return

	change_scene_to_file("res://scenes/atlas.tscn")
	await process_frame
	await process_frame
	var atlas := current_scene
	_check(atlas != null and atlas.loaded, "Main atlas scene loads")
	if failures > 0:
		quit(1)
		return

	_check(atlas.world.cells.size() == 160, "160 cells available in Godot")
	_check(atlas.world.cities.size() == 11, "11 settlements available in Godot")
	_check(atlas.world.start_ids.size() == 5, "5 starting cells available in Godot")
	_check(atlas.selected_city.get("id") == "kz_pvl_pavlodar", "Initial selection is Pavlodar")
	if not destination.is_empty():
		await process_frame
		await RenderingServer.frame_post_draw
		_save_image(destination.path_join("01-overview-%dx%d.png" % [root.size.x, root.size.y]))
		_check(atlas.labels.label_hits.size() == 11, "All 11 city captions are visible in the overview")

	var target_city: Dictionary = atlas.world.cities_by_id["kz_pvl_sharbakty"]
	var location: Vector2 = root.get_canvas_transform() * target_city["position"]
	_mouse_button(MOUSE_BUTTON_LEFT, location, true)
	_mouse_button(MOUSE_BUTTON_LEFT, location, false)
	await process_frame
	_check(atlas.selected_city.get("id") == target_city["id"], "Map click selects Sharbakty")
	_check(atlas.hud.coordinates.text.begins_with("52.48941"), "Inspector shows source coordinates")

	var camera = atlas.camera
	var pivot: Vector2 = camera.map_area().get_center() + Vector2(60, 40)
	var world_pivot: Vector2 = root.get_canvas_transform().affine_inverse() * pivot
	var previous_zoom: float = camera.zoom.x
	_mouse_button(MOUSE_BUTTON_WHEEL_UP, pivot, true)
	_mouse_button(MOUSE_BUTTON_WHEEL_UP, pivot, false)
	await create_timer(0.48).timeout
	_check(camera.zoom.x > previous_zoom, "Mouse wheel zooms the map")
	_check((root.get_canvas_transform() * world_pivot).distance_to(pivot) < 0.6, "Zoom stays anchored to cursor")

	var map_center: Vector2 = camera.get_screen_center_position()
	_mouse_button(MOUSE_BUTTON_RIGHT, pivot, true)
	var drag := InputEventMouseMotion.new()
	drag.position = pivot + Vector2(48, 24)
	drag.relative = Vector2(48, 24)
	drag.button_mask = MOUSE_BUTTON_MASK_RIGHT
	root.push_input(drag, true)
	_mouse_button(MOUSE_BUTTON_RIGHT, drag.position, false)
	_check(camera.get_screen_center_position().distance_to(map_center) > 30, "Right drag pans and releases camera")

	var hud = atlas.hud
	var toggle: CheckButton = hud.layer_buttons[&"grid"]
	_click(toggle.get_global_rect().get_center())
	_check(not atlas.layers.grid_layer.visible, "Grid toggle hides grid")
	toggle = hud.layer_buttons[&"water"]
	_click(toggle.get_global_rect().get_center())
	_check(not atlas.layers.water_layer.visible and not atlas.labels.water_enabled, "Water toggle hides geometry and captions")
	_click(toggle.get_global_rect().get_center())
	_check(atlas.layers.water_layer.visible and atlas.labels.water_enabled, "Water toggle restores geometry and captions")
	toggle = hud.layer_buttons[&"settlements"]
	_click(toggle.get_global_rect().get_center())
	_check(not atlas.labels.labels_enabled, "Settlement toggle hides markers")
	_click(toggle.get_global_rect().get_center())
	_check(atlas.labels.labels_enabled, "Settlement toggle restores markers")

	hud.city_requested.emit("kz_pvl_atameken")
	var atameken: Dictionary = atlas.world.cities_by_id["kz_pvl_atameken"]
	_check(atlas.selected_cell.get("id") == atameken["cell_id"], "Inspector focuses the dedicated Atameken cell")
	_check((root.get_canvas_transform() * atameken["position"]).distance_to(camera.map_area().get_center()) < 1.0,
		"Focused settlement stays in the map area")
	toggle = hud.layer_buttons[&"order"]
	_click(toggle.get_global_rect().get_center())
	_check(atlas.labels.order_enabled, "Expansion order can be inspected")
	if not destination.is_empty():
		await process_frame
		await RenderingServer.frame_post_draw
		_save_image(destination.path_join("02-atameken-%dx%d.png" % [root.size.x, root.size.y]))

	var home := InputEventKey.new()
	home.keycode = KEY_HOME
	home.pressed = true
	root.push_input(home, true)
	_check(is_equal_approx(camera.zoom.x, camera.fit_zoom), "Home resets the extent")
	var target_cell: Dictionary = atlas.world.cells_by_id[atlas.world.expansion_order[8]]
	toggle = hud.layer_buttons[&"settlements"]
	_click(toggle.get_global_rect().get_center())
	_click(root.get_canvas_transform() * target_cell["position"])
	_check(atlas.selected_city.is_empty() and atlas.selected_cell.get("id") == target_cell["id"], "Land click selects the cell")

	print("Godot atlas | %s | window %dx%d | %d/%d checks passed" % [
		DisplayServer.get_name(), root.size.x, root.size.y, checks - failures, checks,
	])
	quit(0 if failures == 0 else 1)


func _mouse_button(button: MouseButton, position: Vector2, pressed: bool) -> void:
	var event := InputEventMouseButton.new()
	event.button_index = button
	event.position = position
	event.global_position = position
	event.pressed = pressed
	root.push_input(event, true)


func _click(position: Vector2) -> void:
	_mouse_button(MOUSE_BUTTON_LEFT, position, true)
	_mouse_button(MOUSE_BUTTON_LEFT, position, false)


func _save_image(filename: String) -> void:
	var image := root.get_texture().get_image()
	_check(image.get_size() == root.size, "Screenshot matches the rendered window")
	_check(image.save_png(filename) == OK, "Saved " + filename.get_file())


func _check(condition: bool, description: String) -> void:
	checks += 1
	if condition:
		print("PASS ", description)
	else:
		failures += 1
		push_error(description)
