extends SceneTree
## Headless UI tests, plus capture of the same running Windows-targeted scene on Linux X11.

var failures := 0
var checks := 0
var _atlas: Node
var _destination := ""
var _resolution := ""


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var args := OS.get_cmdline_user_args()
	_destination = args[0] if not args.is_empty() else ""
	if not _destination.is_empty() and DisplayServer.get_name() == "headless":
		push_error("Screenshots require a graphical display.")
		quit(1)
		return

	var start_usec := Time.get_ticks_usec()
	change_scene_to_file("res://scenes/atlas_demo.tscn")
	await _frames()
	_atlas = current_scene
	_check(_atlas != null and _atlas.loaded, "Main atlas scene loads")
	if failures > 0:
		quit(1)
		return
	await _frames()
	var atlas := _atlas
	var camera = atlas.camera
	var hud = atlas.hud
	var campaign = atlas.campaign
	_resolution = "%dx%d" % [root.size.x, root.size.y]
	var fit_bounds: Rect2 = camera.map_area()

	_check(atlas.world.cells.size() == 160, "160 cells available in Godot")
	_check(atlas.world.cities.size() == 11, "11 settlement sprites available")
	_check(atlas.world.start_ids.size() == 5, "5 starting cells available")
	_check(atlas.selected_city.get("id") == "kz_pvl_pavlodar", "Initial selection is Pavlodar")
	_check(atlas.world.roads.size() == 41, "41 regional road segments load")
	_check(atlas.world.lake_references.size() == 3, "Three Bayanaul lake reference anchors load")
	_check(campaign.count == 5 and hud.progress_bar.value == 5, "Startup progress shows five cells")
	_check(hud.resource_values.size() == 4 and hud.resource_values[0].text == "460", "Four synthetic resource values load")
	for slug in ["atameken", "aksu"]:
		var signed_city: Dictionary = atlas.world.cities_by_id["kz_pvl_" + slug]
		_check(not campaign.controls(signed_city["cell_id"]), "Starts neutral: " + slug)
	_check(campaign.controls(atlas.selected_city["cell_id"]), "Capital is controlled at start")
	_check(not atlas.layers.grid_layer.visible and not hud.grid_button.button_pressed, "Grid starts hidden")
	var capital: SettlementMarker = atlas.labels.markers["kz_pvl_pavlodar"]
	var suburb: SettlementMarker = atlas.labels.markers["kz_pvl_atameken"]
	var capital_fit_width := capital.shape_at_screen.size.x
	_check_capital_pair(atlas, capital, suburb, "overview")
	var scenery: SceneryTiles = atlas.layers.scenery
	var tiles_at_fit := scenery.visible_tiles
	_check(tiles_at_fit > 0 and tiles_at_fit <= scenery.tile_count, "Baked landscape loads visible tiles")
	_check(scenery.ground != scenery.relief, "Ground and relief are separate layers")
	for label in atlas.layers.surroundings["labels"]:
		_check(atlas.world.cell_at(WorldDefinition.point(label["position"])).is_empty(),
			"Neighbouring label has no claimable cell: " + label["name"])
	var nav_style: StyleBox = hud.fit_button.get_theme_stylebox("normal")
	_check(nav_style != hud.fit_button.get_theme_stylebox("hover")
		and nav_style != hud.fit_button.get_theme_stylebox("pressed"), "Navigation button has distinct interaction states")

	if not _destination.is_empty():
		await RenderingServer.frame_post_draw
		print("PERF scene request through first rendered frame: %.1f ms" % ((Time.get_ticks_usec() - start_usec) / 1000.0))
		_check(atlas.labels.label_hits.size() == 11, "All 11 settlement captions fit the overview")
		_check(root.get_visible_rect().encloses(hud.inspector_panel.get_global_rect()), "Fortress card fits the viewport")
		_check(root.get_visible_rect().encloses(fit_bounds), "Map view fits the viewport")
		await _capture("01-overview-5")

	var target_city: Dictionary = atlas.world.cities_by_id["kz_pvl_sharbakty"]
	_click_at(root.get_canvas_transform() * target_city["position"])
	await _frames()
	_check(atlas.selected_city.get("id") == target_city["id"], "Click on original anchor selects Sharbakty")
	_check(hud.coordinates.text.begins_with("52.48941"), "Fortress card shows original coordinates")
	_check(hud.portrait.visible and hud.portrait.texture != null, "Fortress card displays illustration")
	_click(hud.close_card_button)
	_check(not hud.inspector_panel.visible, "Fortress card collapses")
	_click_at(root.get_canvas_transform() * target_city["position"])
	_check(hud.inspector_panel.visible, "Selecting fortress restores card")

	var pivot: Vector2 = camera.map_area().get_center() + Vector2(60, 40)
	var world_pivot: Vector2 = root.get_canvas_transform().affine_inverse() * pivot
	var previous_zoom: float = camera.zoom.x
	_mouse_button(MOUSE_BUTTON_WHEEL_UP, pivot, true)
	_mouse_button(MOUSE_BUTTON_WHEEL_UP, pivot, false)
	await create_timer(0.48).timeout
	_check(camera.zoom.x > previous_zoom, "Mouse wheel zooms the map")
	_check((root.get_canvas_transform() * world_pivot).distance_to(pivot) < 0.7, "Zoom stays anchored to cursor")

	var map_center: Vector2 = camera.get_screen_center_position()
	_mouse_button(MOUSE_BUTTON_RIGHT, pivot, true)
	var drag := InputEventMouseMotion.new()
	drag.position = pivot + Vector2(48, 24)
	drag.relative = Vector2(48, 24)
	drag.button_mask = MOUSE_BUTTON_MASK_RIGHT
	root.push_input(drag, true)
	_mouse_button(MOUSE_BUTTON_RIGHT, drag.position, false)
	_check(camera.get_screen_center_position().distance_to(map_center) > 30, "Right drag pans and releases camera")

	_click(hud.grid_button)
	_check(atlas.layers.grid_layer.visible, "Grid can be shown")
	_click(hud.grid_button)
	_check(not atlas.layers.grid_layer.visible, "Grid can be hidden")
	_click(hud.options_button)
	await _frames()
	_check(hud.layers_panel.visible, "Layer controls open")
	_click(hud.layer_buttons[&"water"])
	_check(not atlas.layers.water_layer.visible and not atlas.labels.water_enabled, "Water toggle hides geometry and captions")
	_click(hud.layer_buttons[&"water"])
	_check(atlas.layers.water_layer.visible and atlas.labels.water_enabled, "Water toggle restores geometry and captions")
	_click(hud.layer_buttons[&"roads"])
	_check(not atlas.layers.road_layer.visible, "Road toggle hides roads and crossings")
	_click(hud.layer_buttons[&"roads"])
	_check(atlas.layers.road_layer.visible, "Road toggle restores roads")
	_click(hud.layer_buttons[&"order"])
	_check(atlas.labels.order_enabled, "Demonstration order can be shown")
	_click(hud.layer_buttons[&"order"])
	_click(hud.layer_buttons[&"motion"])
	_check(campaign.reduced_motion and camera.reduced_motion, "Reduced motion reaches animation and camera")
	_click(hud.layer_buttons[&"motion"])
	_click(hud.layer_buttons[&"settlements"])
	_check(not atlas.labels.labels_enabled, "Settlement toggle hides markers and captions")
	_click(hud.layer_buttons[&"settlements"])
	_check(atlas.labels.labels_enabled, "Settlement toggle restores markers")
	_click(hud.options_button)

	_click(hud.capital_button)
	_check(atlas.selected_city.get("id") == "kz_pvl_pavlodar", "Capital button restores Pavlodar")
	_check(camera.zoom.x > camera.fit_zoom, "Capital button focuses the map")
	await _frames()
	_check_capital_pair(atlas, capital, suburb, "close-up")
	_check(capital.shape_at_screen.size.x > capital_fit_width, "Fortress artwork grows on zoom")
	_check(scenery.visible_tiles < tiles_at_fit, "Close-up culls distant tiles")
	var water: ShaderMaterial = atlas.layers.water_layer.material
	_check(water.get_shader_parameter("flow_amount") > 0.0, "Close-up enables lightweight river motion")
	camera.reduced_motion = true
	await _frames()
	_check(is_zero_approx(water.get_shader_parameter("flow_amount")), "Reduced motion disables the river animation")
	camera.reduced_motion = false

	var unique_portraits := {}
	for slug in ["atameken", "aksu", "ekibastuz"]:
		atlas.select_city(atlas.world.cities_by_id["kz_pvl_" + slug])
		unique_portraits[hud.portrait.texture.resource_path] = true
	_check(unique_portraits.size() == 3, "Atameken, Aksu and Ekibastuz have distinct portraits")
	atlas.select_city(atlas.world.cities_by_id[capital.id])
	await _capture("02-pavlodar")
	for entry in [["atameken", "03-atameken"], ["aksu", "04-aksu"], ["bayanaul", "05-bayanaul"]]:
		var id: String = "kz_pvl_" + entry[0]
		hud.city_requested.emit(id)
		var city: Dictionary = atlas.world.cities_by_id[id]
		_check(atlas.selected_cell.get("id") == city["cell_id"], "Fortress focus selects its cell: " + entry[0])
		_check((root.get_canvas_transform() * city["position"]).distance_to(camera.map_area().get_center()) < 1.0,
			"Original anchor is the camera target: " + entry[0])
		await _capture(entry[1])

	var home := InputEventKey.new()
	home.keycode = KEY_HOME
	home.pressed = true
	root.push_input(home, true)
	_check(is_equal_approx(camera.zoom.x, camera.fit_zoom), "Home resets the extent")
	_click(hud.options_button)
	await _frames()
	_click(hud.layer_buttons[&"settlements"])
	_click(hud.options_button)
	var target_cell: Dictionary = atlas.world.cells_by_id[atlas.world.expansion_order[8]]
	_click_at(root.get_canvas_transform() * target_cell["position"])
	_check(atlas.selected_city.is_empty() and atlas.selected_cell.get("id") == target_cell["id"], "Land click selects a specific cell")
	_click(hud.options_button)
	await _frames()
	_click(hud.layer_buttons[&"settlements"])
	_click(hud.options_button)
	atlas.select_city(atlas.world.cities_by_id["kz_pvl_pavlodar"])

	for size in [40, 80, 160]:
		var previous: int = campaign.count
		_click(hud.snapshot_buttons[size])
		_check(campaign.count == size and hud.progress_bar.value == size, "Demo snapshot updates progress: %d" % size)
		_check(campaign.previous_count == previous and campaign.animating(), "Acquisition starts a timed transition: %d" % size)
		if not _destination.is_empty():
			await create_timer(CampaignPreview.DURATION + 0.12).timeout
			await _capture("06-state-%d" % size)
	var late_city: Dictionary = atlas.world.cities_by_id["kz_pvl_zhelezinka"]
	var late_cell: String = late_city["cell_id"]
	var late_rank: int = atlas.world.expansion_order.find(late_cell)
	_check(late_rank >= 80 and late_rank < 160, "Banner test uses an acquisition at the last snapshot")
	campaign.elapsed = 0.0
	_check(is_zero_approx(campaign.visual_control(late_cell)), "New fortress banner starts hidden")
	campaign.elapsed = CampaignPreview.DURATION * 0.55
	var reveal: float = campaign.visual_control(late_cell)
	_check(reveal > 0.0 and reveal < 1.0, "Fortress banner fades in during acquisition")
	campaign.elapsed = CampaignPreview.DURATION
	_check(campaign.showing_recent() and is_equal_approx(campaign.visual_control(late_cell), 1.0),
		"After acquisition, cells remain highlighted and the fortress is controlled")
	_check(hud.fortress_count.text.begins_with("11 из 11"), "Complete snapshot owns all eleven settlements")
	_click(hud.retreat_button)
	_check(campaign.count == 80 and campaign.previous_count == 160 and campaign.animating(), "Retreat removes land via a timed transition")
	_check(hud.notice_title.text == "Отступление", "Retreat feedback appears in the UI")
	_check(is_equal_approx(campaign.visual_control(late_cell), 1.0), "Retreat initially preserves the departing banner")
	if not _destination.is_empty():
		await create_timer(0.52).timeout
		await _capture("07-retreat-160-to-80")
		await create_timer(CampaignPreview.DURATION).timeout
		await _measure_frames()
	campaign.elapsed = CampaignPreview.DURATION
	_check(is_zero_approx(campaign.visual_control(late_cell)) and not campaign.showing_recent(),
		"Lost fortress returns to neutral and receives no acquisition highlight")

	print("Godot visual atlas | %s | window %s | %d/%d checks passed" % [
		DisplayServer.get_name(), _resolution, checks - failures, checks,
	])
	quit(0 if failures == 0 else 1)


