extends SceneTree

const ATAMEKEN := "kz_pvl_atameken"
const WEEKLY_SCENE := preload("res://scenes/atlas_weekly.tscn")

class FaultStore extends CampaignStore:
	var reject := false

	func _replace(source: String, destination: String) -> bool:
		if reject and destination == path:
			return false
		return super._replace(source, destination)


var world := WorldDefinition.new()
var folder := "user://test_weekly_" + CampaignSession.new_id()
var checks := 0
var failures := 0


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	if not world.load_map():
		quit(1)
		return
	var args := OS.get_cmdline_user_args()
	if args.is_empty():
		await _persistence()
	elif args[0] == "ui":
		await _ui(Vector2i(int(args[1]), int(args[2])), args[3])
	else:
		_restart(args[0], args[1])
	print("Stage 06.4 | %s | %d/%d checks passed" % [DisplayServer.get_name(), checks - failures, checks])
	quit(0 if failures == 0 else 1)


func _session(path: String, weekly := true) -> CampaignSession:
	return CampaignSession.new(world, false, path, true, true, true, weekly)


func _close(game: CampaignSession, profile := 0) -> Dictionary:
	return game.execute(WeeklyFixtures.close(game.weekly_period(), profile, CampaignSession.new_id()))


func _persistence() -> void:
	var path := folder.path_join("weekly/active.json")
	var game := _session(path)
	_check(game.begin()["ok"] and game.state["holdings"].size() == 5 and game.weekly["archive"].is_empty(),
		"weekly slot begins with the five protected territories")
	_check(game.store.primary()["save_version"] == SaveDocument.WEEKLY_VERSION and not game.weekly_quote(1, true)["ok"],
		"new weekly format and first-week capture gate")
	var command := WeeklyFixtures.close(game.weekly_period(), 3, "fixture-first-flex")
	_check(game.execute(command)["ok"] and game.weekly["snapshot"]["flex"]["last_day"] >= 0, "flex day committed")
	var first: Dictionary = game.weekly["archive"].back()
	_check(first["week"] == 1 and first["quota_granted"] == 20, "first report grants quota")
	var conquest_ok := true
	for batch in 4:
		conquest_ok = conquest_ok and _buy(game, 5)["ok"]
	_check(conquest_ok and game.state["holdings"].size() == 25 and game.weekly["snapshot"]["limits"]["remaining"] == 0,
		"four connected purchases share one quota")
	var offer := game.rules.construction.quote(game.state, ATAMEKEN, "farm",
		game.rules.economy.registry.get_version(TerritoryCampaign.BALANCE_VERSION))
	_check(offer["ok"] and game.execute({"kind": "construction", "id": "fixture-atameken-farm",
		"city": ATAMEKEN, "building": "farm", "target_level": 1, "revision": offer["revision"]})["ok"],
		"construction is included in the same durable journal")
	var reward: Array = game.state["fortress_records"][ATAMEKEN]["reward_keys"].duplicate()
	var all_losses := true
	for week in 5:
		var packet := WeeklyFixtures.close(game.weekly_period(), 2, "fixture-loss-%d" % week)
		for day in packet["days"]:
			day["score"] = -1.0
		packet["training_score"] = -1.0
		all_losses = all_losses and game.execute(packet)["ok"]
	_check(all_losses and game.state["holdings"].size() == 5 and game.rules.connected_to_core(game.state),
		"consecutive synthetic losses preserve the connected core")
	_check(game.rules.construction.level(game.state, ATAMEKEN, "farm") == 1
		and not game.rules.construction.owns(game.state, ATAMEKEN)
		and game.weekly["archive"].any(func(report): return ATAMEKEN in report["lost_fortresses"]),
		"loss saved with the dormant fortress improvements")
	var lost := _session(path)
	_check(lost.resume()["ok"] and WeeklyArchive.same_record(lost.state, game.state) and WeeklyArchive.same_record(lost.weekly, game.weekly), "lost fortress survives a fresh store")
	var return_ok := true
	for week in 14:
		return_ok = return_ok and _close(game)["ok"]
		if game.state["holdings"].size() < 30 and game.weekly_quote(5, true)["ok"]:
			return_ok = return_ok and _buy(game, 5)["ok"]
	_check(return_ok and game.rules.construction.owns(game.state, ATAMEKEN)
		and game.rules.construction.level(game.state, ATAMEKEN, "farm") == 1
		and game.weekly["archive"].any(func(report): return ATAMEKEN in report["returned_fortresses"]),
		"recapture restores the unchanged fortress building")
	_check(game.state["fortress_records"][ATAMEKEN]["reward_keys"].size() == 1
		and game.state["fortress_records"][ATAMEKEN]["reward_keys"] == reward,
		"recapture never duplicates first rewards")
	var year_ok := true
	while game.weekly["snapshot"]["last_week"] < 55 and year_ok:
		year_ok = _close(game)["ok"]
	_check(year_ok and game.weekly["archive"].size() == 55
		and game.weekly["snapshot"]["reports"].size() == 12 and game.weekly["snapshot"]["evaluated"].size() == 12
		and game.weekly["archive"].front()["week"] == 1, "full archive exceeds a year and preserves the twelve-week window")
	var restarted := _session(path)
	var start := Time.get_ticks_msec()
	_check(restarted.resume()["ok"] and WeeklyArchive.same_record(restarted.state, game.state) and WeeklyArchive.same_record(restarted.weekly, game.weekly),
		"55-week replay restores resources, limits, history, archive and action IDs")
	print("55-week replay ms: ", Time.get_ticks_msec() - start)
	var stale := command.duplicate(true)
	stale["id"] = "fixture-same-week-new-id"
	_check(restarted.execute(command).get("code") == "duplicate" and restarted.execute(stale).get("code") == "week_order",
		"both repeated ID and repeated week are rejected after reload")
	# The save-through-background path is also used by map captures and period settlement.
	var next := WeeklyFixtures.close(restarted.weekly_period(), 1, "fixture-neutral")
	var background := await restarted.execute_background(next, {}, self)
	_check(background["ok"] and restarted.weekly["archive"].back()["status"] == "frozen", "background settlement is durable")
	_check(restarted.weekly["archive"].back()["start"] == restarted.weekly["archive"].back()["end"]
		and not restarted.weekly_quote(1, true)["ok"], "neutral week is resource-neutral and removes permission")
	var fault := FaultStore.new(restarted.rules, path, true, restarted.weekly_engine)
	restarted.store = fault
	fault.reject = true
	var token := FileAccess.get_sha256(path)
	var before: Dictionary = restarted.weekly.duplicate(true)
	_check(not _close(restarted)["ok"] and FileAccess.get_sha256(path) == token and restarted.weekly == before,
		"failed replacement leaves disk, resources, operations and reports intact")
	fault.reject = false
	_check(_close(restarted)["ok"], "same next week can be retried after failed storage")
	_check(restarted.backup_current()["ok"], "manual backup captures weekly format")
	var portable := folder.path_join("transfer.rok-save")
	_check(restarted.export_current(portable)["ok"], "weekly campaign exports")
	var transfer := _session(folder.path_join("copy/active.json"))
	var preview := transfer.preview_import(portable)
	_check(preview["ok"] and not transfer.import_save(portable, preview["token"], preview["expected_primary"], false)["ok"]
		and transfer.state.is_empty(), "valid import preview requires confirmation")
	_check(transfer.import_save(portable, preview["token"], preview["expected_primary"], true)["ok"]
		and WeeklyArchive.same_record(transfer.weekly, restarted.weekly) and WeeklyArchive.same_record(transfer.state, restarted.state), "confirmed transfer preserves the entire weekly world")
	_check(not _session(folder.path_join("ordinary/active.json"), false).preview_import(portable)["ok"],
		"ordinary mode refuses a weekly document")
	var bad_file := folder.path_join("edited.rok-save")
	var envelope: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(portable))
	var document: Dictionary = JSON.parse_string(envelope["payload"])
	document["weekly"]["archive"][0]["quota_granted"] += 1
	var body := JSON.stringify(document)
	_write(bad_file, JSON.stringify({"payload": body, "sha256": body.sha256_text()}))
	_check(not transfer.preview_import(bad_file)["ok"], "valid checksum cannot bypass deterministic replay")
	_write(path, "{truncated")
	var recovery := _session(path)
	_check(not recovery.resume()["ok"] and not recovery.store.inspect()["primary"]["ok"]
		and recovery.store.inspect()["backup"]["ok"], "damaged primary offers a valid weekly backup")
	var pick: Dictionary = recovery.store.backups().front()
	var damaged: String = recovery.store.primary()["token"]
	_check(not recovery.restore_backup(pick["path"], pick["token"], false, damaged)["ok"]
		and FileAccess.get_file_as_string(path) == "{truncated", "recovery requires confirmation and preserves damaged file until then")
	_check(recovery.restore_backup(pick["path"], pick["token"], true, damaged)["ok"]
		and WeeklyArchive.same_record(recovery.weekly, restarted.weekly) and WeeklyArchive.same_record(recovery.state, restarted.state), "weekly backup restores archive, permissions and world together")
	_check(recovery.execute(command).get("code") == "duplicate", "recovery retains applied IDs")
	_migrate()


