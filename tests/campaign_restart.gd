extends SceneTree
## Run twice in independent processes with the same private user:// slot.

const OPERATION := "restart-regression-first-acquisition"


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() != 2 or args[0] not in ["write", "read"] or not args[1].begins_with("user://test_restart_"):
		push_error("Pass write or read and a user://test_restart_* slot.")
		quit(1)
		return
	var packed: PackedScene = load("res://scenes/atlas.tscn")
	var atlas := packed.instantiate()
	atlas.balance_enabled = false
	atlas.slot_path = args[1]
	root.add_child(atlas)
	current_scene = atlas
	for index in 3:
		await process_frame
	var command := {"id": OPERATION, "kind": "capture", "reason": "Проверка перезапуска",
		"at": "2026-12-11T12:00:00Z"}
	var ok: bool = atlas.loaded and atlas.hud.menu_overlay.visible
	if args[0] == "write":
		atlas.hud.menu_action.emit(&"new")
		atlas._execute(command)
		ok = ok and atlas.campaign.count == 6 and FileAccess.file_exists(args[1])
	else:
		ok = ok and atlas.hud.resume_button.visible
		atlas.hud.menu_action.emit(&"resume")
		ok = ok and atlas.campaign.count == 6 and atlas.session.state["resources"]["power"] == 290
		ok = ok and atlas.campaign.controls(atlas.world.cities_by_id["kz_pvl_atameken"]["cell_id"])
		ok = ok and atlas.session.execute(command).get("code") == "duplicate"
	if ok:
		print("PASS separate process ", args[0], " | 6 cells, saved military power and operation ID")
	else:
		push_error("Cross-process campaign verification failed.")
	quit(0 if ok else 1)
