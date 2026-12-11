class_name TerritoryCampaign
extends RefCounted
## Versioned rules over stable IDs. No scene, clock, or filesystem dependencies.

const BALANCE_VERSION := 8
const CAPITAL := "kz_pvl_pavlodar"
const FORMAT_VERSION := 1
const RULES_VERSION := 1
const DEFAULT_COST := 20
const MAX_BATCH := 5
const SUPPLY := 200
const MAX_POWER := 2_000_000
const INITIAL_RESOURCES := {"gold": 460, "provisions": 780, "power": 310, "logistics": 120}

var world: WorldDefinition
var economy := EconomyEngine.new()
var construction := ConstructionEngine.new()
var _priority: Array[String] = []
var _protected: Dictionary = {}
var _areas: Dictionary = {}


func configure(map: WorldDefinition) -> void:
	world = map
	construction.configure(map)
	var capital: Vector2 = world.cities_by_id[CAPITAL]["position"]
	for id: String in world.start_ids:
		_protected[id] = true
	for cell: Dictionary in world.cells:
		_priority.append(cell["id"])
		var area := 0.0
		for triangle: PackedVector2Array in cell["triangles"]:
			area += absf((triangle[1] - triangle[0]).cross(triangle[2] - triangle[0])) * 0.5
		_areas[cell["id"]] = area * pow(world.meters_per_unit / 1000.0, 2.0)
	_priority.sort_custom(func(a: String, b: String) -> bool:
		var first: float = capital.distance_squared_to(world.cells_by_id[a]["position"])
		var second: float = capital.distance_squared_to(world.cells_by_id[b]["position"])
		return a < b if first == second else first < second)


func found(id: String, at: String, cost: int, sandbox: bool) -> Dictionary:
	var state := {
		"format_version": FORMAT_VERSION, "rules_version": RULES_VERSION,
		"map_version": world.manifest["map_version"], "campaign_id": id, "created_at": at,
		"settings": {"capture_power_cost": cost, "sandbox": sandbox},
		"holdings": world.start_ids.duplicate(), "ever_owned": world.start_ids.duplicate(), "lost": [],
		"resources": INITIAL_RESOURCES.duplicate(), "historical_max": world.start_ids.size(),
		"operation_ids": {}, "history": [],
		"fortress_records": {CAPITAL: {"first_control": id + ":founded", "reward_keys": []}},
	}
	state["holdings"].sort()
	state["ever_owned"].sort()
	_event(state, {"id": id, "at": at, "reason": "Основание кампании"}, "founded",
		world.start_ids, [CAPITAL], world.start_ids.size())
	return state


func holdings_set(state: Dictionary) -> Dictionary:
	var owned := {}
	for id: String in state["holdings"]:
		owned[id] = true
	return owned


func area_km2(ids: Array) -> float:
	var area := 0.0
	for id: String in ids:
		area += _areas[id]
	return area


func frontier(owned: Dictionary) -> Array[String]:
	var result: Array[String] = []
	for id in _priority:
		if not owned.has(id) and _can_add(id, owned):
			result.append(id)
	return result


func connected(owned: Dictionary) -> bool:
	var capital: String = world.cities_by_id[CAPITAL]["cell_id"]
	if not owned.has(capital):
		return false
	var open: Array[String] = [capital]
	var seen := {capital: true}
	var cursor := 0
	while cursor < open.size():
		for neighbor: String in world.cells_by_id[open[cursor]]["neighbor_ids"]:
			if owned.has(neighbor) and not seen.has(neighbor):
				seen[neighbor] = true
				open.append(neighbor)
		cursor += 1
	return seen.size() == owned.size()


func connected_to_core(state: Dictionary) -> bool:
	var owned := holdings_set(state)
	for id in _protected:
		if not owned.has(id):
			return false
	return connected(owned)


