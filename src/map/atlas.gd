extends Node2D

const CAPITAL := TerritoryCampaign.CAPITAL
const LIVE_SCENE := "res://scenes/atlas.tscn"
const WEEKLY_SCENE := "res://scenes/atlas_weekly.tscn"
const CHRONICLE_SCENE := preload("res://scenes/weekly_chronicle.tscn")
const SANDBOX_SCENE := "res://scenes/atlas_sandbox.tscn"
const SNAPSHOTS_SCENE := "res://scenes/atlas_demo.tscn"
const INPUT_LOCK_MS := 300
const AUTOSAVE_MS := 60_000

enum Mode { LIVE, SANDBOX, SNAPSHOTS }

@export var mode: Mode = Mode.LIVE
@export var weekly_test := false
@export_range(1, 10000) var starting_capture_cost := TerritoryCampaign.DEFAULT_COST

@onready var layers := $MapLayers
@onready var camera := $Camera2D
@onready var labels := $MapAnnotations/Labels
@onready var hud := $Interface/HUD

var world := WorldDefinition.new()
var campaign: CampaignVisual
var session: CampaignSession
var slot_path := CampaignStore.PATH
var expansion_plan: Dictionary = {}
var _quantity := 1
var balance_enabled := true
var _use_logistics := false
var _input_locked := false
var _unlock_at := 0
var _confirming_new := false
var _confirm_new_token := ""
var _next_autosave := 0
var _quitting := false
var _save_menu_thread: Thread
var _chronicle: Control
var selected_city: Dictionary = {}
var selected_cell: Dictionary = {}
var loaded := false
var drag_button := MOUSE_BUTTON_NONE


func _ready() -> void:
	if not world.load_map():
		hud.show_error()
		return
	if mode == Mode.SNAPSHOTS:
		var preview := CampaignPreview.new()
		preview.configure(world.expansion_order)
		campaign = preview
		hud.snapshot_requested.connect(preview.set_snapshot)
		hud.retreat_requested.connect(preview.retreat)
	else:
		if weekly_test and slot_path == CampaignStore.PATH:
			slot_path = CampaignStore.WEEKLY_PATH
		session = CampaignSession.new(world, mode == Mode.SANDBOX, slot_path, true, true, balance_enabled, weekly_test)
		campaign = CampaignVisual.new()
		campaign.reset(world.start_ids)
	add_child(campaign)
	layers.configure(world, campaign)
	camera.configure(world.bounds)
	labels.configure(world, camera, campaign)
	labels.surroundings = layers.surroundings
	hud.weekly_mode = weekly_test
	hud.configure(world, campaign, mode == Mode.SANDBOX)
	hud.layer_changed.connect(_on_layer_changed)
	hud.city_requested.connect(focus_city)
	hud.fit_requested.connect(camera.fit_region)
	hud.capital_requested.connect(focus_city.bind(CAPITAL))
	hud.selection_focus_requested.connect(_focus_selected)
	hud.motion_changed.connect(campaign.set_reduced_motion)
	hud.motion_changed.connect(func(enabled: bool) -> void: camera.reduced_motion = enabled)
	hud.menu_requested.connect(_open_menu)
	hud.menu_action.connect(_on_menu_action)
	select_city(world.cities_by_id[CAPITAL])
	loaded = true
	if mode == Mode.SNAPSHOTS:
		return
	hud.quantity_changed.connect(_set_quantity)
	hud.expansion_requested.connect(_expand)
	hud.economy_opened.connect(_refresh_campaign)
	hud.construction_opened.connect(_open_construction)
	hud.construction_panel.purchase.connect(_purchase_building)
	hud.economy_intent.connect(_on_economy_intent)
	hud.supply_requested.connect(_test_event.bind("test_supply", "Пополнение в тестовой песочнице"))
	hud.retreat_requested.connect(_test_event.bind("retreat", "Учебное отступление в песочнице"))
	if mode == Mode.SANDBOX:
		session.begin(starting_capture_cost)
		_activate_session()
	else:
		_refresh_campaign()
		if balance_enabled:
			get_tree().auto_accept_quit = false
			hud.save_panel.intent.connect(_on_save_action)
		_open_menu()


