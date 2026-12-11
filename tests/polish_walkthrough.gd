extends SceneTree
## Drives the native atlas through the same controls available to the player.

func _initialize() -> void:
	call_deferred("_play")


func _play() -> void:
	change_scene_to_file("res://scenes/atlas_demo.tscn")
	await process_frame
	await process_frame
	var atlas := current_scene
	if atlas == null or not atlas.loaded or DisplayServer.get_name() == "headless":
		push_error("The walkthrough requires the graphical atlas")
		quit(1)
		return
	await RenderingServer.frame_post_draw
	print("WALKTHROUGH READY")
	await create_timer(1.9).timeout
	var camera: Camera2D = atlas.camera
	var pivot: Vector2 = camera.map_area().get_center() + Vector2(20, -65)
	for step in 4:
		_button(MOUSE_BUTTON_WHEEL_UP, pivot, true)
		_button(MOUSE_BUTTON_WHEEL_UP, pivot, false)
		await create_timer(0.28).timeout
	await _drag(pivot, Vector2(96, -37))
	await create_timer(0.48).timeout
	_click(atlas.hud.capital_button.get_global_rect().get_center())
	if not _expect_city(atlas, "pavlodar"):
		return
	await create_timer(1.45).timeout
	var suburb: SettlementMarker = atlas.labels.markers["kz_pvl_atameken"]
	_click(suburb.shape_at_screen.get_center())
	if not _expect_city(atlas, "atameken"):
		return
	await create_timer(1.3).timeout
	var aksu: SettlementMarker = atlas.labels.markers["kz_pvl_aksu"]
	_click(aksu.shape_at_screen.get_center())
	if not _expect_city(atlas, "aksu"):
		return
	await create_timer(1.3).timeout
	var bayanaul: SettlementMarker = atlas.labels.markers["kz_pvl_bayanaul"]
	_click(atlas.hud.fit_button.get_global_rect().get_center())
	await process_frame
	await process_frame
	_click(bayanaul.shape_at_screen.get_center())
	if not _expect_city(atlas, "bayanaul"):
		return
	_click(atlas.hud.focus_button.get_global_rect().get_center())
	await create_timer(2.0).timeout
	_click(atlas.hud.fit_button.get_global_rect().get_center())
	await create_timer(0.65).timeout
	for count in [40, 80, 160]:
		_click(atlas.hud.snapshot_buttons[count].get_global_rect().get_center())
		if atlas.campaign.count != count:
			push_error("Snapshot button did not select %d" % count)
			quit(1)
			return
		await create_timer(2.7).timeout
	_click(atlas.hud.retreat_button.get_global_rect().get_center())
	if atlas.campaign.count != 80:
		push_error("Retreat button did not restore 80 cells")
		quit(1)
		return
	await create_timer(5.0).timeout
	quit()


func _expect_city(atlas: Node, slug: String) -> bool:
	if atlas.selected_city.get("id") == "kz_pvl_" + slug:
		return true
	push_error("The walkthrough failed to select " + slug)
	quit(1)
	return false


func _drag(start: Vector2, offset: Vector2) -> void:
	_button(MOUSE_BUTTON_RIGHT, start, true)
	for step in range(1, 13):
		var motion := InputEventMouseMotion.new()
		motion.position = start + offset * step / 12.0
		motion.global_position = motion.position
		motion.relative = offset / 12.0
		motion.button_mask = MOUSE_BUTTON_MASK_RIGHT
		root.push_input(motion, true)
		await create_timer(0.045).timeout
	_button(MOUSE_BUTTON_RIGHT, start + offset, false)


func _click(position: Vector2) -> void:
	_button(MOUSE_BUTTON_LEFT, position, true)
	_button(MOUSE_BUTTON_LEFT, position, false)


func _button(index: MouseButton, position: Vector2, pressed: bool) -> void:
	var event := InputEventMouseButton.new()
	event.button_index = index
	event.position = position
	event.global_position = position
	event.pressed = pressed
	root.push_input(event, true)