func capture_plan(state: Dictionary, quantity: int, use_logistics := false) -> Dictionary:
	if quantity < 1 or quantity > MAX_BATCH:
		return _error("quantity", "За один ход можно присоединить от 1 до 5 клеток.")
	var owned := holdings_set(state)
	var available := frontier(owned)
	var frontier_count := available.size()
	var cells: Array[String] = []
	while cells.size() < quantity and not available.is_empty():
		var id := available[0]
		cells.append(id)
		owned[id] = true
		available = frontier(owned)
	var price := {"power": cells.size() * int(state["settings"]["capture_power_cost"]), "logistics": 0}
	if state.has("economy"):
		price = economy.quote(state, cells.size(), use_logistics, construction.effects(state))
	var missing := economy.affordable(state["resources"], economy.capture_debit(price))
	var error := ""
	if cells.is_empty():
		error = "Павлодарская область уже освоена."
	elif not missing.is_empty():
		error = "Не хватает: " + EconomyRules.describe(missing, false)
	return {"ok": error.is_empty(), "message": error, "cells": cells, "cost": price["power"],
		"logistics_cost": price["logistics"], "price": price, "frontier": frontier_count, "fortresses": _fortresses(cells),
		"result_count": owned.size(), "revision": state["operation_ids"].size()}


func retreat_plan(state: Dictionary, quantity: int) -> Array[String]:
	var owned := holdings_set(state)
	var cells: Array[String] = []
	var defense: int = construction.effects(state).get("defense", 0)
	var losses := maxi(1, quantity - defense) if quantity > 0 else 0
	if state.has("balance"):
		losses = _retreat_quote(state, quantity, defense).x
	for step in range(clampi(losses, 0, MAX_BATCH)):
		var id := _retreat_candidate(owned)
		if id.is_empty():
			break
		owned.erase(id)
		cells.append(id)
	return cells


func apply(state: Dictionary, command: Dictionary) -> Dictionary:
	var invalid := _validate_command(state, command)
	if not invalid.is_empty():
		return invalid
	var candidate := state.duplicate(true)
	var plan := _apply_validated(candidate, command)
	if not plan["ok"]:
		return plan
	plan["state"] = candidate
	plan["events"] = candidate["history"].slice(state["history"].size())
	return plan


## The simulator owns its snapshot exclusively. Commands use the same rules
## without copying the entire accumulated ledger before each synthetic day.
func apply_to_snapshot(state: Dictionary, command: Dictionary) -> Dictionary:
	var invalid := _validate_command(state, command)
	return _apply_validated(state, command) if invalid.is_empty() else invalid


func _apply_validated(state: Dictionary, command: Dictionary) -> Dictionary:
	return _apply_v2(state, command) if state.has("economy") else _apply_command(state, command)


func activate_balance(state: Dictionary, version: int, fresh: bool) -> void:
	state["format_version"] = 4
	state["rules_version"] = 4
	state["balance"] = {"start_revision": state["economy"]["commands"].size(), "version": version,
		"fresh": fresh, "wall_remainder": 0, "warehouse": {}}
	state["construction"]["catalog_version"] = 2
	state["balance"]["warehouse"] = construction.warehouse(state)
	state["economy"]["active_version"] = version
	if fresh:
		var opening: Dictionary = economy.registry.get_version(version)["opening"]
		var resources := {}
		for key: String in EconomyRules.RESOURCES:
			resources[key] = int(opening[key])
		state["resources"] = resources
		state["economy"]["ledger"][0]["delta"] = resources.duplicate()
		state["economy"]["ledger"][0]["balance"] = resources.duplicate()
		state["economy"]["ledger"][0]["version"] = version


func _retreat_quote(state: Dictionary, quantity: int, defense: int) -> Vector2i:
	if quantity <= 1 or defense <= 0:
		return Vector2i(maxi(0, quantity), 0 if defense <= 0 else state["balance"]["wall_remainder"])
	var scaled: int = quantity * defense + int(state["balance"]["wall_remainder"])
	var policy := economy.registry.get_version(state["economy"]["active_version"])
	var protected_cells := mini(quantity - 1, mini(int(policy["retreat"]["max_blocked"]), scaled / 100))
	return Vector2i(quantity - protected_cells, scaled % 100)