func _check_capital_pair(atlas: Node, capital: SettlementMarker, suburb: SettlementMarker, view: String) -> void:
	_check(capital.visible and suburb.visible and capital.shape_at_screen.size.x >= 18.0
		and suburb.shape_at_screen.size.x >= 14.0, "Both geographic markers are legible in " + view)
	var disjoint := not capital.shape_at_screen.intersects(suburb.shape_at_screen)
	var suburb_above_capital := is_zero_approx(suburb._art_opacity) and suburb.z_index > capital.z_index
	_check(disjoint or suburb_above_capital, "Artwork is disjoint or the compact suburb remains in front in " + view)
	for marker in [capital, suburb]:
		var true_anchor: Vector2 = root.get_canvas_transform() * atlas.world.cities_by_id[marker.id]["position"]
		_check(marker.geographic_screen.is_equal_approx(true_anchor), "Unmoved anchor for %s in %s" % [marker.id, view])
		_click_at(true_anchor)
		_check(atlas.selected_city.get("id") == marker.id, "Select true anchor for %s in %s" % [marker.id, view])
		_click_at(marker.shape_at_screen.get_center())
		_check(atlas.selected_city.get("id") == marker.id, "Select artwork for %s in %s" % [marker.id, view])
	atlas.select_city(atlas.world.cities_by_id[capital.id])