func _set_quantity(quantity: int) -> void:
	if not _input_locked:
		_quantity = clampi(quantity, 1, TerritoryCampaign.MAX_BATCH)
		_refresh_campaign()


func _refresh_campaign() -> void:
	var state := session.state
	if state.is_empty():
		expansion_plan = {}
	elif weekly_test:
		expansion_plan = session.weekly_quote(_quantity, _use_logistics)
		var limits: Dictionary = session.weekly["snapshot"]["limits"].duplicate()
		limits["week"] = session.weekly["snapshot"]["last_week"]
		expansion_plan["weekly_limits"] = limits
	else:
		expansion_plan = session.rules.capture_plan(state, _quantity, _use_logistics)
	var area := 0.0 if state.is_empty() else session.rules.area_km2(state["holdings"])
	hud.refresh_live(state, expansion_plan, area, _input_locked, mode == Mode.SANDBOX)
	var builder := session.rules.construction
	var effects := builder.effects(state)
	hud.economy_panel.show_data(state, session.rules.economy, _input_locked, _use_logistics, effects, session.weekly.get("snapshot", {}))
	hud.update_construction(state, builder, session.rules.economy, _input_locked)
	layers.show_plan([] if _input_locked else expansion_plan.get("cells", []), expansion_plan.get("ok", false))


func _open_construction() -> void:
	if selected_city.is_empty() or session.state.is_empty():
		return
	hud.open_construction(selected_city)
	_refresh_campaign()


func _purchase_building(offer: Dictionary) -> void:
	if _input_locked or _quitting or session.save_in_progress() or hud.menu_overlay.visible or not offer.get("ok", false):
		return
	_input_locked = true
	var result := await _commit({"id": CampaignSession.new_id(), "at": CampaignSession.now(),
		"kind": "construction", "reason": "Развитие крепости", "city": offer["city"],
		"building": offer["building"], "target_level": offer["level"] + 1, "revision": offer["revision"]})
	if result["ok"]:
		_unlock_at = Time.get_ticks_msec() + INPUT_LOCK_MS
	else:
		_input_locked = false
	_refresh_campaign()
	var name: String = session.rules.construction.catalog_for(session.state)["buildings"][offer["building"]]["name"]
	var text: String = "%s · уровень %d · %s" % [name, offer["level"] + 1, EconomyRules.describe(offer, false)] if result["ok"] else result["message"]
	hud.construction_panel.announce(text, offer["building"] if result["ok"] else "", not campaign.reduced_motion)


func _expand() -> void:
	if _input_locked or not expansion_plan.get("ok", false) or hud.menu_overlay.visible:
		return
	var command := {
		"id": CampaignSession.new_id(), "at": CampaignSession.now(), "kind": "capture",
		"reason": "Расширение по решению игрока", "revision": expansion_plan["revision"],
		"quantity": _quantity, "cells": expansion_plan["cells"], "use_logistics": _use_logistics,
	}
	if weekly_test:
		command["week"] = expansion_plan["week"]
	_execute(command)


func _on_economy_intent(action: String, payload: Dictionary) -> void:
	if _input_locked or _quitting or session.save_in_progress() or not session.state.has("economy") or hud.menu_overlay.visible:
		return
	if action == "logistics":
		_use_logistics = payload["enabled"]
		_refresh_campaign()
		return
	if action == "convoy":
		_economic_command({"id": CampaignSession.new_id(), "at": CampaignSession.now(),
			"kind": "convoy", "reason": "Внутриигровое снабжение"})
		return
	if mode != Mode.SANDBOX:
		return
	match action:
		"test_supply":
			_economic_command({"id": CampaignSession.new_id(), "at": CampaignSession.now(),
				"kind": action, "reason": "Учебная казна", "resource": payload["resource"]})
		"advance":
			var count: int = payload["days"]
			if count in [1, 7, 30]:
				_advance_sandbox(count, payload["profile"])
		"replay":
			var commands: Array = session.state["economy"]["commands"]
			for index in range(commands.size() - 1, -1, -1):
				if commands[index]["kind"] == "development":
					_economic_command(commands[index])
					return