func _validate_command(state: Dictionary, command: Dictionary) -> Dictionary:
	var operation_id: Variant = command.get("id")
	if not valid_id(operation_id) or operation_id == state["campaign_id"]:
		return _error("id", "Требуется уникальный идентификатор операции.")
	if state["operation_ids"].has(operation_id):
		return _error("duplicate", "Эта операция уже учтена.")
	if not valid_date(command.get("at")) or not command.get("reason") is String:
		return _error("metadata", "Укажите дату и причину операции.")
	var reason: String = command["reason"]
	if reason.strip_edges().is_empty() or reason.length() > 160:
		return _error("metadata", "Укажите краткую причину операции.")
	if not command.get("kind") is String or not bounded_integer(command.get("quantity", 1), 1, MAX_BATCH):
		return _error("quantity", "Некорректный тип операции или число клеток.")
	return {}


func upgrade_economy(legacy: Dictionary) -> Dictionary:
	return economy.upgrade(legacy, INITIAL_RESOURCES, SUPPLY)


func _apply_v2(state: Dictionary, supplied: Dictionary) -> Dictionary:
	var version: int = state["economy"]["active_version"]
	if supplied.get("version", version) != version:
		return _error("version", "Экономические правила изменились. Обновите предпросмотр.")
	var kind: String = supplied["kind"]
	var command := {"id": supplied["id"], "kind": kind, "at": supplied["at"],
		"reason": supplied["reason"], "version": version}
	var result: Dictionary
	if kind == "capture":
		var revision: int = state["operation_ids"].size()
		if supplied.get("revision", revision) != revision:
			return _error("stale", "Владения или казна изменились. Проверьте новый предпросмотр.")
		var logistics: Variant = supplied.get("use_logistics", false)
		if not logistics is bool:
			return _error("input", "Некорректный выбор логистики.")
		var quantity: int = supplied.get("quantity", 1)
		var selected: Variant = supplied.get("cells") if supplied.has("cells") else capture_plan(state, quantity, logistics)["cells"]
		if not selected is Array or selected.is_empty() or selected.size() > quantity:
			return _error("cells", "Некорректный маршрут освоения.")
		for id: Variant in selected:
			if not id is String or not world.cells_by_id.has(id):
				return _error("adjacency", "Маршрут содержит неизвестную клетку.")
		var first_fortresses: Array[String] = []
		for id in _fortresses(selected):
			if not state["fortress_records"].has(id):
				first_fortresses.append(id)
		command.merge({"cells": selected.duplicate(), "quantity": quantity, "use_logistics": logistics})
		var price := economy.quote(state, selected.size(), logistics, construction.effects(state))
		var missing := economy.affordable(state["resources"], economy.capture_debit(price))
		if not missing.is_empty():
			return _error("funds", "Не хватает: " + EconomyRules.describe(missing, false))
		result = _apply_command(state, command, price["power"])
		if result["ok"]:
			economy.settle_capture(state, command, price, first_fortresses)
	elif kind == "retreat":
		command["quantity"] = int(supplied.get("quantity", 1))
		result = _apply_command(state, command)
	elif kind == "construction" and state.has("construction"):
		for key in ["city", "building", "target_level", "revision"]:
			command[key] = supplied.get(key)
		result = construction.apply(state, command, economy)
		if result["ok"]:
			command["target_level"] = int(command["target_level"])
			command["revision"] = int(command["revision"])
	else:
		match kind:
			"development":
				for key in ["synthetic", "day", "status", "nutrition", "strength_pct", "cardio", "confirmed"]:
					command[key] = supplied.get(key)
				if version >= ConstructionEngine.ECONOMY_VERSION and supplied.has("nutrition_confirmed"):
					command["nutrition_confirmed"] = supplied["nutrition_confirmed"]
				if state.has("balance") and supplied.has("nutrition_enabled"):
					command["nutrition_enabled"] = supplied["nutrition_enabled"]
			"test_supply":
				command["resource"] = supplied.get("resource", "power")
			"change_economy":
				command["next_version"] = supplied.get("next_version")
				if command["next_version"] not in [2, 3]:
					return _error("version", "Профиль строительства активируется при миграции.")
		result = economy.apply_operation(state, command, _fortresses(state["holdings"]), construction.effects(state))
	if result["ok"]:
		for key in ["day", "strength_pct", "next_version"]:
			if command.has(key):
				command[key] = int(command[key])
		if not state["operation_ids"].has(command["id"]):
			state["operation_ids"][command["id"]] = state["operation_ids"].size() + 1
		state["economy"]["commands"].append(command)
	return result


