class_name EconomyEngine
extends RefCounted
## Validates synthetic inputs and applies every change through one signed ledger.

const DAILY_STATUSES := ["active", "rest", "illness", "leave", "missing", "pending"]
const WEEK_LENGTH := 7
const LEVEL_CAP := 100

var registry := EconomyRules.new()


func upgrade(legacy: Dictionary, opening: Dictionary, legacy_supply: int) -> Dictionary:
	var state := legacy.duplicate(true)
	state["format_version"] = 2
	state["rules_version"] = 2
	state["economy"] = {
		"active_version": EconomyRules.DEFAULT_VERSION, "legacy_events": legacy["history"].size(),
		"commands": [], "ledger": [], "day": 0,
		"strength_pct": 0, "cardio_counted": false, "confirmed_week": false,
		"paid_week": 0, "convoy_week": 0,
	}
	var balances := EconomyRules.zero()
	for record: Dictionary in legacy["history"]:
		var delta := EconomyRules.zero()
		match record["kind"]:
			"founded":
				delta = opening.duplicate()
			"captured":
				delta["power"] = -record["value"]
			"test_supply":
				delta["power"] = legacy_supply
			_:
				continue
		for key: String in EconomyRules.RESOURCES:
			balances[key] += delta[key]
		_append(state, {"id": record["operation_id"], "at": record["date"]}, "legacy_" + record["kind"],
			record["reason"], delta, balances, 1)
	return state


func quote(state: Dictionary, cells: int, use_logistics: bool, effects := {}) -> Dictionary:
	var config := registry.get_version(state["economy"]["active_version"])
	var policy: Dictionary = config["capture"]
	var unit: int = policy["power"]
	var per_cell: int = policy["logistics_per_cell"]
	var limit := mini(unit - 1, int(effects.get("discount_cap", unit - 1)))
	var standing := mini(limit, int(effects.get("discount", 0)))
	var discount := mini(int(policy["discount"]), limit - standing)
	var discounted := mini(cells, int(state["resources"]["logistics"]) / per_cell) if use_logistics else 0
	var price := {"power": cells * (unit - standing) - discounted * discount,
		"logistics": discounted * per_cell if discount > 0 or not state.has("balance") else 0}
	if state.has("balance"):
		price["provisions"] = cells * int(policy["provisions"])
		price["gold"] = cells * int(policy["gold"])
		price["base"] = cells * unit
		price["standing_discount"] = cells * standing
		price["logistics_discount"] = discounted * discount
		price["limit"] = limit
	return price


func capture_debit(price: Dictionary) -> Dictionary:
	var debit := EconomyRules.zero()
	for key: String in EconomyRules.RESOURCES:
		debit[key] = -int(price.get(key, 0))
	return debit


func caps(state: Dictionary) -> Dictionary:
	var result: Dictionary = registry.get_version(state["economy"]["active_version"])["caps"].duplicate()
	for key: String in state.get("balance", {}).get("warehouse", {}):
		result[key] = int(result[key]) + int(state["balance"]["warehouse"][key])
	return result


func affordable(resources: Dictionary, delta: Dictionary) -> Dictionary:
	var missing := {}
	for key: String in EconomyRules.RESOURCES:
		var remainder: int = resources[key] + delta.get(key, 0)
		if remainder < 0:
			missing[key] = -remainder
	return missing


func settle_capture(state: Dictionary, command: Dictionary, price: Dictionary, first_fortresses: Array[String]) -> void:
	var detail := "Освоение территории"
	if state.has("balance"):
		detail = "Мощь: база %d − здания и Аксу %d − логистика %d" % [price["base"], price["standing_discount"], price["logistics_discount"]]
	_transact(state, command, "capture", detail, capture_debit(price))
	if state.has("balance"):
		state["economy"]["ledger"].back()["pricing"] = price.duplicate()
	var config := registry.get_version(state["economy"]["active_version"])
	for id in first_fortresses:
		var data: Dictionary = config["fortresses"][id]
		var key := "first:" + id
		state["fortress_records"][id]["reward_keys"].append(key)
		_transact(state, command, "fortress_first", id, data["first"])