func _economic_command(command: Dictionary) -> void:
	_input_locked = true
	var result := await _commit(command)
	if result["ok"]:
		_unlock_at = Time.get_ticks_msec() + INPUT_LOCK_MS
		hud.economy_panel.status.text = "Операция отражена в журнале."
	else:
		_input_locked = false
		hud.economy_panel.status.text = result["message"]
	_refresh_campaign()


func _advance_sandbox(days: int, profile: String) -> void:
	_input_locked = true
	var accepted := 0
	var reason := ""
	for index in days:
		var day: int = session.state["economy"]["day"] + 1
		var result := session.execute(EconomyFixtures.event(day, profile))
		if not result["ok"]:
			reason = result["message"]
			break
		accepted += 1
	_unlock_at = Time.get_ticks_msec() + INPUT_LOCK_MS
	hud.economy_panel.status.text = "Игровых дней обработано: %d. %s" % [accepted, reason]
	_refresh_campaign()


func _test_event(kind: String, reason: String) -> void:
	if mode != Mode.SANDBOX:
		return
	_execute({"id": CampaignSession.new_id(), "at": CampaignSession.now(), "kind": kind, "reason": reason})


func _execute(command: Dictionary) -> void:
	if _input_locked or _quitting or session.save_in_progress() or hud.menu_overlay.visible:
		return
	_input_locked = true
	var result := await _commit(command)
	if not result["ok"]:
		_input_locked = false
		_refresh_campaign()
		hud.set_operation_hint(result["message"])
		return
	_unlock_at = Time.get_ticks_msec() + INPUT_LOCK_MS
	if not result["cells"].is_empty():
		campaign.present(session.state["holdings"], result["cells"])
	_refresh_campaign()
	hud.show_live_events(result["events"])


func _commit(command: Dictionary) -> Dictionary:
	if mode != Mode.LIVE or not balance_enabled:
		return session.execute(command)
	_refresh_campaign()
	var result := await session.execute_background(command, _save_view(), get_tree())
	if result["ok"]:
		_next_autosave = Time.get_ticks_msec() + AUTOSAVE_MS
		hud.announce_save(result.get("warning", "") if not result.get("warning", "").is_empty() else "Автосохранение выполнено")
	elif result.get("code") == "storage" or result.get("code") == "session":
		hud.announce_save(result["message"], true)
	return result


func _save_view() -> Dictionary:
	var flags := {}
	for key in SaveDocument.LAYERS:
		if hud.layer_buttons.has(StringName(key)):
			flags[key] = hud.layer_buttons[StringName(key)].button_pressed
	return {"camera": camera.save_view(), "layers": flags, "reduced_motion": camera.reduced_motion,
		"logistics": _use_logistics, "quantity": _quantity,
		"city": selected_city.get("id", ""), "cell": selected_cell.get("id", "")}


func _restore_view(view: Dictionary) -> void:
	camera.fit_region()
	select_city(world.cities_by_id[CAPITAL])
	for key in SaveDocument.LAYERS:
		var layer := StringName(key)
		if hud.layer_buttons.has(layer):
			var enabled: bool = view.get("layers", {}).get(key, key not in ["grid", "order"])
			hud.layer_buttons[layer].set_pressed_no_signal(enabled)
			_on_layer_changed(layer, enabled)
	var reduced: bool = view.get("reduced_motion", false)
	camera.reduced_motion = reduced
	campaign.set_reduced_motion(reduced)
	hud.layer_buttons[&"motion"].set_pressed_no_signal(reduced)
	if view.is_empty():
		return
	camera.restore_view(view["camera"])
	var city: Dictionary = world.cities_by_id.get(view["city"], {})
	var cell: Dictionary = world.cells_by_id.get(view["cell"], {})
	_apply_selection(city, cell)
	_use_logistics = view["logistics"]
	_quantity = view["quantity"]
	hud.quantity_picker.select(_quantity - 1)