func _migrate() -> void:
	var ordinary_path := folder.path_join("ordinary/active.json")
	var ordinary := _session(ordinary_path, false)
	_check(ordinary.begin()["ok"] and ordinary.store.primary()["save_version"] == SaveDocument.VERSION,
		"ordinary balance D still writes v5")
	var source_hash := FileAccess.get_sha256(ordinary_path)
	var legacy := folder.path_join("balance-d.rok-save")
	var target := _session(folder.path_join("migration/active.json"))
	_check(ordinary.export_current(legacy)["ok"], "portable v5 fixture")
	var preview := target.preview_import(legacy)
	_check(preview["ok"] and target.import_save(legacy, preview["token"], preview["expected_primary"], true)["ok"],
		"explicit import attaches weekly data to a verified balance-D document")
	_check(target.state == ordinary.state and target.weekly["archive"].is_empty()
		and target.store.primary()["save_version"] == SaveDocument.WEEKLY_VERSION
		and FileAccess.get_sha256(ordinary_path) == source_hash, "migration preserves the old state and original file")
	_check(_close(target)["ok"] and _session(ordinary_path, false).resume()["ok"], "weekly and balance-D slots remain independently playable")


func _restart(mode: String, path: String) -> void:
	var game := _session(path)
	if mode == "seed":
		_check(game.begin()["ok"] and _close(game, 3)["ok"] and _buy(game, 1)["ok"], "first process commits fixture")
	else:
		_check(game.resume()["ok"] and game.weekly["archive"].size() == 1
			and game.state["holdings"].size() == 6 and game.weekly["snapshot"]["limits"]["remaining"] == 19,
			"separate Godot process restores weekly snapshot")


