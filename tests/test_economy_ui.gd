extends SceneTree

var checks := 0
var failures := 0
var atlas: Node
var destination := ""
var dimensions := ""
var slot := "user://test_economy_ui_" + CampaignSession.new_id() + "/active.json"


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var args := OS.get_cmdline_user_args()
	destination = args[0] if not args.is_empty() else ""
	var record := destination == "record"
	if not destination.is_empty() and DisplayServer.get_name() == "headless":
		quit(1)
		return
	if not record:
		await _open("res://scenes/atlas.tscn")
		_click(atlas.hud.new_button)
		await _frames()
		_click(atlas.hud.treasury_button)
		await _frames()
		var live: EconomyPanel = atlas.hud.economy_panel
		_check(live.visible and live.grant_button == null and live.day_buttons.is_empty(),
			"Ordinary treasury exposes no synthetic controls")
		_check(live.forecast.text.contains("155") and live.strongholds.text.contains("Павлодар"),
			"Live panel shows purchasing projection and controlled fortress")
		if not destination.is_empty():
			_check(root.get_visible_rect().encloses(live.get_global_rect()), "Live panel fits window")
			await _capture("01-live-treasury")
	var was_saved := FileAccess.get_file_as_string(slot)
	await _open("res://scenes/atlas_sandbox.tscn")
	atlas.focus_city("kz_pvl_atameken")
	await _frames()
	if record:
		await RenderingServer.frame_post_draw
		print("ECONOMY WALKTHROUGH READY")
		await create_timer(1.35).timeout
	_click(atlas.hud.treasury_button)
	await _frames()
	var panel: EconomyPanel = atlas.hud.economy_panel
	var game: CampaignSession = atlas.session
	_check(panel.visible and panel.day_buttons.size() == 3, "Sandbox opens the economy with time profiles")
	if not destination.is_empty() and not record:
		_check(root.get_visible_rect().encloses(panel.get_global_rect()), "Sandbox panel fits window")
	_click(panel.day_buttons[0])
	await _unlocked()
	_check(game.state["economy"]["day"] == 1 and game.state["resources"]["power"] == 382,
		"Play one confirmed day through the sandbox control")
	if record:
		await create_timer(1.8).timeout
	_click(panel.day_buttons[1])
	await _unlocked()
	_check(game.state["economy"]["day"] == 8 and panel.list.item_count > 10, "Replayable weekly input populates the ledger")
	var before: Dictionary = game.state.duplicate(true)
	_click(panel.replay_button)
	_check(game.state == before and panel.status.text.contains("уже учтена"), "Re-delivery displays a refusal and does not pay")
	_click(panel.convoy_button)
	await _unlocked()
	_check(panel.convoy_button.disabled and panel.convoy_button.text.contains("снаряжён"),
		"Convoy immediately updates the treasury and can only be bought once")
	_click(panel.discount)
	await _frames()
	_check(atlas.expansion_plan["cost"] == 18 and atlas.expansion_plan["logistics_cost"] == 1,
		"Logistics choice updates the map quote")
	if record:
		await create_timer(2.1).timeout
	else:
		await _capture("02-sandbox-history")
	_click(atlas.hud.treasury_button)
	await _frames()
	var power: int = game.state["resources"]["power"]
	_click(atlas.hud.expand_button)
	_click(atlas.hud.expand_button)
	_check(game.state["holdings"].size() == 6 and game.state["resources"]["power"] == power - 18
		and game.state["economy"]["day"] == 8, "Rapid expansion spends power only once and never advances the day")
	await _unlocked()
	if record:
		await create_timer(2.2).timeout
	else:
		await _capture("03-discounted-capture")
	_click(atlas.hud.retreat_button)
	_check(game.state["holdings"].size() == 5, "Sandbox retreat returns the opening frontier")
	await _unlocked()
	var provisions: int = game.state["resources"]["provisions"]
	if record:
		await create_timer(1.0).timeout
	_click(atlas.hud.expand_button)
	await _unlocked()
	_check(game.state["holdings"].size() == 6 and game.state["resources"]["provisions"] == provisions,
		"Reacquisition no longer credits the first fortress reward")
	if record:
		await create_timer(1.6).timeout
	_click(atlas.hud.treasury_button)
	await _frames()
	_click(panel.day_buttons[2])
	await _unlocked()
	_check(game.state["economy"]["day"] == 38 and panel.strongholds.text.contains("Атамекен"),
		"Month simulation advances thirty days and shows fortress bonuses")
	panel.resource_selector.select(0)
	_click(panel.grant_button)
	await _unlocked()
	_check(game.state["economy"]["ledger"].back()["kind"] == "sandbox" and panel.summary.text.contains("38"),
		"Individual resource grant remains isolated")
	if record:
		await create_timer(4.0).timeout
	else:
		await _capture("04-month-and-fortresses")
		_check(FileAccess.get_file_as_string(slot) == was_saved, "Sandbox leaves the ordinary slot byte-identical")
		_cleanup()
	print("Economy UI | %s | %s | %d/%d checks passed" % [DisplayServer.get_name(), dimensions, checks - failures, checks])
	quit(0 if failures == 0 else 1)


func _open(path: String) -> void:
	if current_scene != null:
		var outgoing := current_scene
		current_scene = null
		outgoing.queue_free()
		await process_frame
	var scene: PackedScene = load(path)
	atlas = scene.instantiate()
	atlas.balance_enabled = false
	atlas.slot_path = slot
	root.add_child(atlas)
	current_scene = atlas
	await _frames()
	dimensions = "%dx%d" % [root.size.x, root.size.y]


func _capture(name: String) -> void:
	if destination.is_empty():
		return
	await _frames()
	await RenderingServer.frame_post_draw
	var image := root.get_texture().get_image()
	_check(image.get_size() == root.size and image.save_jpg(destination.path_join("%s-%s.jpg" % [name, dimensions]), 0.91) == OK,
		"Captured " + name)


func _frames() -> void:
	for frame in 3:
		await process_frame


func _unlocked() -> void:
	var end := Time.get_ticks_msec() + 4000
	while atlas._input_locked and Time.get_ticks_msec() < end:
		await process_frame


func _click(control: Control) -> void:
	var position := control.get_global_rect().get_center()
	for press in [true, false]:
		var event := InputEventMouseButton.new()
		event.button_index = MOUSE_BUTTON_LEFT
		event.position = position
		event.global_position = position
		event.pressed = press
		root.push_input(event, true)


func _cleanup() -> void:
	var folder := DirAccess.open(slot.get_base_dir())
	if folder != null:
		for file in folder.get_files():
			folder.remove(file)
		DirAccess.remove_absolute(ProjectSettings.globalize_path(slot.get_base_dir()))


func _check(condition: bool, label: String) -> void:
	checks += 1
	if condition:
		print("PASS ", label)
	else:
		failures += 1
		push_error(label)