func _write_view(view: Dictionary, notice: String) -> Dictionary:
	var result := await session.save_progress(view, get_tree())
	if not result["ok"]:
		hud.announce_save(result["message"], true)
	elif not notice.is_empty() or not result.get("warning", "").is_empty():
		hud.announce_save(result["warning"] if not result.get("warning", "").is_empty() else notice)
	return result


func _autosave(now: int) -> void:
	_next_autosave = now + AUTOSAVE_MS
	var view := _save_view()
	if view != session.presentation:
		await _write_view(view, "Автосохранение выполнено")


func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST and loaded and mode == Mode.LIVE and balance_enabled:
		_shutdown.call_deferred()


func _exit_tree() -> void:
	if mode == Mode.LIVE and balance_enabled:
		get_tree().auto_accept_quit = true


func _shutdown() -> void:
	if _quitting:
		return
	_quitting = true
	while session.save_in_progress() or _save_menu_thread != null:
		await get_tree().process_frame
	if not session.state.is_empty():
		var result := await _write_view(_save_view(), "")
		if not result["ok"]:
			_quitting = false
			return
	get_tree().quit()


func _open_menu() -> void:
	if _input_locked or _quitting or (session != null and session.save_in_progress()):
		return
	_confirming_new = false
	if mode != Mode.LIVE:
		hud.show_campaign_menu(false, false, true,
			"Песочница работает в памяти." if mode == Mode.SANDBOX else "Снимки используются для проверки карты.",
			false, false)
		return
	var slot: Dictionary
	if balance_enabled:
		hud.show_campaign_menu(false, false, not session.state.is_empty(), "Проверяем сохранение…", true, false, true)
		hud.new_button.disabled = true
		_save_menu_thread = Thread.new()
		if _save_menu_thread.start(session.store.inspect) != OK:
			_save_menu_thread = null
			hud.new_button.disabled = false
			hud.menu_status.text = "Не удалось запустить проверку сохранения."
			return
		while _save_menu_thread.is_alive():
			await get_tree().process_frame
		slot = _save_menu_thread.wait_to_finish()
		_save_menu_thread = null
		hud.new_button.disabled = false
	else:
		slot = session.store.inspect()
	var available: bool = slot["primary"]["ok"]
	var recoverable: bool = not available and slot["backup"]["ok"]
	var message := "Выберите, как открыть кампанию."
	if not available and (slot["primary"]["exists"] or slot["backup"]["exists"]):
		message = "Рабочее сохранение повреждено, отсутствует или несовместимо."
		if slot["primary"].get("code") == "future":
			message = "Сохранение создано новой версией игры. Обновите приложение."
		message += " Доступна проверенная копия." if recoverable else " Подходящей резервной копии нет."
	elif not available:
		message = "Дарованная столице земля ожидает основания ханства."
	if balance_enabled and (available or recoverable):
		message += "\n" + SavePanel.summary(slot["primary"] if available else slot["backup"], true)
	if weekly_test:
		message = "Недельная тестовая кампания\n" + message
	hud.show_campaign_menu(available, recoverable, not session.state.is_empty(), message, true, false, balance_enabled)


