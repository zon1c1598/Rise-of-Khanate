extends SceneTree
## Real native widgets drive a private saved game and the isolated rules sandbox.

var checks := 0
var failures := 0
var _directory := "user://test_ui_" + CampaignSession.new_id()
var _slot := _directory + "/active.json"
var _destination := ""
var _resolution := ""


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var args := OS.get_cmdline_user_args()
	_destination = args[0] if not args.is_empty() else ""
	if not _destination.is_empty() and DisplayServer.get_name() == "headless":
		push_error("Screenshots require a graphical window.")
		quit(1)
		return
	var atlas := await _open("res://scenes/atlas.tscn")
	_resolution = "%dx%d" % [root.size.x, root.size.y]
	_check(atlas.loaded and atlas.hud.menu_overlay.visible, "Ordinary game opens a campaign menu")
	_check(atlas.session.state.is_empty() and not FileAccess.file_exists(_slot), "Opening the menu creates no slot")
	_check(atlas.hud.snapshot_buttons.is_empty() and atlas.hud.supply_button == null and atlas.hud.retreat_button == null,
		"Normal game exposes neither snapshots nor test events")
	_click(atlas.hud.new_button)
	await _frames()
	_check(not atlas.hud.menu_overlay.visible and atlas.campaign.count == 5, "Start a real campaign from the menu")
	_check(FileAccess.file_exists(_slot) and atlas.hud.fortress_count.text.begins_with("1 из 11"), "Founding save and progress agree")
	_check(atlas.hud.historical_max.text.contains("рекорд 5") and atlas.hud.historical_max.text.contains("км²"),
		"Area and historical record are visible")
	_check(atlas.expansion_plan["cost"] == 20 and atlas.hud.plan_target.text.contains("Атамекен"),
		"Preview lists the next fortress and price")
	_check(atlas.layers._plan_ids == atlas.expansion_plan["cells"], "The same plan highlights cells on the map")
	_check(atlas.labels.label_hits.size() == 11, "Campaign overlay preserves overview settlement labels")
	_check(atlas.hud.plan_details.text.contains(str(atlas.expansion_plan["frontier"])), "Shows neighboring cells count")
	if not _destination.is_empty():
		for control: Control in [atlas.hud.inspector_panel, atlas.hud.expand_button, atlas.hud.journal_button,
				atlas.hud.historical_max, atlas.hud.quantity_picker, atlas.hud.plan_target]:
			_check(root.get_visible_rect().encloses(control.get_global_rect()), "Fits viewport: " + control.get_class())
	await _capture("01-start-and-preview")

	atlas.focus_city("kz_pvl_atameken")
	await _frames()
	_check(atlas.hud.selected_control.text.contains("Нейтральная"), "Atameken opens in a neutral state")
	for click in 6:
		_click(atlas.hud.expand_button)
	_check(atlas.campaign.count == 6 and atlas.session.state["resources"]["power"] == 290
		and atlas.session.state["operation_ids"].size() == 1, "Rapid clicks commit exactly one acquisition")
	_check(atlas.hud.selected_control.text.contains("Под знаменем") and atlas.hud.notice_image.visible,
		"Fortress card and illustrated notice update with ownership")
	_check(atlas.hud.expand_button.disabled and atlas.layers._plan_ids.is_empty(), "Animation locks commands and hides the next plan")
	await _delay(0.58)
	await _capture("02-atameken-captured")
	await _until_unlocked(atlas)
	_check(is_equal_approx(atlas.campaign.visual_control(atlas.selected_city["cell_id"]), 1.0), "Atameken banner finishes the takeover")
	atlas.focus_city("kz_pvl_aksu")
	_pick_quantity(atlas, 3)
	_check(atlas.expansion_plan["cells"].size() == 3 and atlas.expansion_plan["fortresses"].has("kz_pvl_aksu"),
		"Quantity selector previews a route of three cells including Aksu")
	_click(atlas.hud.expand_button)
	_check(atlas.campaign.count == 9 and atlas.hud.selected_control.text.contains("Под знаменем"),
		"Group acquisition updates the selected Aksu card")
	await _until_unlocked(atlas)
	await _capture("03-group-and-aksu")
	_click(atlas.hud.journal_button)
	await _frames()
	_check(atlas.hud.journal_panel.visible and atlas.hud.journal_list.item_count == atlas.session.state["history"].size()
		and atlas.hud.journal_detail.text.contains("Клетки"), "Journal presents the saved events and affected cell IDs")
	await _capture("04-journal")
	var previous: Dictionary = atlas.session.state.duplicate(true)

	atlas = await _open("res://scenes/atlas.tscn")
	_check(atlas.hud.resume_button.visible, "Restart offers a verified saved campaign")
	_click(atlas.hud.new_button)
	_check(atlas.hud.menu_overlay.visible and atlas.hud.new_button.text.contains("Подтвердить"),
		"New game requests confirmation when a slot exists")
	_click(atlas.hud.menu_close_button)
	_check(atlas.hud.resume_button.visible and atlas.hud.menu_overlay.visible, "Cancel replacement keeps the existing slot")
	_click(atlas.hud.resume_button)
	await _frames()
	_check(atlas.session.state == previous and atlas.campaign.count == 9, "Resume restores map, resources and history")
	var saved_bytes := FileAccess.get_file_as_string(_slot)

	atlas = await _open("res://scenes/atlas_sandbox.tscn")
	_check(atlas.hud.mode_label.text.to_lower().contains("песочница") and atlas.session.state["holdings"].size() == 5,
		"Rules sandbox starts separately")
	_check(atlas.hud.supply_button.visible and atlas.hud.retreat_button.disabled, "Sandbox exposes only valid test events")
	atlas.focus_city("kz_pvl_atameken")
	await _frames()
	_click(atlas.hud.supply_button)
	_check(atlas.session.state["resources"]["power"] == 510, "Sandbox test grant adds 200 military power")
	await _until_unlocked(atlas)
	_click(atlas.hud.expand_button)
	await _until_unlocked(atlas)
	var record: Dictionary = atlas.session.state["fortress_records"]["kz_pvl_atameken"].duplicate(true)
	_click(atlas.hud.retreat_button)
	await _delay(0.46)
	_check(atlas.campaign.count == 5 and atlas.hud.selected_control.text.contains("Нейтральная"),
		"Retreat returns a fortress to neutral and updates the active card")
	_check(atlas.hud.notice_delta.text.contains("нейтральной") and atlas.hud.historical_max.text.contains("рекорд 6"),
		"Retreat notice and historical peak agree")
	await _capture("05-fortress-lost")
	await _until_unlocked(atlas)
	_check(is_zero_approx(atlas.campaign.visual_control(atlas.selected_city["cell_id"])), "Retreat removes the fortress banner")
	_click(atlas.hud.expand_button)
	await _delay(0.52)
	_check(atlas.campaign.count == 6 and atlas.hud.selected_control.text.contains("Под знаменем")
		and atlas.session.state["fortress_records"]["kz_pvl_atameken"] == record, "Reacquisition restores control and preserves first reward record")
	await _capture("06-fortress-reclaimed")
	await _until_unlocked(atlas)
	_click(atlas.hud.journal_button)
	await _frames()
	_check(_journal_contains(atlas, "Возвращение земель") and _journal_contains(atlas, "Потеря крепости"),
		"Chronicle contains both recapture and loss")
	await _capture("07-sandbox-journal")
	_check(FileAccess.get_file_as_string(_slot) == saved_bytes, "Sandbox never writes to the normal campaign slot")

	var file := FileAccess.open(_slot, FileAccess.WRITE)
	file.store_string("{ truncated")
	file.close()
	atlas = await _open("res://scenes/atlas.tscn")
	_check(not atlas.hud.resume_button.visible and atlas.hud.recover_button.visible
		and atlas.hud.menu_status.text.contains("повреждено"), "Corruption shows a recovery action and explanation")
	await _capture("08-recovery-menu")
	_click(atlas.hud.recover_button)
	_check(atlas.session.state["holdings"].size() == 6 and atlas.campaign.count == 6,
		"UI recovers the previous verified save and refreshes the map")
	_cleanup()
	print("Campaign UI | %s | window %s | %d/%d checks passed" % [
		DisplayServer.get_name(), _resolution, checks - failures, checks,
	])
	quit(0 if failures == 0 else 1)


