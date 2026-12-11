class_name ConstructionEngine
extends RefCounted
## Building state is owned by the campaign snapshot. Ownership is derived from territory.

const VERSION := 1
const ECONOMY_VERSION := 4

var world: WorldDefinition
var catalog: Dictionary
var balanced_catalog: Dictionary


func configure(map: WorldDefinition) -> void:
	world = map
	catalog = _read_catalog(1)
	balanced_catalog = _read_catalog(2)


func _read_catalog(version: int) -> Dictionary:
	var file := FileAccess.open("res://data/construction/v%d.json" % version, FileAccess.READ)
	if file == null:
		return {}
	var loaded: Variant = JSON.parse_string(file.get_as_text())
	return loaded if loaded is Dictionary and loaded.get("version") == version else {}


func catalog_for(state: Dictionary) -> Dictionary:
	return balanced_catalog if state.has("balance") else catalog


func activate(state: Dictionary) -> void:
	state["format_version"] = 3
	state["rules_version"] = 3
	state["construction"] = {"catalog_version": VERSION,
		"start_revision": state["economy"]["commands"].size(), "buildings": {}}
	state["economy"]["active_version"] = ECONOMY_VERSION


func owns(state: Dictionary, city: String) -> bool:
	return world.cities_by_id.has(city) and world.cities_by_id[city]["cell_id"] in state["holdings"]


func level(state: Dictionary, city: String, type: String) -> int:
	return state.get("construction", {}).get("buildings", {}).get(city + "/" + type, {}).get("level", 0)


func quote(state: Dictionary, city: String, type: String, policy := {}) -> Dictionary:
	var config := catalog_for(state)
	if not state.has("construction") or not world.cities_by_id.has(city) or not config["buildings"].has(type):
		return EconomyEngine.failure("input", "Неизвестная крепость или тип здания.")
	var spec: Dictionary = config["buildings"][type]
	var current := level(state, city, type)
	var maximum: int = spec["levels"].size()
	var price: int = spec["gold"][current] if current < maximum else 0
	var provisions: int = policy.get("building_provisions", [0, 0, 0, 0, 0])[current] if current < maximum else 0
	var rank: int = config["ranks"].find(world.cities_by_id[city]["rank"]) + 1
	var code := ""
	var reason := ""
	if not owns(state, city):
		code = "ownership"
		reason = "Крепость вне владений. Постройки сохраняются."
	elif (type == "palace" and city != config["capital"]) or rank < int(spec["rank"]):
		code = "placement"
		reason = "Дворец доступен только в столице." if type == "palace" else "Требуется ранг крепости %s." % config["ranks"][int(spec["rank"]) - 1]
	elif current >= maximum:
		code = "maximum"
		reason = "Достигнут максимальный уровень."
	elif type != "palace" and current > 0 and level(state, config["capital"], "palace") < current + 1:
		code = "palace"
		reason = "Требуется дворец уровня %d." % (current + 1)
	elif state["resources"]["gold"] < price:
		code = "funds"
		reason = "Не хватает %d золота." % (price - int(state["resources"]["gold"]))
	if code.is_empty() and state["resources"]["provisions"] < provisions:
		code = "funds"
		reason = "Не хватает %d провизии." % (provisions - int(state["resources"]["provisions"]))
	return {"ok": code.is_empty(), "code": code, "message": reason, "city": city, "building": type,
		"level": current, "max": maximum, "gold": price, "provisions": provisions, "revision": state["operation_ids"].size(),
		"current_effect": int(spec["levels"][current - 1]) if current > 0 else 0,
		"next_effect": int(spec["levels"][current]) if current < maximum else 0}


func apply(state: Dictionary, command: Dictionary, economy: EconomyEngine) -> Dictionary:
	var city: Variant = command.get("city")
	var type: Variant = command.get("building")
	if not city is String or not type is String:
		return EconomyEngine.failure("input", "Укажите крепость и здание.")
	var policy := economy.registry.get_version(state["economy"]["active_version"])
	var offer := quote(state, city, type, policy)
	if command.get("revision") != offer.get("revision"):
		return EconomyEngine.failure("stale", "Казна изменилась. Проверьте новую смету.")
	if not offer["ok"]:
		return offer
	if command.get("target_level") != offer["level"] + 1:
		return EconomyEngine.failure("level", "Уровни улучшаются по одному.")
	var id: String = city + "/" + type
	var entry: Dictionary = state["construction"]["buildings"].get(id, {"city": city, "type": type, "level": 0, "history": []})
	entry["level"] = int(command["target_level"])
	entry["history"].append(command["id"])
	state["construction"]["buildings"][id] = entry
	if state.has("balance") and type == "palace":
		state["balance"]["warehouse"] = warehouse(state)
	economy.post_construction(state, command, offer["gold"], "%s · %s · уровень %d" % [
		world.cities_by_id[city]["name"], catalog_for(state)["buildings"][type]["name"], entry["level"]], offer["provisions"])
	return {"ok": true, "cells": []}


func effects(state: Dictionary) -> Dictionary:
	if not state.has("construction"):
		return {}
	var config := catalog_for(state)
	var totals := {"discount": 0, "gold": 0, "provisions": 0, "logistics": 0, "defense": 0, "convoy_bonus": 0}
	for building: Dictionary in state["construction"]["buildings"].values():
		if not owns(state, building["city"]):
			continue
		var spec: Dictionary = config["buildings"][building["type"]]
		var effect: String = spec["effect"]
		var value: int = spec["levels"][int(building["level"]) - 1]
		if effect == "palace":
			continue
		if effect == "defense":
			totals[effect] = maxi(totals[effect], value)
		else:
			totals[effect] += value
	for city: String in config["specialties"]:
		if owns(state, city):
			totals["discount"] += int(config["specialties"][city]["discount"])
	totals["convoy_bonus"] = totals["logistics"]
	for key: String in totals:
		totals[key] = mini(totals[key], int(config["caps"][key]))
	totals["discount_cap"] = int(config["caps"]["discount"])
	return totals


func warehouse(state: Dictionary) -> Dictionary:
	if not state.has("balance"):
		return {}
	var config := catalog_for(state)
	var palace := level(state, config["capital"], "palace")
	var result := {}
	for key: String in EconomyRules.RESOURCES:
		result[key] = int(config["warehouses"][key][palace])
	return result