func _on_menu_action(action: StringName) -> void:
	if _input_locked or _quitting or _save_menu_thread != null or (session != null and session.save_in_progress()):
		return
	match action:
		&"weekly_campaign":
			if mode == Mode.LIVE and not weekly_test and session.state.is_empty():
				get_tree().change_scene_to_file(WEEKLY_SCENE)
		&"weekly_return":
			if weekly_test:
				if not session.state.is_empty() and not (await _write_view(_save_view(), ""))["ok"]:
					return
				get_tree().change_scene_to_file(LIVE_SCENE)
		&"chronicle":
			if weekly_test and not session.state.is_empty() and not is_instance_valid(_chronicle):
				_open_weekly_chronicle()
		&"weekly_reports":
			if mode == Mode.LIVE and session.state.is_empty():
				get_tree().change_scene_to_file("res://scenes/weekly_chronicle.tscn")
		&"close":
			if _confirming_new:
				_open_menu()
			else:
				hud.menu_overlay.hide()
		&"snapshots", &"sandbox", &"live":
			var paths := {&"snapshots": SNAPSHOTS_SCENE, &"sandbox": SANDBOX_SCENE, &"live": LIVE_SCENE}
			get_tree().change_scene_to_file(paths[action])
		&"saves":
			await _open_saves()
		&"quit":
			await _shutdown()
		&"recover":
			if balance_enabled and mode == Mode.LIVE:
				await _open_saves()
				if not hud.save_panel.records.is_empty():
					_on_save_action(&"choose_backup", hud.save_panel.records[0]["path"])
			elif mode == Mode.LIVE:
				_open_saved_campaign(action)
		&"resume", &"new":
			if mode == Mode.LIVE:
				_open_saved_campaign(action)


func _open_weekly_chronicle() -> void:
	hud.journal_panel.hide()
	hud.economy_panel.hide()
	hud.construction_panel.hide()
	_chronicle = CHRONICLE_SCENE.instantiate()
	_chronicle.saved_session = session
	_chronicle.map_logistics = _use_logistics
	_chronicle.return_to_map.connect(_close_weekly_chronicle)
	_chronicle.settlement_requested.connect(_settle_week)
	$Interface.add_child(_chronicle)


func _close_weekly_chronicle() -> void:
	$Interface.remove_child(_chronicle)
	_chronicle.queue_free()
	_chronicle = null


func _settle_week(profile: int) -> void:
	var result := await _commit(WeeklyFixtures.close(session.weekly_period(), profile, CampaignSession.new_id()))
	if result["ok"]:
		campaign.present(session.state["holdings"], result["cells"])
		_refresh_campaign()
		hud.show_live_events(result["events"])
	_chronicle.settlement_finished(result)


func _open_saved_campaign(action: StringName) -> void:
	var result: Dictionary
	match action:
		&"resume":
			result = session.resume()
		&"recover":
			result = session.restore_backup()
		_:
			if _confirming_new and session.store.primary()["token"] != _confirm_new_token:
				_confirming_new = false
				hud.menu_status.text = "Сохранение изменилось. Проверьте прогресс и подтвердите заново."
				return
			result = session.begin(starting_capture_cost, _confirming_new)
	if result["ok"]:
		_activate_session()
		if not result.get("warning", "").is_empty():
			hud.announce_save(result["warning"])
	elif result.get("code") == "confirm":
		_confirming_new = true
		_confirm_new_token = session.store.primary()["token"]
		hud.show_campaign_menu(false, false, not session.state.is_empty(),
			"Новая кампания заменит рабочее сохранение. Подтвердите замену или нажмите «Отмена».", true, true, balance_enabled)
	else:
		hud.menu_status.text = result["message"]


func _open_saves(message := "") -> void:
	hud.menu_shell.hide()
	var panel: SavePanel = hud.save_panel
	panel.clear_confirmation()
	panel.display(session.store.primary(), [], not session.state.is_empty(), "Проверяем резервные копии…")
	panel.show()
	# Archive replay can be expensive after years of activity. Keep the menu drawing.
	_save_menu_thread = Thread.new()
	if _save_menu_thread.start(session.store.backups) != OK:
		_save_menu_thread = null
		panel.status.text = "Не удалось проверить резервные копии."
		return
	while _save_menu_thread.is_alive():
		await get_tree().process_frame
	var records: Array[Dictionary] = _save_menu_thread.wait_to_finish()
	_save_menu_thread = null
	panel.display(session.store.primary(), records, not session.state.is_empty(), message)