func apply_operation(state: Dictionary, command: Dictionary, owned_fortresses: Array[String], effects := {}) -> Dictionary:
	var economy: Dictionary = state["economy"]
	var config := registry.get_version(economy["active_version"])
	match command["kind"]:
		"development":
			return _day(state, command, config, owned_fortresses, effects)
		"convoy":
			var week := _week(maxi(1, economy["day"]))
			if economy["convoy_week"] == week:
				return failure("period", "Обоз на эту игровую неделю уже снаряжён.")
			var convoy := convoy_delta(config, effects)
			var shortfall := affordable(state["resources"], convoy)
			if not shortfall.is_empty():
				return failure("funds", "Не хватает: " + EconomyRules.describe(shortfall, false))
			if state["resources"]["logistics"] + int(convoy["logistics"]) > int(caps(state)["logistics"]):
				return failure("limit", "Для полного груза обоза не хватает места.")
			economy["convoy_week"] = week
			_transact(state, command, "convoy", "Снаряжение обоза", convoy)
		"test_supply":
			if not state["settings"]["sandbox"]:
				return failure("operation", "Тестовые начисления доступны в песочнице.")
			var resource: Variant = command.get("resource", "power")
			if not resource is String or not EconomyRules.RESOURCES.has(resource):
				return failure("resource", "Неизвестный ресурс.")
			_transact(state, command, "sandbox", "Тестовое пополнение",
				{resource: config["sandbox_grants"][resource]})
		"change_economy":
			var version: Variant = command.get("next_version")
			if not state["settings"]["sandbox"] or not EconomyRules.is_integer(version, 2, 100) \
					or version <= economy["active_version"] or registry.get_version(int(version)).is_empty():
				return failure("version", "Новая версия правил недоступна в этой кампании.")
			_transact(state, command, "version", "Переход на правила v%d" % version, {})
			economy["active_version"] = int(version)
		_:
			return failure("operation", "Неизвестная экономическая операция.")
	return {"ok": true, "cells": []}


func _day(state: Dictionary, command: Dictionary, config: Dictionary, owned: Array[String], effects: Dictionary) -> Dictionary:
	var economy: Dictionary = state["economy"]
	var status: Variant = command.get("status")
	var nutrition: Variant = command.get("nutrition")
	var progress: Variant = command.get("strength_pct")
	var cardio: Variant = command.get("cardio")
	var confirmed: Variant = command.get("confirmed")
	var day_value: Variant = command.get("day")
	if command.get("synthetic") != true:
		return failure("source", "Разрешены только синтетические события.")
	if not EconomyRules.is_integer(day_value, 1, 1_000_000) or day_value != economy["day"] + 1:
		return failure("period", "День уже обработан или пришёл вне очереди.")
	if not status is String or status not in DAILY_STATUSES or not nutrition is String \
			or not config["nutrition_percent"].has(nutrition) or not EconomyRules.is_integer(progress, 0, 500) \
			or not cardio is bool or not confirmed is bool:
		return failure("input", "Некорректные данные синтетического дня.")
	var training_active: bool = status == "active" and confirmed
	var nutrition_ready: Variant = command.get("nutrition_confirmed", confirmed and status in ["active", "rest"]) \
		if config.get("independent_nutrition", false) else training_active
	var nutrition_enabled: Variant = command.get("nutrition_enabled", true)
	if not nutrition_ready is bool or not nutrition_enabled is bool:
		return failure("input", "Не указан статус подтверждения питания.")
	nutrition_ready = nutrition_ready and nutrition_enabled
	var day: int = day_value
	economy["day"] = day
	if day % WEEK_LENGTH == 1:
		economy["strength_pct"] = 0
		economy["cardio_counted"] = false
		economy["confirmed_week"] = false
	_transact(state, command, "day", "%s / %s%s" % [status, nutrition, "" if confirmed else " · ожидает"], {})
	var nutrition_percent: int = config["nutrition_percent"][nutrition]
	if nutrition_ready and nutrition_percent > 0:
		economy["confirmed_week"] = true
		_transact(state, command, "nutrition", nutrition, _share(config["nutrition_daily"], nutrition_percent, 0))
	if training_active:
		var strength := mini(int(progress), LEVEL_CAP)
		var previous: int = economy["strength_pct"]
		if strength > previous:
			economy["strength_pct"] = strength
			economy["confirmed_week"] = true
			_transact(state, command, "strength", "Недельный прогресс %d%%" % strength,
				_share(config["strength_weekly"], strength, previous))
		if cardio and not economy["cardio_counted"]:
			economy["cardio_counted"] = true
			economy["confirmed_week"] = true
			_transact(state, command, "cardio", "Подтверждение недели", config["cardio_weekly"])
	if day % WEEK_LENGTH == 0 and economy["paid_week"] < _week(day):
		economy["paid_week"] = _week(day)
		_transact(state, command, "passive", "Казна недели %d" % _week(day), config["passive_weekly"])
		var building_income := {}
		for resource in ["gold", "provisions", "logistics"]:
			if effects.get(resource, 0) > 0:
				building_income[resource] = effects[resource]
		if not building_income.is_empty():
			_transact(state, command, "building_weekly", "Действующие здания", building_income)
		if economy["confirmed_week"]:
			for id in owned:
				_transact(state, command, "fortress_weekly", id, config["fortresses"][id]["weekly"])
	return {"ok": true, "cells": []}