func _open(scene: String) -> Node:
	if current_scene != null:
		var outgoing := current_scene
		current_scene = null
		outgoing.queue_free()
		await process_frame
	var packed: PackedScene = load(scene)
	var atlas := packed.instantiate()
	atlas.balance_enabled = false
	atlas.slot_path = _slot
	root.add_child(atlas)
	current_scene = atlas
	await _frames()
	return atlas


func _pick_quantity(atlas: Node, count: int) -> void:
	atlas.hud.quantity_picker.select(count - 1)
	atlas.hud.quantity_picker.item_selected.emit(count - 1)


func _journal_contains(atlas: Node, title: String) -> bool:
	for index in atlas.hud.journal_list.item_count:
		if atlas.hud.journal_list.get_item_text(index).contains(title):
			return true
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


func _frames() -> void:
	for index in 3:
		await process_frame


func _until_unlocked(atlas: Node) -> void:
	var limit := Time.get_ticks_msec() + 3500
	while atlas._input_locked and Time.get_ticks_msec() < limit:
		await process_frame


func _delay(seconds: float) -> void:
	if not _destination.is_empty():
		await create_timer(seconds).timeout


func _capture(label: String) -> void:
	if _destination.is_empty():
		return
	await _frames()
	await RenderingServer.frame_post_draw
	var image := root.get_texture().get_image()
	var path := _destination.path_join("%s-%s.jpg" % [label, _resolution])
	_check(image.get_size() == root.size and image.save_jpg(path, 0.91) == OK, "Native capture " + path.get_file())


func _cleanup() -> void:
	var directory := DirAccess.open(_directory)
	if directory == null:
		return
	for file in directory.get_files():
		directory.remove(file)
	DirAccess.remove_absolute(ProjectSettings.globalize_path(_directory))


func _check(condition: bool, label: String) -> void:
	checks += 1
	if condition:
		print("PASS ", label)
	else:
		failures += 1
		push_error(label)
