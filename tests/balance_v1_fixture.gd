extends RefCounted
## In-memory experiment. Its synthetic ledger is intentionally never given to CampaignStore.

const HISTORY_SIZE := 12
const CORE := 5
const CELL_LIMIT := 160

class ExperimentalEconomy extends EconomyEngine:
	var indexed := false

	func quote(state: Dictionary, cells: int, use_logistics: bool, effects := {}) -> Dictionary:
		var price := super.quote(state, cells, use_logistics, effects)
		if not indexed:
			return price
		var rates: Dictionary = registry.get_version(state["economy"]["active_version"])["capture"]
		var held: int = state["holdings"].size()
		var base := 0
		var supplies := 0
		var gold := 0
		# Positive integer ceiling. Quote each next cell without floating-point arithmetic.
		for offset in cells:
			var numerator := 40 + held + offset - CORE
			base += (int(rates["power"]) * numerator + 39) / 40
			supplies += (int(rates["provisions"]) * numerator + 39) / 40
			gold += (int(rates["gold"]) * numerator + 39) / 40
		price["base"] = base
		price["power"] = base - price["standing_discount"] - price["logistics_discount"]
		price["provisions"] = supplies
		price["gold"] = gold
		return price

	func credit(state: Dictionary, command: Dictionary, kind: String, detail: String, amounts: Dictionary) -> void:
		_transact(state, command, kind, detail, amounts)


class ExperimentalTerritory extends TerritoryCampaign:
	func retreat_plan(state: Dictionary, quantity: int) -> Array[String]:
		var order: Array[String] = []
		for event: Dictionary in state["history"]:
			if event["kind"] == "captured":
				for id: String in event["cells"]:
					order.append(id)
			elif event["kind"] == "retreated":
				for id: String in event["cells"]:
					order.erase(id)
		return reverse_connected(state, order, quantity)

	func reverse_connected(state: Dictionary, order: Array[String], quantity: int) -> Array[String]:
		var selected: Array[String] = []
		var owned := holdings_set(state)
		for step in quantity:
			var candidate := ""
			for i in range(order.size() - 1, -1, -1):
				var id := order[i]
				if id in world.start_ids or not owned.has(id):
					continue
				owned.erase(id)
				if connected(owned):
					candidate = id
					break
				owned[id] = true
			if candidate.is_empty():
				break
			selected.append(candidate)
		return selected

	# Strict holding cap in the experiment. Stock wall protection is discussed separately.
	func _retreat_quote(_state: Dictionary, quantity: int, _defense: int) -> Vector2i:
		return Vector2i(quantity, 0)


var world: WorldDefinition
var rules: TerritoryCampaign
var book := ExperimentalEconomy.new()
var ruleset: Dictionary
var state: Dictionary
var weekly := true
var last_week := 0
var limit := CORE
var quota := 0
var next_flex_day := 1
var history: Array[Dictionary] = []
var first_full := 0
var lost := 0
var reacquired := 0


func _init(map: WorldDefinition, mode: String) -> void:
	world = map
	weekly = mode != "D"
	if weekly:
		rules = ExperimentalTerritory.new()
	else:
		rules = TerritoryCampaign.new()
	book.indexed = mode == "v1-indexed"
	rules.economy = book
	rules.configure(world)
	state = rules.upgrade_economy(rules.found("weekly-audit", EconomyFixtures.date_for(1), 20, false))
	rules.construction.activate(state)
	rules.activate_balance(state, TerritoryCampaign.BALANCE_VERSION, true)
	ruleset = book.registry.get_version(TerritoryCampaign.BALANCE_VERSION)
	if not weekly:
		limit = CELL_LIMIT


