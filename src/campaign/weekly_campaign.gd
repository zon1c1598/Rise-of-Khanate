class_name WeeklyCampaign
extends RefCounted
## Opt-in synthetic weekly rules. Returns isolated candidates for durable or in-memory sessions.

const VERSION := 1
const RESERVED_ID := "__weekly_"
const REPORT_SIZE := 12

class WeeklyEconomy extends EconomyEngine:
	func post(state: Dictionary, command: Dictionary, kind: String, amounts: Dictionary) -> void:
		_transact(state, command, kind, "Weekly settlement", amounts)


class WeeklyTerritory extends TerritoryCampaign:
	func retreat_plan(state: Dictionary, quantity: int) -> Array[String]:
		var order: Array[String] = []
		for event: Dictionary in state["history"]:
			match event["kind"]:
				"captured":
					order.append_array(event["cells"])
				"retreated":
					for id in event["cells"]:
						order.erase(id)
		var owned := holdings_set(state)
		var result: Array[String] = []
		for step in quantity:
			var found := false
			for index in range(order.size() - 1, -1, -1):
				var id := order[index]
				if not owned.has(id) or id in world.start_ids:
					continue
				owned.erase(id)
				if connected(owned):
					result.append(id)
					found = true
					break
				owned[id] = true
			if not found:
				break
		return result

	func _retreat_quote(_state: Dictionary, quantity: int, _defense: int) -> Vector2i:
		# Authored weekly loss rates have no wall multiplier.
		return Vector2i(quantity, 0)


var _territory := WeeklyTerritory.new()
var _book := WeeklyEconomy.new()
var _map: WorldDefinition
var _policy: Dictionary


func _init(world: WorldDefinition) -> void:
	_map = world
	_territory.economy = _book
	_territory.configure(world)
	_policy = _book.registry.get_version(TerritoryCampaign.BALANCE_VERSION)


func open(campaign: Dictionary, monday: String) -> Dictionary:
	var base := TerritoryCampaign.new()
	base.configure(_map)
	var anchor := monday + "T00:00:00Z"
	if not TerritoryCampaign.valid_date(anchor) or campaign.get("format_version") != 4 or not base.validate(campaign):
		return {}
	var unix := Time.get_unix_time_from_datetime_string(anchor)
	if Time.get_datetime_dict_from_unix_time(unix)["weekday"] != 1:
		return {}
	var day: int = unix / WeeklyModel.DAY_SECONDS
	return {"weekly_version":VERSION, "campaign":campaign.duplicate(true), "first_day":day,
		"last_week":0, "limits":{"hold":WeeklyModel.CORE, "remaining":0},
		"evaluated":[], "reports":[], "freeze":{"year":0,"used":0,"consecutive":0},
		"flex":{"last_day":-1,"next_day":day}, "original_game_day":campaign["economy"]["day"]}


func purchase_quote(snapshot: Dictionary, quantity: int, logistics := false) -> Dictionary:
	if snapshot["reports"].is_empty() or snapshot["reports"].back()["status"] != "active":
		return _error("week_required")
	if quantity < 1 or quantity > TerritoryCampaign.MAX_BATCH:
		return _error("quantity")
	var state: Dictionary = snapshot["campaign"]
	var limits: Dictionary = snapshot["limits"]
	var room: int = mini(limits["remaining"], limits["hold"] - state["holdings"].size())
	if quantity > room:
		return {"ok":false, "code":"weekly_limit", "available":maxi(0, room)}
	var offer := _territory.capture_plan(state, quantity, logistics)
	offer["week"] = snapshot["last_week"]
	return offer


## The caller publishes only a successful returned snapshot. Rejects leave the source immutable.
func apply(snapshot: Dictionary, action: Dictionary) -> Dictionary:
	if snapshot.get("weekly_version") != VERSION or not action.get("kind") is String:
		return _error("schema")
	var id: Variant = action.get("id")
	if not TerritoryCampaign.valid_id(id) or id.begins_with(RESERVED_ID):
		return _error("id")
	if id == snapshot["campaign"]["campaign_id"] or snapshot["campaign"]["operation_ids"].has(id):
		return _error("duplicate")
	var candidate := snapshot.duplicate(true)
	var status := ""
	if action["kind"] == "week_close":
		status = _close(candidate, action)
	else:
		status = _operation(candidate, action)
	if not status.is_empty():
		return _error(status)
	return {"ok":true, "snapshot":candidate}


