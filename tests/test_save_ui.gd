extends SceneTree

const SCENE := preload("res://scenes/atlas.tscn")
var atlas: Node
var slot := "user://test_stage07_ui_" + CampaignSession.new_id() + "/active.json"
var destination := ""
var checks := 0
var failures := 0


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() == 2 and args[0] == "close-fixture":
		await _close_fixture(args[1])
		return
	if not args.is_empty():
		destination = args[0]
	await _open()
	check(atlas.hud.resume_button.disabled and not FileAccess.file_exists(slot), "continue disabled without a save")
	click(atlas.hud.new_button)
	await frames()
	check(atlas.session.state["holdings"].size() == 5, "ordinary campaign starts")
	atlas.focus_city("kz_pvl_atameken")
	for i in 6:
		click(atlas.hud.expand_button)
	await wait_until(func(): return atlas.campaign.count == 6 and not atlas._input_locked)
	check(atlas.session.state["operation_ids"].size() == 1 and atlas.session.store.primary()["state"]["holdings"].size() == 6,
		"rapid clicks trigger a single durable capture")
	atlas.hud.grid_button.button_pressed = true
	atlas.hud.layer_buttons[&"motion"].button_pressed = true
	atlas.camera.pan(Vector2(22, -5))
	atlas.camera.zoom_at(atlas.camera.map_area().get_center(), 1.23)
	var view: Dictionary = atlas._save_view()
	var prior: int = atlas.session.store.primary()["generation"]
	atlas._next_autosave = Time.get_ticks_msec() - 1
	await wait_until(func(): return atlas.session.presentation == view)
	check(atlas.AUTOSAVE_MS == 60_000 and atlas.session.store.primary()["generation"] == prior + 1, "changed view saved by periodic monotonic rule")
	atlas._next_autosave = Time.get_ticks_msec() - 1
	await frames()
	check(atlas.session.store.primary()["generation"] == prior + 1, "clean timer tick does not write")
	await _open()
	click(atlas.hud.resume_button)
	await frames()
	var restored: Dictionary = atlas._save_view()
	check(atlas.camera.reduced_motion and atlas.hud.grid_button.button_pressed
		and atlas.selected_city["id"] == "kz_pvl_atameken" and absf(restored["camera"]["zoom_ratio"] - view["camera"]["zoom_ratio"]) <= 0.0002,
		"visible camera, scale, selection and preferences restore")
	atlas.camera.pan(Vector2(19, 11))
	click(atlas.hud.menu_button)
	await wait_until(func(): return atlas._save_menu_thread == null)
	click(atlas.hud.saves_button)
	await wait_until(func(): return atlas.hud.save_panel.visible and atlas._save_menu_thread == null)
	var panel: SavePanel = atlas.hud.save_panel
	if DisplayServer.get_name() != "headless":
		check(root.get_visible_rect().encloses(panel.get_global_rect()), "save manager fits target resolution")
	check(panel.progress.text.contains("6/160") and panel.progress.text.contains("формат 5"), "save manager presents version and progress")
	click(panel.manager_buttons[&"save"])
	await wait_until(func(): return panel.status.text == "Игра сохранена" and atlas._save_menu_thread == null)
	check(atlas.session.presentation == atlas._save_view() and panel.status.text == "Игра сохранена", "manual save commits dirty view and reports success")
	click(panel.manager_buttons[&"backup"])
	await wait_until(func(): return panel.status.text == "Резервная копия создана" and atlas._save_menu_thread == null)
	check(panel.records.any(func(copy): return copy["path"].get_file().begins_with("manual-")), "manual backup appears in manager")
	await snap("01-save-manager")
	var file := slot.get_base_dir() + "/share.rok-save"
	await atlas._on_save_action(&"export_path", file)
	check(FileAccess.file_exists(file), "portable export goes through menu action")
	var saved := FileAccess.get_sha256(slot)
	await atlas._on_save_action(&"import_path", file)
	check(panel.confirm.visible and panel.status.text.contains("формат 5"), "import displays metadata and requires confirmation")
	await snap("02-import-confirmation")
	click(panel.cancel)
	check(FileAccess.get_sha256(slot) == saved and panel.pending.is_empty(), "cancel import leaves current file intact")
	click(panel.restore)
	check(panel.confirm.visible and panel.pending["action"] == &"choose_backup"
		and FileAccess.get_sha256(slot) == saved, "restoring old progress requires confirmation")
	click(panel.cancel)
	var broken := FileAccess.open(slot, FileAccess.WRITE)
	broken.store_string("{ truncated")
	broken.close()
	await _open()
	check(atlas.hud.resume_button.disabled and atlas.hud.recover_button.visible, "damaged save offers valid backup")
	await snap("03-recovery-menu")
	click(atlas.hud.recover_button)
	await wait_until(func(): return atlas.hud.save_panel.confirm.visible)
	await frames()
	check(atlas.hud.save_panel.confirm.visible, "boot recovery presents the newest copy before replacing it")
	click(atlas.hud.save_panel.confirm)
	await wait_until(func(): return not atlas.hud.menu_overlay.visible)
	check(atlas.session.store.primary()["ok"] and atlas.campaign.count == 6, "explicit recovery restores visible campaign")
	if atlas.hud.menu_overlay.visible:
		print("Recovery menu status: ", atlas.hud.save_panel.status.text)
	print("Save UI | %s | %d/%d checks passed" % [root.size, checks-failures, checks])
	quit(0 if failures==0 else 1)


func _close_fixture(path: String) -> void:
	slot = path
	await _open()
	click(atlas.hud.new_button)
	await frames()
	atlas.focus_city("kz_pvl_aksu")
	atlas.hud.grid_button.button_pressed = true
	atlas.notification(Node.NOTIFICATION_WM_CLOSE_REQUEST)
	await create_timer(8.0).timeout
	quit(1)


func _open() -> void:
	if is_instance_valid(atlas):
		atlas.queue_free()
		await process_frame
	atlas = SCENE.instantiate()
	atlas.slot_path = slot
	root.add_child(atlas)
	await wait_until(func(): return atlas.loaded and atlas._save_menu_thread == null)
	await frames()


func wait_until(condition: Callable) -> void:
	var limit := Time.get_ticks_msec() + 8_000
	while not condition.call() and Time.get_ticks_msec() < limit:
		await process_frame


func frames() -> void:
	for i in 4:
		await process_frame


func click(target: Control) -> void:
	for pressed in [true, false]:
		var event := InputEventMouseButton.new()
		event.button_index = MOUSE_BUTTON_LEFT
		event.position = target.get_global_rect().get_center()
		event.global_position = event.position
		event.pressed = pressed
		root.push_input(event, true)


func snap(label: String) -> void:
	if destination.is_empty():
		return
	await RenderingServer.frame_post_draw
	var path := destination.path_join("%s-%dx%d.jpg" % [label, root.size.x, root.size.y])
	check(root.get_texture().get_image().save_jpg(path, 0.9) == OK, "actual Godot screenshot " + label)


func check(ok: bool, label: String) -> void:
	checks += 1
	if ok:
		print("PASS ", label)
	else:
		failures += 1
		push_error(label)