func settle(week: int, input: Dictionary) -> bool:
	if week != last_week + 1:
		return false
	last_week = week
	quota = 0
	var entry := {"week": week, "period_id": "audit-week-%03d" % week, "status": input["status"],
		"start": state["holdings"].size(), "loss": [], "earned": EconomyRules.zero(), "purchased": 0,
		"granted_quota": 0, "supplied": 0, "cardio": false}
	if input["status"] == "active":
		var ledger_start: int = state["economy"]["ledger"].size()
		if weekly:
			limit = clampi(limit + int(input["limit_delta"]), CORE, CELL_LIMIT)
			while state["holdings"].size() > limit:
				var result := _operate("retreat", {"quantity": mini(state["holdings"].size() - limit, TerritoryCampaign.MAX_BATCH)})
				if not result["ok"]:
					return false
				entry["loss"].append_array(result["cells"])
				lost += result["cells"].size()
		_credit_week(input)
		for index in range(ledger_start, state["economy"]["ledger"].size()):
			var row: Dictionary = state["economy"]["ledger"][index]
			for resource: String in EconomyRules.RESOURCES:
				entry["earned"][resource] += int(row["delta"][resource])
		quota = int(input["quota"]) if weekly else CELL_LIMIT
		entry["granted_quota"] = quota
		entry["supplied"] = maxi(0, mini(quota, limit - int(state["holdings"].size())))
		entry["cardio"] = input["cardio"]
	entry["limit"] = limit
	history.append(entry)
	if history.size() > HISTORY_SIZE:
		history.pop_front()
	return true


func _credit_week(input: Dictionary) -> void:
	var command := _command("weekly-credit")
	book.credit(state, command, "synthetic_week", "Synthetic fixture", input["income"])
	if input["cardio"]:
		book.credit(state, command, "cardio", "Positive weekly bonus", ruleset["cardio_weekly"])
	book.credit(state, command, "passive", "Treasury", ruleset["passive_weekly"])
	var effects := rules.construction.effects(state)
	var payouts := {}
	for key in ["gold", "provisions", "logistics"]:
		payouts[key] = effects.get(key, 0)
	book.credit(state, command, "building_weekly", "Buildings after losses", payouts)
	for city: Dictionary in world.cities:
		if city["cell_id"] in state["holdings"]:
			book.credit(state, command, "fortress_weekly", city["id"], ruleset["fortresses"][city["id"]]["weekly"])


func buy(quantity: int) -> int:
	if quota <= 0 or quantity <= 0:
		return 0
	var room: int = limit - state["holdings"].size()
	for batch in range(mini(quantity, mini(quota, room)), 0, -1):
		var offer := rules.capture_plan(state, batch, true)
		if not offer["ok"]:
			continue
		var ever: Dictionary = {}
		for id: String in state["ever_owned"]:
			ever[id] = true
		var result := _operate("capture", {"quantity": batch, "cells": offer["cells"], "revision": offer["revision"], "use_logistics": true})
		if not result["ok"]:
			return 0
		var count: int = result["cells"].size()
		reacquired += result["cells"].filter(func(id: String) -> bool: return ever.has(id)).size()
		quota -= count
		history.back()["purchased"] += count
		if state["holdings"].size() == CELL_LIMIT and first_full == 0:
			first_full = last_week
		return count
	return 0


func build(city: String, kind: String) -> bool:
	var plan := rules.construction.quote(state, city, kind, ruleset)
	return plan["ok"] and _operate("construction", {"city": city, "building": kind,
		"target_level": plan["level"] + 1, "revision": plan["revision"]})["ok"]


func claim_flex(day: int) -> bool:
	if day < next_flex_day:
		return false
	next_flex_day = day + 10
	return true


func _operate(kind: String, fields: Dictionary) -> Dictionary:
	var command := _command(kind)
	command.merge(fields)
	return rules.apply_to_snapshot(state, command)


func _command(kind: String) -> Dictionary:
	return {"id": "audit-%03d-%05d-%s" % [last_week, state["operation_ids"].size(), kind],
		"kind": kind, "at": EconomyFixtures.date_for(maxi(1, last_week * 7)), "reason": "Stage 06.1 audit fixture"}