func _close(candidate: Dictionary, action: Dictionary) -> String:
	var ordinal: int = candidate["last_week"] + 1
	if not action.get("synthetic") is bool or not action["synthetic"]:
		return "synthetic_only"
	if action.get("week") != ordinal:
		return "week_order"
	var starts: int = candidate["first_day"] + (ordinal - 1) * 7
	if action.get("monday") != WeeklyModel.date(starts):
		return "calendar"
	var status: Variant = action.get("status")
	if status not in ["active", "frozen"]:
		return "pending"
	var state: Dictionary = candidate["campaign"]
	var report := _report(state, ordinal, starts, status)
	var command := _command(action["id"], "week_close", report["ends_on"])
	candidate["limits"]["remaining"] = 0
	candidate["last_week"] = ordinal
	state["economy"]["day"] = candidate["original_game_day"] + ordinal * 7
	var freeze: Dictionary = candidate["freeze"]
	var year := int(report["starts_on"].left(4))
	if freeze["year"] != year:
		freeze["year"] = year
		freeze["used"] = 0
	if status == "frozen":
		if freeze["used"] >= 6 or freeze["consecutive"] >= 2:
			return "freeze_limit"
		freeze["used"] += 1
		freeze["consecutive"] += 1
		report["R"] = WeeklyModel.mean(candidate["evaluated"])
	else:
		freeze["consecutive"] = 0
		var days: Variant = action.get("days")
		if not days is Array or not action.get("cardio") is bool:
			return "assessment"
		var score := WeeklyModel.evaluate(days, action.get("training_score"), action.get("validated_sets"),
			starts, candidate["flex"]["next_day"], action.get("nutrition_threshold_exceeded"))
		if score.is_empty():
			return "assessment"
		score["cardio"] = action["cardio"]
		report["assessment"] = score
		candidate["flex"]["next_day"] = score["next_flex_day"]
		if score["last_flex_day"] >= 0:
			candidate["flex"]["last_day"] = score["last_flex_day"]
		var result := _settle(candidate, command, report, score)
		if not result.is_empty():
			return result
	command.merge({"weekly_version":VERSION, "week":ordinal, "monday":report["starts_on"],
		"status":status, "assessment":report["assessment"].duplicate(true)})
	_record(state, command)
	report["K"] = candidate["limits"]["hold"]
	report["quota_remaining"] = candidate["limits"]["remaining"]
	report["next_flex_on"] = WeeklyModel.date(candidate["flex"]["next_day"])
	candidate["reports"].append(report)
	if candidate["reports"].size() > REPORT_SIZE:
		candidate["reports"].pop_front()
	_finish(candidate, report)
	return ""


func _settle(candidate: Dictionary, command: Dictionary, report: Dictionary, score: Dictionary) -> String:
	var state: Dictionary = candidate["campaign"]
	var evaluated: Array = candidate["evaluated"]
	evaluated.append(score["Q"])
	if evaluated.size() > WeeklyModel.WINDOW:
		evaluated.pop_front()
	report["R"] = WeeklyModel.mean(evaluated)
	var holding_limit := WeeklyModel.rated_limit(report["R"])
	candidate["limits"]["hold"] = holding_limit
	var confirmed: bool = score["T"] > 0.0 or bool(score["cardio"])
	for day: Dictionary in score["nutrition_days"]:
		if day["score"] != null and day["score"] > 0.0:
			confirmed = true
			_credit_scaled(state, command, "weekly_nutrition", _policy["nutrition_daily"], day["score"])
	if score["T"] > 0.0:
		_credit_scaled(state, command, "weekly_strength", _policy["strength_weekly"], score["T"])
	if score["cardio"]:
		_book.post(state, command, "weekly_cardio", _policy["cardio_weekly"])
	var losses := {}
	var retention := WeeklyModel.retained(score["D"])
	for resource in ["gold", "provisions", "power"]:
		var held: int = state["resources"][resource]
		losses[resource] = WeeklyModel.whole_units(held * retention) - held
	_book.post(state, command, "weekly_damage", losses)
	var harmful := WeeklyModel.damage_losses(state["holdings"].size(), score["D"])
	if not _lose(state, harmful, "damage", report):
		return "connected_loss"
	var excess := WeeklyModel.over_limit_losses(state["holdings"].size(), holding_limit)
	if not _lose(state, excess, "excess", report):
		return "connected_loss"
	report["losses_by_cause"] = {"damage":harmful, "excess":excess}
	_pay_holdings(state, command, confirmed)
	report["quota_granted"] = WeeklyModel.quota(score["N"], score["T"], score["bad"])
	candidate["limits"]["remaining"] = report["quota_granted"]
	return ""


func _lose(state: Dictionary, count: int, cause: String, report: Dictionary) -> bool:
	var offset := 0
	while offset < count:
		var quantity := mini(TerritoryCampaign.MAX_BATCH, count - offset)
		var child := _command("%s%d_%s_%d" % [RESERVED_ID, report["week"], cause, offset], "retreat", report["ends_on"])
		child["quantity"] = quantity
		var result := _territory.apply_to_snapshot(state, child)
		if not result["ok"] or result["cells"].size() != quantity:
			return false
		report["lost_cells"].append_array(result["cells"])
		report["lost_fortresses"].append_array(_fortresses(result["cells"]))
		offset += quantity
	return true