func _ui(size: Vector2i, output: String) -> void:
	root.size = size
	var atlas := WEEKLY_SCENE.instantiate()
	atlas.slot_path = folder.path_join("ui/active.json")
	root.add_child(atlas)
	await _wait(func(): return atlas.loaded and atlas._save_menu_thread == null)
	await _frames()
	_check(atlas.hud.menu_status.text.contains("Недельная тестовая кампания") and atlas.hud.weekly_return_button.is_visible_in_tree(),
		"separate start menu for weekly slot")
	await _capture("01-weekly-menu", output, size)
	atlas.hud.new_button.pressed.emit()
	await _frames()
	_check(atlas.session.state["holdings"].size() == 5 and atlas.hud.expand_button.disabled, "weekly map begins and gates capture")
	atlas.hud.journal_button.pressed.emit()
	await _frames()
	var panel: Control = atlas._chronicle
	_check(panel != null and panel.get_global_rect().is_equal_approx(root.get_visible_rect()), "chronicle fills the actual window")
	await _capture("02-current-week", output, size)
	panel._close_week()
	await _wait(func(): return not panel._settling)
	await _frames()
	_check(panel.screen == 1 and panel.demo.archive.size() == 1 and atlas.campaign.count == 5, "chronicle settles the same durable slot")
	await _capture("03-settled-report", output, size)
	panel._leave()
	await _frames()
	_check(atlas._chronicle == null and not atlas.hud.expand_button.disabled and atlas.hud.day_label.text.contains("K 160"),
		"map shows weekly cap and enables genuine capture")
	atlas.hud.expand_button.pressed.emit()
	await _wait(func(): return not atlas._input_locked and atlas.campaign.count == 6)
	_check(atlas.campaign.count == 6 and atlas.session.weekly["archive"].back()["acquired_count"] == 1,
		"map purchase updates the report and map on the same revision")
	await _capture("04-map-after-capture", output, size)
	atlas.hud.journal_button.pressed.emit()
	await _frames()
	_check(atlas._chronicle.demo.archive.back()["acquired_count"] == 1, "reopened chronicle shows map acquisition")
	atlas._chronicle._leave()
	atlas._open_menu()
	await _wait(func(): return atlas._save_menu_thread == null)
	await atlas._open_saves()
	await _frames()
	_check(atlas.hud.save_panel.progress.text.contains("6/160") and atlas.hud.save_panel.progress.text.contains("формат 6"),
		"shared save manager shows the weekly slot and format")
	await _capture("05-save-manager", output, size)


func _buy(game: CampaignSession, quantity: int) -> Dictionary:
	var offer := game.weekly_quote(quantity, true)
	if not offer["ok"]:
		return offer
	return game.execute({"kind": "capture", "id": CampaignSession.new_id(), "week": offer["week"],
		"quantity": quantity, "use_logistics": true, "cells": offer["cells"], "revision": offer["revision"]})


func _write(path: String, data: String) -> void:
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_string(data)
	file.close()


func _wait(condition: Callable) -> void:
	var deadline := Time.get_ticks_msec() + 12000
	while not condition.call() and Time.get_ticks_msec() < deadline:
		await process_frame


func _frames() -> void:
	for i in 4:
		await process_frame


func _capture(name: String, output: String, size: Vector2i) -> void:
	await RenderingServer.frame_post_draw
	var frame := root.get_texture().get_image()
	_check(frame.get_size() == size and frame.save_jpg(output.path_join("%s-%dx%d.jpg" % [name, size.x, size.y]), 0.9) == OK,
		"native Godot frame " + name)


func _check(ok: bool, label: String) -> void:
	checks += 1
	if not ok:
		failures += 1
		push_error(label)