func _on_save_action(action: StringName, value: String) -> void:
	if _quitting or session.save_in_progress() or _save_menu_thread != null:
		return
	var panel: SavePanel = hud.save_panel
	var result: Dictionary
	match action:
		&"back":
			_open_menu()
			return
		&"cancel":
			panel.clear_confirmation()
			panel.status.text = "Действие отменено."
			return
		&"folder":
			var folder := ProjectSettings.globalize_path(session.store.path.get_base_dir())
			if DirAccess.make_dir_recursive_absolute(folder) != OK or OS.shell_open(folder) != OK:
				panel.status.text = "Не удалось открыть папку сохранений."
			return
		&"import":
			panel.choose_file(false)
			return
		&"export":
			panel.choose_file(true)
			return
		&"import_path":
			var source := session.preview_import(value)
			if source["ok"]:
				panel.show_confirmation(&"import", source, source["expected_primary"], "Импорт заменит текущую кампанию. Перед заменой будет создана копия.")
			else:
				panel.status.text = source["message"]
			return
		&"choose_backup", &"load":
			var primary := session.store.primary()
			var source := session.store.read_backup(value) if action == &"choose_backup" else primary
			if not source["ok"]:
				panel.status.text = "Выбранное сохранение недоступно."
				return
			panel.show_confirmation(action, source, primary["token"], "Восстановить выбранную копию?" if action == &"choose_backup" else "Загрузить последнее сохранённое состояние?")
			return
		&"confirm":
			if panel.pending.is_empty():
				return
			var chosen: Dictionary = panel.pending
			var notice := ""
			match chosen["action"]:
				&"import":
					result = session.import_save(chosen["path"], chosen["token"], chosen["primary"], true)
					notice = "Импорт завершён"
				&"choose_backup":
					result = session.restore_backup(chosen["path"], chosen["token"], true, chosen["primary"])
					notice = "Сохранение восстановлено"
				&"load":
					result = session.resume() if session.store.primary()["token"] == chosen["token"] else {
						"ok": false, "message": "Сохранение изменилось. Проверьте его заново."}
					notice = "Игра загружена"
			if result["ok"]:
				_activate_session()
				hud.announce_save(result.get("warning") if not result.get("warning", "").is_empty() else notice)
			else:
				panel.status.text = result["message"]
			return
		&"save", &"backup", &"export_path":
			if not session.state.is_empty():
				result = await _write_view(_save_view(), "Игра сохранена" if action == &"save" else "")
				if not result["ok"]:
					panel.status.text = result["message"]
					return
				_next_autosave = Time.get_ticks_msec() + AUTOSAVE_MS
			var notice := "Игра сохранена"
			if action == &"backup":
				result = session.backup_current()
				notice = "Резервная копия создана"
			elif action == &"export_path":
				result = session.export_current(value)
				notice = "Сохранение экспортировано"
			if result["ok"]:
				if action != &"save":
					hud.announce_save(notice)
				await _open_saves(notice)
			else:
				panel.status.text = result["message"]


func _activate_session() -> void:
	_confirming_new = false
	hud.menu_overlay.hide()
	hud.reset_journal()
	hud.economy_panel.status.text = ""
	_use_logistics = false
	hud.notice_panel.hide()
	_quantity = 1
	hud.quantity_picker.select(0)
	campaign.reset(session.state["holdings"])
	if mode == Mode.LIVE and balance_enabled:
		_restore_view(session.presentation)
		_next_autosave = Time.get_ticks_msec() + AUTOSAVE_MS
	_refresh_campaign()


func focus_city(id: String) -> void:
	if world.cities_by_id.has(id):
		var city: Dictionary = world.cities_by_id[id]
		select_city(city)
		camera.focus_on(city["position"])