func _apply_command(state: Dictionary, command: Dictionary, quoted_power := -1) -> Dictionary:
	var owned := holdings_set(state)
	var cells: Array = []
	var kind: String = command.get("kind", "")
	var quantity: int = command.get("quantity", 1)
	if quantity < 1 or quantity > MAX_BATCH:
		return _error("quantity", "За один ход можно изменить от 1 до 5 клеток.")
	if kind == "capture":
		if command.has("revision") and command["revision"] != state["operation_ids"].size():
			return _error("stale", "Владения изменились. Проверьте новый предпросмотр.")
		if command.has("cells"):
			if not command["cells"] is Array:
				return _error("cells", "Некорректный список земель.")
			cells = command["cells"]
		else:
			cells = capture_plan(state, quantity)["cells"]
		if cells.is_empty() or cells.size() > quantity:
			return _error("cells", "На границе нет земель для присоединения.")
		for id: Variant in cells:
			if not id is String or not _can_add(id, owned):
				return _error("adjacency", "Клетка уже принадлежит ханству или не смежна с владениями.")
			owned[id] = true
		var cost := quoted_power if quoted_power >= 0 else cells.size() * int(state["settings"]["capture_power_cost"])
		if cost > int(state["resources"]["power"]):
			return _error("funds", "Недостаточно военной мощи.")
		if quoted_power < 0:
			state["resources"]["power"] -= cost
		_acquisition_events(state, command, cells, owned.size(), cost)
	elif kind == "retreat":
		cells = retreat_plan(state, quantity)
		if cells.is_empty():
			return _error("protected", "Стартовое ядро и связь со столицей защищены.")
		if state.has("balance"):
			state["balance"]["wall_remainder"] = _retreat_quote(state, quantity, construction.effects(state)["defense"]).y
		for id: String in cells:
			owned.erase(id)
			state["lost"].append(id)
		_event(state, command, "retreated", cells)
		var lost_fortresses := _fortresses(cells)
		if not lost_fortresses.is_empty():
			_event(state, command, "fortress_lost", cells, lost_fortresses)
	elif kind == "test_supply" and state["settings"]["sandbox"]:
		if state["resources"]["power"] > MAX_POWER - SUPPLY:
			return _error("limit", "Достигнут предел запаса военной мощи.")
		state["resources"]["power"] += SUPPLY
		_event(state, command, "test_supply", [], [], SUPPLY)
	else:
		return _error("operation", "Эта операция недоступна в текущем режиме.")
	state["holdings"] = owned.keys()
	state["holdings"].sort()
	state["ever_owned"].sort()
	state["lost"].sort()
	state["operation_ids"][command["id"]] = state["operation_ids"].size() + 1
	return {"ok": true, "cells": cells}


func _can_add(id: String, owned: Dictionary) -> bool:
	if owned.has(id) or not world.cells_by_id.has(id) or not world.cells_by_id[id]["claimable"]:
		return false
	for neighbor: String in world.cells_by_id[id]["neighbor_ids"]:
		if owned.has(neighbor):
			return true
	return false


