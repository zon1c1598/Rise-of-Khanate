class_name ConstructionEngine
extends RefCounted
## Building state is owned by the campaign snapshot. Ownership is derived from territory.

const VERSION := 1
const ECONOMY_VERSION := 4

var world: WorldDefinition
var catalog: Dictionary


func configure(map: WorldDefinition) -> void:
	world = map
	var file := FileAccess.open("res://data/construction/v1.json", FileAccess.READ)
	if file != null:
		var loaded: Variant = JSON.parse_string(file.get_as_text())
		if loaded is Dictionary and loaded.get("version") == VERSION:
			catalog = loaded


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


func quote(state: Dictionary, city: String, type: String) -> Dictionary:
	if not state.has("construction") or not world.cities_by_id.has(city) or not catalog["buildings"].has(type):
		return EconomyEngine.failure("input", "Неизвестная крепость или тип здания.")
	var spec: Dictionary = catalog["buildings"][type]
	var current := level(state, city, type)
	var maximum: int = spec["levels"].size()
	var price: int = spec["gold"][current] if current < maximum else 0
	var rank: int = catalog["ranks"].find(world.cities_by_id[city]["rank"]) + 1
	var code := ""
	var reason := ""
	if not owns(state, city):
		code = "ownership"
		reason = "Крепость вне владений. Постройки сохраняются."
	elif (type == "palace" and city != catalog["capital"]) or rank < int(spec["rank"]):
		code = "placement"
		reason = "Дворец доступен только в столице." if type == "palace" else "Требуется ранг крепости %s." % catalog["ranks"][int(spec["rank"]) - 1]
	elif current >= maximum:
		code = "maximum"
		reason = "Достигнут максимальный уровень."
	elif type != "palace" and current > 0 and level(state, catalog["capital"], "palace") < current + 1:
		code = "palace"
		reason = "Требуется дворец уровня %d." % (current + 1)
	elif state["resources"]["gold"] < price:
		code = "funds"
		reason = "Не хватает %d золота." % (price - int(state["resources"]["gold"]))
	return {"ok": code.is_empty(), "code": code, "message": reason, "city": city, "building": type,
		"level": current, "max": maximum, "gold": price, "revision": state["operation_ids"].size(),
		"current_effect": int(spec["levels"][current - 1]) if current > 0 else 0,
		"next_effect": int(spec["levels"][current]) if current < maximum else 0}


func apply(state: Dictionary, command: Dictionary, economy: EconomyEngine) -> Dictionary:
	var city: Variant = command.get("city")
	var type: Variant = command.get("building")
	if not city is String or not type is String:
		return EconomyEngine.failure("input", "Укажите крепость и здание.")
	var offer := quote(state, city, type)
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
	economy.post_construction(state, command, offer["gold"], "%s · %s · уровень %d" % [
		world.cities_by_id[city]["name"], catalog["buildings"][type]["name"], entry["level"]])
	return {"ok": true, "cells": []}


func effects(state: Dictionary) -> Dictionary:
	if not state.has("construction"):
		return {}
	var totals := {"discount": 0, "gold": 0, "provisions": 0, "logistics": 0, "defense": 0, "convoy_bonus": 0}
	for building: Dictionary in state["construction"]["buildings"].values():
		if not owns(state, building["city"]):
			continue
		var spec: Dictionary = catalog["buildings"][building["type"]]
		var effect: String = spec["effect"]
		var value: int = spec["levels"][int(building["level"]) - 1]
		if effect == "palace":
			continue
		if effect == "defense":
			totals[effect] = maxi(totals[effect], value)
		else:
			totals[effect] += value
	for city: String in catalog["specialties"]:
		if owns(state, city):
			totals["discount"] += int(catalog["specialties"][city]["discount"])
	totals["convoy_bonus"] = totals["logistics"]
	for key: String in totals:
		totals[key] = mini(totals[key], int(catalog["caps"][key]))
	totals["discount_cap"] = int(catalog["caps"]["discount"])
	return totals