func _focus_selected() -> void:
	if not selected_city.is_empty():
		camera.focus_on(selected_city["position"], 3.25)
	elif not selected_cell.is_empty():
		camera.focus_on(selected_cell["position"], 2.75)


func select_city(city: Dictionary) -> void:
	_apply_selection(city, world.cells_by_id[city["cell_id"]])


func _apply_selection(city: Dictionary, cell: Dictionary) -> void:
	selected_city = city
	selected_cell = cell
	labels.selected_id = city.get("id", "")
	layers.select_cell(cell, city.get("id", "") != CAPITAL or camera.zoom.x > camera.fit_zoom * 1.3)
	hud.show_selection(city, cell, world.expansion_order.find(cell.get("id", "")) + 1)


func select_at(screen_position: Vector2) -> void:
	var position_at_cursor := get_viewport().get_canvas_transform().affine_inverse() * screen_position
	var city: Dictionary = {}
	if labels.labels_enabled:
		city = world.city_at(position_at_cursor, 7.0 / camera.zoom.x)
		if city.is_empty():
			city = labels.label_at(screen_position)
		if city.is_empty():
			city = labels.art_at(screen_position)
	if city.is_empty():
		_apply_selection({}, world.cell_at(position_at_cursor))
	else:
		select_city(city)


func _on_layer_changed(id: StringName, enabled: bool) -> void:
	if id == &"settlements":
		labels.labels_enabled = enabled
	elif id == &"water":
		labels.water_enabled = enabled
	elif id == &"order":
		labels.order_enabled = enabled
	layers.set_layer(id, enabled)


func _process(delta: float) -> void:
	if not loaded:
		return
	layers.update_water_motion(camera.zoom.x / camera.fit_zoom, camera.reduced_motion)
	var now := Time.get_ticks_msec()
	var writing := session != null and session.save_in_progress()
	if _input_locked and not writing and not campaign.animating() and now >= _unlock_at:
		_input_locked = false
		_refresh_campaign()
	if mode == Mode.LIVE and balance_enabled and not _quitting and not _input_locked and not writing \
			and _save_menu_thread == null and not session.state.is_empty() and now >= _next_autosave:
		_autosave(now)
	if hud.menu_overlay.visible or is_instance_valid(_chronicle) or not get_window().has_focus():
		drag_button = MOUSE_BUTTON_NONE
		return
	var movement := Vector2(
		float(Input.is_physical_key_pressed(KEY_D)) - float(Input.is_physical_key_pressed(KEY_A)),
		float(Input.is_physical_key_pressed(KEY_S)) - float(Input.is_physical_key_pressed(KEY_W))
	)
	if movement != Vector2.ZERO and not get_window().gui_get_focus_owner() is OptionButton:
		camera.pan(-movement.normalized() * 410.0 * delta)


func _input(event: InputEvent) -> void:
	if loaded and drag_button != MOUSE_BUTTON_NONE:
		if event is InputEventMouseButton and event.button_index == drag_button and not event.pressed:
			drag_button = MOUSE_BUTTON_NONE
			get_viewport().set_input_as_handled()
		elif event is InputEventMouseMotion:
			camera.pan(event.relative)
			get_viewport().set_input_as_handled()


func _unhandled_input(event: InputEvent) -> void:
	if not loaded or hud.menu_overlay.visible or is_instance_valid(_chronicle):
		return
	if event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_HOME:
		camera.fit_region()
		get_viewport().set_input_as_handled()
	if not event is InputEventMouseButton or not event.pressed:
		return
	match event.button_index:
		MOUSE_BUTTON_WHEEL_UP:
			camera.zoom_at(event.position, 1.23)
		MOUSE_BUTTON_WHEEL_DOWN:
			camera.zoom_at(event.position, 1.0 / 1.23)
		MOUSE_BUTTON_MIDDLE, MOUSE_BUTTON_RIGHT:
			drag_button = event.button_index
		MOUSE_BUTTON_LEFT:
			select_at(event.position)
		_:
			return
	get_viewport().set_input_as_handled()