func post_construction(state: Dictionary, command: Dictionary, gold: int, detail: String, provisions := 0) -> void:
	_transact(state, command, "construction", detail, {"gold": -gold, "provisions": -provisions})


func convoy_delta(config: Dictionary, effects: Dictionary) -> Dictionary:
	var delta: Dictionary = config["convoy"].duplicate()
	delta["logistics"] = int(delta["logistics"]) + int(effects.get("convoy_bonus", 0))
	return delta


func _share(pool: Dictionary, level: int, previous: int) -> Dictionary:
	var result := EconomyRules.zero()
	for key: String in EconomyRules.RESOURCES:
		var total: int = pool[key]
		result[key] = total * level / LEVEL_CAP - total * previous / LEVEL_CAP
	return result


func _transact(state: Dictionary, command: Dictionary, kind: String, detail: String, requested: Dictionary) -> void:
	# Debits are quoted and checked before the caller accepts any changes.
	var config := registry.get_version(state["economy"]["active_version"])
	var balances: Dictionary = state["resources"]
	var limits := caps(state)
	var overflow := EconomyRules.zero()
	var actual := EconomyRules.zero()
	for key: String in EconomyRules.RESOURCES:
		var quantity: int = requested.get(key, 0)
		if quantity > 0:
			var received := mini(quantity, maxi(0, int(limits[key]) - int(balances[key])))
			overflow[key] = quantity - received
			quantity = received
		balances[key] += quantity
		actual[key] = quantity
	_append(state, command, kind, detail, actual, balances, config["version"])
	if state.has("balance"):
		state["economy"]["ledger"].back()["overflow"] = overflow


func _append(state: Dictionary, command: Dictionary, kind: String, detail: String,
		delta: Dictionary, balances: Dictionary, version: int) -> void:
	var ledger: Array = state["economy"]["ledger"]
	ledger.append({
		"id": "%s:%06d" % [command["id"], ledger.size() + 1], "operation_id": command["id"],
		"date": command["at"], "day": state["economy"]["day"], "kind": kind, "detail": detail,
		"delta": delta, "balance": balances.duplicate(), "version": version,
	})


static func _week(day: int) -> int:
	return (day - 1) / WEEK_LENGTH + 1


static func failure(code: String, message: String) -> Dictionary:
	return {"ok": false, "code": code, "message": message}
