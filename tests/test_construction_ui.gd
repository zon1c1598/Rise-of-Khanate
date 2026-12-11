extends SceneTree

var atlas: Node
var destination := ""
var record := false
var checks := 0
var errors := 0


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var args := OS.get_cmdline_user_args()
	destination = args[0] if not args.is_empty() else ""
	record = destination == "record"
	atlas = load("res://scenes/atlas_sandbox.tscn").instantiate()
	atlas.balance_enabled = false
	root.add_child(atlas)
	current_scene = atlas
	await _frames()
	atlas = current_scene
	var game: CampaignSession = atlas.session
	var panel: ConstructionPanel = atlas.hud.construction_panel
	if record:
		await RenderingServer.frame_post_draw
		print("BUILDING RECORDING READY")
		await create_timer(1.15).timeout
	_fund(game)
	_click(atlas.hud.construction_button)
	await _frames()
	_check(panel.visible and panel.cards.size() == 6, "six illustrated cards open from inspector")
	_check(root.get_visible_rect().encloses(panel.get_global_rect()), "panel fits viewport")
	await _capture("01-capital")
	_click(panel.cards["palace"]["button"])
	_click(panel.cards["palace"]["button"])
	await _unlock()
	_check(game.rules.construction.level(game.state, TerritoryCampaign.CAPITAL, "palace") == 1
		and panel.status.text.contains("500"), "double click posts only one building")
	_click(panel.cards["palace"]["button"])
	await _unlock()
	_check(game.rules.construction.level(game.state, TerritoryCampaign.CAPITAL, "palace") == 2, "upgrade from own card")
	await _capture("02-palace-upgrade")
	_click(panel.close_button)
	_click(atlas.hud.expand_button)
	await _unlock()
	atlas.focus_city("kz_pvl_atameken")
	await _frames()
	_fund(game)
	_click(atlas.hud.construction_button)
	await _frames()
	_click(panel.cards["farm"]["button"])
	await _unlock()
	_click(panel.cards["farm"]["button"])
	await _unlock()
	_check(panel.cards["farm"]["offer"]["level"] == 2, "Atameken farm upgraded with palace prerequisite")
	await _capture("03-developed")
	_click(panel.close_button)
	_click(atlas.hud.retreat_button)
	await _unlock()
	_click(atlas.hud.construction_button)
	await _frames()
	_check(panel.summary.text.contains("приостановлены") and panel.cards["farm"]["button"].disabled, "lost city displays preserved disabled building")
	await _capture("04-suspended")
	_click(panel.close_button)
	_click(atlas.hud.expand_button)
	await _unlock()
	_click(atlas.hud.construction_button)
	await _frames()
	_check(panel.cards["farm"]["offer"]["level"] == 2 and not panel.summary.text.contains("приостановлены"),
		"recaptured city reactivates the same level")
	await _capture("05-restored")
	print("Construction UI | %s | %d/%d checks passed" % [root.size, checks - errors, checks])
	if record:
		await create_timer(10.0).timeout
	quit(0 if errors == 0 else 1)


func _fund(game: CampaignSession) -> void:
	while game.state["resources"]["gold"] < 1500:
		var result := game.execute({"id":CampaignSession.new_id(),"kind":"test_supply","resource":"gold","at":CampaignSession.now(),"reason":"Учебная казна"})
		if not result["ok"]:
			break
	atlas._refresh_campaign()


func _frames() -> void:
	for frame in 4:
		await process_frame


func _unlock() -> void:
	var end := Time.get_ticks_msec() + 4500
	while atlas._input_locked and Time.get_ticks_msec() < end:
		await process_frame


func _click(target: Control) -> void:
	for pressed in [true, false]:
		var event := InputEventMouseButton.new()
		event.button_index = MOUSE_BUTTON_LEFT
		event.pressed = pressed
		event.position = target.get_global_rect().get_center()
		event.global_position = event.position
		root.push_input(event, true)


func _capture(name: String) -> void:
	if record:
		print("BUILDING PHASE ", name)
		await create_timer(1.85).timeout
	elif not destination.is_empty():
		await _frames()
		await RenderingServer.frame_post_draw
		var image := root.get_texture().get_image()
		_check(image.save_jpg(destination.path_join("%s-%dx%d.jpg" % [name, root.size.x, root.size.y]), 0.91) == OK, "capture " + name)


func _check(value: bool, label: String) -> void:
	checks += 1
	if value:
		print("PASS ", label)
	else:
		errors += 1
		push_error(label)