func _retreat_candidate(owned: Dictionary) -> String:
	# Farthest first. Use the same stable tie-breaker in reverse order.
	for index in range(_priority.size() - 1, -1, -1):
		var id := _priority[index]
		if not owned.has(id) or _protected.has(id) or not _on_boundary(id, owned):
			continue
		owned.erase(id)
		var remains_connected := connected(owned)
		owned[id] = true
		if remains_connected:
			return id
	return ""


func _on_boundary(id: String, owned: Dictionary) -> bool:
	if world.perimeter_cells.has(id):
		return true
	for neighbor: String in world.cells_by_id[id]["neighbor_ids"]:
		if not owned.has(neighbor):
			return true
	return false


func _fortresses(ids: Array) -> Array[String]:
	var result: Array[String] = []
	for id: String in ids:
		var fortress: Variant = world.cells_by_id[id]["settlement_id"]
		if fortress is String:
			result.append(fortress)
	return result


func _acquisition_events(state: Dictionary, command: Dictionary, cells: Array, total: int, cost: int) -> void:
	var restored: Array[String] = []
	for id: String in cells:
		if id in state["ever_owned"]:
			restored.append(id)
			state["lost"].erase(id)
		else:
			state["ever_owned"].append(id)
	_event(state, command, "captured", cells, [], cost)
	if not restored.is_empty():
		_event(state, command, "reclaimed", restored, _fortresses(restored))
	var captured := _fortresses(cells)
	if not captured.is_empty():
		_event(state, command, "fortress_captured", cells, captured)
		for fortress in captured:
			if not state["fortress_records"].has(fortress):
				state["fortress_records"][fortress] = {
					"first_control": command["id"] + ":fortress_captured", "reward_keys": [],
				}
	if total > state["historical_max"]:
		state["historical_max"] = total
		_event(state, command, "record", cells, [], total)


func _event(state: Dictionary, command: Dictionary, kind: String, cells: Array, fortresses := [], value := 0) -> void:
	state["history"].append({
		"id": command["id"] + ":" + kind, "operation_id": command["id"],
		"date": command["at"], "reason": command["reason"], "kind": kind,
		"cells": cells.duplicate(), "fortresses": fortresses.duplicate(), "value": value,
	})


func validate(state: Dictionary, allow_sandbox := false) -> bool:
	if state.get("map_version") != world.manifest["map_version"] or not state.get("history") is Array:
		return false
	var history: Array = state["history"]
	if state.get("format_version") == 1 and state.get("rules_version") == 1:
		return _replay_legacy(state, history, allow_sandbox) == state
	var format: Variant = state.get("format_version")
	if format not in [2, 3, 4] or state.get("rules_version") != format:
		return false
	var data: Variant = state.get("economy")
	if not data is Dictionary or not data.get("commands") is Array \
			or not bounded_integer(data.get("legacy_events"), 1, history.size()):
		return false
	var legacy := _replay_legacy(state, history.slice(0, data["legacy_events"]), allow_sandbox)
	if legacy.is_empty() or economy.registry.get_version(EconomyRules.DEFAULT_VERSION).is_empty():
		return false
	var reconstructed := upgrade_economy(legacy)
	var boundary := -1
	if format >= 3:
		var buildings: Variant = state.get("construction")
		if catalog_unavailable() or not buildings is Dictionary \
				or not bounded_integer(buildings.get("start_revision"), 0, data["commands"].size()):
			return false
		boundary = int(buildings["start_revision"])
	var balance_at := -1
	var profile := 0
	var fresh := false
	if format == 4:
		var balance: Variant = state.get("balance")
		if not balance is Dictionary or construction.balanced_catalog.is_empty() \
				or not bounded_integer(balance.get("start_revision"), boundary, data["commands"].size()) \
				or not bounded_integer(balance.get("version"), 5, 8) or not balance.get("fresh") is bool:
			return false
		balance_at = int(balance["start_revision"])
		profile = int(balance["version"])
		fresh = balance["fresh"]
		if (not allow_sandbox and profile != BALANCE_VERSION) or economy.registry.get_version(profile).is_empty():
			return false
		if fresh and (balance_at != 0 or data["legacy_events"] != 1):
			return false
	for index in range(data["commands"].size() + 1):
		if index == boundary:
			construction.activate(reconstructed)
		if index == balance_at:
			activate_balance(reconstructed, profile, fresh)
		if index == data["commands"].size():
			break
		var row: Variant = data["commands"][index]
		if not row is Dictionary or not _validate_command(reconstructed, row).is_empty():
			return false
		if not _apply_v2(reconstructed, row)["ok"]:
			return false
	return reconstructed == state


