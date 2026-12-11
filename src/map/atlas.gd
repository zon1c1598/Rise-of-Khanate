extends Node2D

const CAPITAL := TerritoryCampaign.CAPITAL
const LIVE_SCENE := "res://scenes/atlas.tscn"
const SANDBOX_SCENE := "res://scenes/atlas_sandbox.tscn"
const SNAPSHOTS_SCENE := "res://scenes/atlas_demo.tscn"
const INPUT_LOCK_MS := 300

enum Mode { LIVE, SANDBOX, SNAPSHOTS }

@export var mode: Mode = Mode.LIVE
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
		session = CampaignSession.new(world, mode == Mode.SANDBOX, slot_path, true, true, balance_enabled)
		campaign = CampaignVisual.new()
		campaign.reset(world.start_ids)
	add_child(campaign)
	layers.configure(world, campaign)
	camera.configure(world.bounds)
	labels.configure(world, camera, campaign)
	labels.surroundings = layers.surroundings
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
		_open_menu()


func _set_quantity(quantity: int) -> void:
	if not _input_locked:
		_quantity = clampi(quantity, 1, TerritoryCampaign.MAX_BATCH)
		_refresh_campaign()


func _refresh_campaign() -> void:
	var state := session.state
	expansion_plan = {} if state.is_empty() else session.rules.capture_plan(state, _quantity, _use_logistics)
	var area := 0.0 if state.is_empty() else session.rules.area_km2(state["holdings"])
	hud.refresh_live(state, expansion_plan, area, _input_locked, mode == Mode.SANDBOX)
	var builder := session.rules.construction
	var effects := builder.effects(state)
	hud.economy_panel.show_data(state, session.rules.economy, _input_locked, _use_logistics, effects)
	hud.update_construction(state, builder, session.rules.economy, _input_locked)
	layers.show_plan([] if _input_locked else expansion_plan.get("cells", []), expansion_plan.get("ok", false))


func _open_construction() -> void:
	if selected_city.is_empty() or session.state.is_empty():
		return
	hud.open_construction(selected_city)
	_refresh_campaign()


func _purchase_building(offer: Dictionary) -> void:
	if _input_locked or hud.menu_overlay.visible or not offer.get("ok", false):
		return
	_input_locked = true
	var result := session.execute({"id": CampaignSession.new_id(), "at": CampaignSession.now(),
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
	_execute({
		"id": CampaignSession.new_id(), "at": CampaignSession.now(), "kind": "capture",
		"reason": "Расширение по решению игрока", "revision": expansion_plan["revision"],
		"quantity": _quantity, "cells": expansion_plan["cells"], "use_logistics": _use_logistics,
	})


func _on_economy_intent(action: String, payload: Dictionary) -> void:
	if _input_locked or not session.state.has("economy") or hud.menu_overlay.visible:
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
	var result := session.execute(command)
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
	if _input_locked or hud.menu_overlay.visible:
		return
	_input_locked = true
	var result := session.execute(command)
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


func _open_menu() -> void:
	if _input_locked:
		return
	_confirming_new = false
	if mode != Mode.LIVE:
		hud.show_campaign_menu(false, false, true,
			"Песочница работает в памяти." if mode == Mode.SANDBOX else "Снимки используются для проверки карты.",
			false, false)
		return
	var slot := session.store.inspect()
	var available: bool = slot["primary"]["ok"]
	var recoverable: bool = not available and slot["backup"]["ok"]
	var message := "Выберите, как открыть кампанию."
	if not available and (slot["primary"]["exists"] or slot["backup"]["exists"]):
		message = "Рабочее сохранение повреждено, отсутствует или несовместимо."
		message += " Доступна проверенная копия." if recoverable else " Подходящей резервной копии нет."
	elif not available:
		message = "Дарованная столице земля ожидает основания ханства."
	hud.show_campaign_menu(available, recoverable, not session.state.is_empty(), message, true, false)


func _on_menu_action(action: StringName) -> void:
	if _input_locked:
		return
	match action:
		&"close":
			if _confirming_new:
				_open_menu()
			else:
				hud.menu_overlay.hide()
		&"snapshots", &"sandbox", &"live":
			var paths := {&"snapshots": SNAPSHOTS_SCENE, &"sandbox": SANDBOX_SCENE, &"live": LIVE_SCENE}
			get_tree().change_scene_to_file(paths[action])
		&"resume", &"recover", &"new":
			if mode == Mode.LIVE:
				_open_saved_campaign(action)


func _open_saved_campaign(action: StringName) -> void:
	var result: Dictionary
	match action:
		&"resume":
			result = session.resume()
		&"recover":
			result = session.restore_backup()
		_:
			result = session.begin(starting_capture_cost, _confirming_new)
	if result["ok"]:
		_activate_session()
	elif result.get("code") == "confirm":
		_confirming_new = true
		hud.show_campaign_menu(false, false, not session.state.is_empty(),
			"Новая кампания заменит рабочее сохранение. Подтвердите замену или нажмите «Отмена».", true, true)
	else:
		hud.menu_status.text = result["message"]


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
	if _input_locked and not campaign.animating() and Time.get_ticks_msec() >= _unlock_at:
		_input_locked = false
		_refresh_campaign()
	if hud.menu_overlay.visible or not get_window().has_focus():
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
	if not loaded or hud.menu_overlay.visible:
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