func _operation(candidate: Dictionary, action: Dictionary) -> String:
	var reports: Array = candidate["reports"]
	if reports.is_empty() or reports.back()["status"] != "active" or action.get("week") != candidate["last_week"]:
		return "week_required"
	var state: Dictionary = candidate["campaign"]
	var report: Dictionary = reports.back()
	var command := _command(action["id"], action["kind"], report["ends_on"])
	match action["kind"]:
		"capture":
			var amount: Variant = action.get("quantity")
			var logistics: Variant = action.get("use_logistics", false)
			if not TerritoryCampaign.bounded_integer(amount, 1, TerritoryCampaign.MAX_BATCH) or not logistics is bool:
				return "quantity"
			var offer := purchase_quote(candidate, int(amount), logistics)
			if not offer["ok"]:
				return offer.get("code", "capture_quote")
			if action.get("revision") != offer["revision"] or action.get("cells") != offer["cells"]:
				return "stale"
			command.merge({"quantity":amount, "use_logistics":logistics, "revision":offer["revision"], "cells":offer["cells"]})
		"construction":
			for key in ["city", "building", "target_level", "revision"]:
				command[key] = action.get(key)
		"convoy":
			pass
		_:
			return "operation"
	var prior: Array = state["fortress_records"].keys() if action["kind"] == "capture" else []
	var result := _territory.apply_to_snapshot(state, command)
	if not result["ok"]:
		return result.get("code", "operation")
	if action["kind"] == "capture":
		var count: int = result["cells"].size()
		candidate["limits"]["remaining"] -= count
		report["quota_remaining"] = candidate["limits"]["remaining"]
		report["acquired_cells"].append_array(result["cells"])
		for id: String in _fortresses(result["cells"]):
			if id in prior:
				report["returned_fortresses"].append(id)
	_finish(candidate, report)
	return ""


func _credit_scaled(state: Dictionary, command: Dictionary, kind: String, vector: Dictionary, multiplier: float) -> void:
	var credit := {}
	for resource: String in EconomyRules.RESOURCES:
		credit[resource] = WeeklyModel.whole_units(int(vector[resource]) * multiplier)
	_book.post(state, command, kind, credit)


func _pay_holdings(state: Dictionary, command: Dictionary, confirmed: bool) -> void:
	_book.post(state, command, "weekly_passive", _policy["passive_weekly"])
	var effects := _territory.construction.effects(state)
	var income := {}
	for resource in ["gold", "provisions", "logistics"]:
		income[resource] = effects[resource]
	_book.post(state, command, "weekly_buildings", income)
	if confirmed:
		for id: String in _fortresses(state["holdings"]):
			_book.post(state, command, "weekly_fortress:" + id, _policy["fortresses"][id]["weekly"])


func _fortresses(cells: Array) -> Array[String]:
	var ids: Array[String] = []
	for city: Dictionary in _map.cities:
		if city["cell_id"] in cells:
			ids.append(city["id"])
	return ids


func _report(state: Dictionary, ordinal: int, starts: int, status: String) -> Dictionary:
	return {"week":ordinal, "starts_on":WeeklyModel.date(starts), "ends_on":WeeklyModel.date(starts + 6),
		"status":status, "start":_position(state), "assessment":{}, "losses_by_cause":{"damage":0,"excess":0},
		"lost_cells":[], "acquired_cells":[], "lost_fortresses":[], "returned_fortresses":[],
		"quota_granted":0, "ledger_start":state["economy"]["ledger"].size()}


func _finish(candidate: Dictionary, report: Dictionary) -> void:
	var state: Dictionary = candidate["campaign"]
	var ledger: Array = state["economy"]["ledger"]
	var earned := EconomyRules.zero()
	var spent := EconomyRules.zero()
	var overflow := EconomyRules.zero()
	for index in range(report["ledger_start"], ledger.size()):
		var row: Dictionary = ledger[index]
		for resource: String in EconomyRules.RESOURCES:
			var amount: int = row["delta"][resource]
			earned[resource] += maxi(amount, 0)
			spent[resource] += maxi(-amount, 0)
			overflow[resource] += int(row.get("overflow", {}).get(resource, 0))
	report["earned"] = earned
	report["spent"] = spent
	report["overflow"] = overflow
	report["end"] = _position(state)
	report["acquired_count"] = report["acquired_cells"].size()
	report["lost_count"] = report["lost_cells"].size()
	report["available_for_capture"] = maxi(0, mini(report["quota_remaining"], report["K"] - report["end"]["territories"]))
	report["net_territories"] = report["end"]["territories"] - report["start"]["territories"]


func _position(state: Dictionary) -> Dictionary:
	return {"territories":state["holdings"].size(), "fortresses":_fortresses(state["holdings"]),
		"resources":state["resources"].duplicate()}


static func _record(state: Dictionary, command: Dictionary) -> void:
	state["operation_ids"][command["id"]] = state["operation_ids"].size() + 1
	state["economy"]["commands"].append(command)


static func _command(id: String, kind: String, day: String) -> Dictionary:
	return {"id":id, "kind":kind, "at":day + "T23:59:59Z", "reason":"Synthetic weekly rules"}


static func _error(code: String) -> Dictionary:
	return {"ok":false, "code":code}