func catalog_unavailable() -> bool:
	return construction.catalog.is_empty() or economy.registry.get_version(ConstructionEngine.ECONOMY_VERSION).is_empty()


func _replay_legacy(state: Dictionary, history: Array, allow_sandbox: bool) -> Dictionary:
	var id: Variant = state.get("campaign_id")
	var created: Variant = state.get("created_at")
	var settings: Variant = state.get("settings")
	if not valid_id(id) or not valid_date(created) or not settings is Dictionary:
		return {}
	var cost: Variant = settings.get("capture_power_cost")
	var sandbox: Variant = settings.get("sandbox")
	if not bounded_integer(cost, 1, 10_000) or not sandbox is bool or (sandbox and not allow_sandbox):
		return {}
	var replay := found(id, created, int(cost), sandbox)
	var cursor := 1
	if history.is_empty() or history[0] != replay["history"][0]:
		return {}
	while cursor < history.size():
		var entry: Variant = history[cursor]
		if not entry is Dictionary or not entry.get("cells") is Array:
			return {}
		var original_size: int = replay["history"].size()
		var operation_id: Variant = entry.get("operation_id")
		var reason: Variant = entry.get("reason")
		if not valid_id(operation_id) or operation_id == id or replay["operation_ids"].has(operation_id):
			return {}
		if not valid_date(entry.get("date")) or not reason is String or reason.strip_edges().is_empty() or reason.length() > 160:
			return {}
		var command := {"id": operation_id, "at": entry["date"], "reason": reason}
		match entry.get("kind"):
			"captured":
				command.merge({"kind": "capture", "quantity": entry["cells"].size(), "cells": entry["cells"]})
			"retreated":
				command.merge({"kind": "retreat", "quantity": entry["cells"].size()})
			"test_supply":
				command["kind"] = "test_supply"
			_:
				return {}
		if not _apply_command(replay, command)["ok"]:
			return {}
		for index in range(original_size, replay["history"].size()):
			if cursor >= history.size() or history[cursor] != replay["history"][index]:
				return {}
			cursor += 1
	return replay


static func bounded_integer(value: Variant, low: int, high: int) -> bool:
	return (value is int or value is float) and value >= low and value <= high and value == floorf(value)


static func valid_id(value: Variant) -> bool:
	if not value is String or value.is_empty() or value.length() > 128:
		return false
	for character in value:
		if not character in "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-:.":
			return false
	return true


static func valid_date(value: Variant) -> bool:
	if not value is String or value.length() != 20:
		return false
	if value.substr(4, 1) != "-" or value.substr(7, 1) != "-" or value.substr(10, 1) != "T" \
			or value.substr(13, 1) != ":" or value.substr(16, 1) != ":" or not value.ends_with("Z"):
		return false
	for span in [Vector2i(0, 4), Vector2i(5, 2), Vector2i(8, 2), Vector2i(11, 2), Vector2i(14, 2), Vector2i(17, 2)]:
		var part: String = value.substr(span.x, span.y)
		if not part.is_valid_int() or part.begins_with("-") or part.begins_with("+"):
			return false
	var seconds := Time.get_unix_time_from_datetime_string(value.substr(0, 19))
	return seconds > 0 and Time.get_datetime_string_from_unix_time(seconds) == value.substr(0, 19)


static func _error(code: String, message: String) -> Dictionary:
	return {"ok": false, "code": code, "message": message}
