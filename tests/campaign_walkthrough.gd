extends SceneTree
## Record the actual campaign widgets in the non-persistent rules sandbox.

func _initialize() -> void:
	call_deferred("_play")


func _play() -> void:
	change_scene_to_file("res://scenes/atlas_sandbox.tscn")
	for index in 4:
		await process_frame
	var atlas := current_scene
	if atlas == null or not atlas.loaded or DisplayServer.get_name() == "headless":
		push_error("Open the campaign walkthrough on a graphical display.")
		quit(1)
		return
	await RenderingServer.frame_post_draw
	print("CAMPAIGN WALKTHROUGH READY")
	await create_timer(1.7).timeout
	atlas.focus_city("kz_pvl_atameken")
	await create_timer(1.7).timeout
	_click(atlas.hud.expand_button)
	if not _expect(atlas, 6, true):
		return
	await create_timer(3.1).timeout
	_click(atlas.hud.retreat_button)
	if not _expect(atlas, 5, false):
		return
	await create_timer(3.1).timeout
	_click(atlas.hud.expand_button)
	if not _expect(atlas, 6, true):
		return
	await create_timer(3.0).timeout
	atlas.focus_city("kz_pvl_aksu")
	atlas.hud.quantity_picker.select(2)
	atlas.hud.quantity_picker.item_selected.emit(2)
	await create_timer(1.6).timeout
	_click(atlas.hud.expand_button)
	if not _expect(atlas, 9, true):
		return
	await create_timer(3.0).timeout
	_click(atlas.hud.journal_button)
	if not atlas.hud.journal_panel.visible:
		push_error("The chronicle did not open.")
		quit(1)
		return
	await create_timer(5.0).timeout
	quit()


func _expect(atlas: Node, count: int, controlled: bool) -> bool:
	if atlas.campaign.count == count and atlas.campaign.controls(atlas.selected_city["cell_id"]) == controlled:
		print("CAMPAIGN STEP ", count, " ", atlas.selected_city["name"], " ", controlled)
		return true
	push_error("The selected fortress and holdings disagree.")
	quit(1)
	return false


func _click(control: Control) -> void:
	var position := control.get_global_rect().get_center()
	for pressed in [true, false]:
		var event := InputEventMouseButton.new()
		event.button_index = MOUSE_BUTTON_LEFT
		event.position = position
		event.global_position = position
		event.pressed = pressed
		root.push_input(event, true)