func _frames() -> void:
	await process_frame
	await process_frame


func _mouse_button(button: MouseButton, position: Vector2, pressed: bool) -> void:
	var event := InputEventMouseButton.new()
	event.button_index = button
	event.position = position
	event.global_position = position
	event.pressed = pressed
	root.push_input(event, true)


func _click(control: Control) -> void:
	_click_at(control.get_global_rect().get_center())


func _click_at(position: Vector2) -> void:
	_mouse_button(MOUSE_BUTTON_LEFT, position, true)
	_mouse_button(MOUSE_BUTTON_LEFT, position, false)


func _capture(name: String) -> void:
	if _destination.is_empty():
		return
	await _frames()
	await RenderingServer.frame_post_draw
	var image := root.get_texture().get_image()
	var filename := "%s-%s.jpg" % [name, _resolution]
	_check(image.get_size() == root.size, "Capture size verified: " + filename)
	_check(image.save_jpg(_destination.path_join(filename), 0.94) == OK, "Saved " + filename)


func _measure_frames() -> void:
	var intervals: Array[float] = []
	var previous := Time.get_ticks_usec()
	for index in 48:
		await RenderingServer.frame_post_draw
		var tick := Time.get_ticks_usec()
		intervals.append((tick - previous) / 1000.0)
		previous = tick
	intervals.sort()
	var average := 0.0
	for interval in intervals:
		average += interval / intervals.size()
	print("PERF steady overview, 48 rendered frames: mean %.2f ms / %.1f FPS, median %.2f ms, p95 %.2f ms" % [
		average, 1000.0 / average, intervals[24], intervals[45],
	])


func _check(condition: bool, description: String) -> void:
	checks += 1
	if condition:
		print("PASS ", description)
	else:
		failures += 1
		push_error(description)
