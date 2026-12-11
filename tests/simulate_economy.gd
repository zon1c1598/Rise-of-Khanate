extends SceneTree
## Reproducible balance sweep using the same rules and fixtures as the native sandbox.

const SCENARIOS := [
	["ideal_30", "ideal", 30, true, []],
	["stable_45", "stable", 45, true, []],
	["average_60", "average", 60, true, []],
	["interruptions_90", "interruptions", 90, true, [24, 52, 73]],
	["inactivity_180", "inactive", 180, false, []],
	["illness_and_leave_45", "health_pause", 45, true, []],
	["missing_90", "missing", 90, false, []],
	["recapture_45", "stable", 45, true, [7, 15]],
	["hoard_90", "ideal", 90, false, []],
	["year_365", "stable", 365, true, []],
]

var _world := WorldDefinition.new()
var _invalid := 0


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	if not _world.load_map():
		quit(1)
		return
	var records: Array = []
	for scenario: Array in SCENARIOS:
		var result := _simulate(scenario)
		records.append(result)
		print("SIM ", JSON.stringify(result))
	var args := OS.get_cmdline_user_args()
	if not args.is_empty():
		var file := FileAccess.open(args[0], FileAccess.WRITE)
		if file == null or not file.store_string(JSON.stringify(records, "\t") + "\n"):
			_invalid += 1
	print("Economy simulations | %d scenarios | %d invariant violations" % [records.size(), _invalid])
	quit(0 if _invalid == 0 else 1)


func _simulate(scenario: Array) -> Dictionary:
	var game := CampaignSession.new(_world, true, CampaignStore.PATH, true, false)
	game.begin()
	var start_resources: Dictionary = game.state["resources"].duplicate()
	var milestones := {}
	var castles := {}
	var retreats := []
	var recaptured := 0
	var calendar := []
	var buys := 0
	var spent := 0
	var horizon: int = scenario[2]
	for day in range(1, horizon + 1):
		var profile: String = scenario[1]
		if profile == "inactive":
			continue
		if profile == "health_pause":
			profile = "illness" if day in range(8, 15) else ("leave" if day in range(21, 31) else "stable")
		var event := EconomyFixtures.event(day, profile)
		_invalid += int(not game.execute(event)["ok"])
		if day in scenario[4]:
			var result := game.execute(_command("retreat", day, 1, 3))
			if result["ok"]:
				retreats.append({"day": day, "date": event["at"].left(10), "cells": result["cells"].size()})
			else:
				_invalid += 1
		if scenario[3]:
			# Spend available power from the initial capital and the events just processed.
			var purchase := _affordable_batch(game)
			var index := 2
			while purchase["ok"]:
				var result := game.execute(_command("capture", day, index, purchase["cells"].size()))
				if not result["ok"]:
					_invalid += 1
					break
				index += 1
				buys += result["cells"].size()
				spent += purchase["cost"]
				for row: Dictionary in result["events"]:
					if row["kind"] == "fortress_captured":
						for id: String in row["fortresses"]:
							if not castles.has(id):
								castles[id] = {"day": day, "date": event["at"].left(10)}
					if row["kind"] == "reclaimed":
						recaptured += row["cells"].size()
				for amount: int in [40, 80, 160]:
					if game.state["holdings"].size() >= amount and not milestones.has(str(amount)):
						milestones[str(amount)] = {"day": day, "date": event["at"].left(10)}
				_invalid += int(not game.rules.connected_to_core(game.state))
				purchase = _affordable_batch(game)
		if day % 30 == 0 or day == horizon:
			calendar.append({"day": day, "holdings": game.state["holdings"].size(), "resources": game.state["resources"].duplicate()})
	_invalid += int(not game.rules.validate(game.state, true))
	return {
		"scenario": scenario[0], "profile": scenario[1], "horizon_days": horizon,
		"game_days_processed": game.state["economy"]["day"], "bought": buys, "recaptured": recaptured,
		"spent_power": spent, "holdings": game.state["holdings"].size(), "peak": game.state["historical_max"],
		"fortresses": castles, "milestones": milestones, "retreats": retreats,
		"opening": start_resources, "closing": game.state["resources"], "checkpoints": calendar,
	}


func _affordable_batch(game: CampaignSession) -> Dictionary:
	for count in range(TerritoryCampaign.MAX_BATCH, 0, -1):
		var quote := game.rules.capture_plan(game.state, count, true)
		if quote["ok"]:
			return quote
	return {"ok": false}


func _command(kind: String, day: int, index: int, quantity: int) -> Dictionary:
	return {
		"id": "sim-%d-%d" % [day, index], "kind": kind, "at": EconomyFixtures.date_for(day),
		"reason": "Детерминированная симуляция", "quantity": quantity, "use_logistics": true,
	}
