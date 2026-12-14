extends RefCounted
## Isolated campaign controller. The archive contains closed reports from this run only.

const MONDAY := "2027-01-04"
const RESOURCE_COLUMNS := WeeklyArchive.RESOURCE_COLUMNS
const CASES := ["Развитие и восстановление", "Первый расчёт", "Ожидание данных", "Освоенная область"]

var world: WorldDefinition
var saved_session: CampaignSession
var snapshot: Dictionary
var archive: Array[Dictionary] = []
var engine: WeeklyCampaign
var waiting := false
var returned_total := 0


func _init(session: CampaignSession = null) -> void:
	saved_session = session
	if saved_session != null:
		world = saved_session.rules.world
		engine = saved_session.weekly_engine
		read_saved()
	else:
		world = WorldDefinition.new()
		if world.load_map():
			engine = WeeklyCampaign.new(world)


func read_saved() -> void:
	snapshot = WeeklyArchive.snapshot(saved_session.state, saved_session.weekly)
	archive.assign(saved_session.weekly["archive"])
	returned_total = 0
	var base_history: Array = saved_session.weekly["base"]["history"]
	for event: Dictionary in saved_session.state["history"].slice(base_history.size()):
		if event["kind"] == "reclaimed":
			returned_total += event["cells"].size()



func reset(case_id: int) -> bool:
	if engine == null:
		return false
	waiting = case_id == 2
	returned_total = 0
	archive.clear()
	var base := TerritoryCampaign.new()
	base.configure(world)
	var state := base.upgrade_economy(base.found("chronicle-demo", MONDAY + "T12:00:00Z", 20, false))
	base.construction.activate(state)
	base.activate_balance(state, TerritoryCampaign.BALANCE_VERSION, true)
	snapshot = engine.open(state, MONDAY)
	if snapshot.is_empty():
		return false
	var count := 20 if case_id == 0 else (13 if case_id == 3 else 0)
	for index in count:
		if not close_week(case_id == 3):
			return false
		if index == 1:
			_build_farm(base)
		var budget := 20 if case_id == 3 else 5
		while budget > 0:
			var offer := quote(mini(5, budget))
			if not offer.get("ok", false) or not buy(offer):
				break
			budget -= offer["cells"].size()
	return true


func current() -> Dictionary:
	var number: int = snapshot["last_week"] + 1
	var day: int = snapshot["first_day"] + (number - 1) * 7
	return {"week": number, "starts_on": WeeklyModel.date(day), "ends_on": WeeklyModel.date(day + 6),
		"status": "pending" if waiting else "open"}


func close_week(ideal := false) -> bool:
	if waiting:
		return false
	var period := current()
	var number: int = period["week"]
	# These inputs illustrate real loss, a pause and renewed expansion.
	var adverse := not ideal and number in [6, 13, 17]
	var frozen := not ideal and number in [7, 14, 19]
	var days := []
	for index in 7:
		days.append({"score": -0.5 if adverse and index < 5 else 1.0,
			"calories": 2100, "protein_g": 120, "flex": false})
	return _apply({"kind": "week_close", "id": "chronicle-week-%d" % number, "week": number,
		"monday": period["starts_on"], "synthetic": true, "status": "frozen" if frozen else "active",
		"days": days, "training_score": -0.5 if adverse else 1.0,
		"validated_sets": WeeklyModel.GROUP_PLAN.duplicate(), "cardio": not adverse and number % 2 == 0})


func quote(amount: int) -> Dictionary:
	var offer := engine.purchase_quote(snapshot, amount, true) if saved_session == null else saved_session.weekly_quote(amount, false)
	offer["quantity"] = amount
	return offer


func buy(offer: Dictionary) -> bool:
	if not offer.get("ok", false):
		return false
	return _apply({"kind":"capture", "id": _action_id("capture"), "week":offer["week"],
		"quantity":offer["quantity"], "revision":offer["revision"], "cells":offer["cells"], "use_logistics":true})


func purchase_message(offer: Dictionary) -> String:
	var progress: int = snapshot["campaign"]["holdings"].size()
	if progress == world.cells.size():
		return "Вся область освоена."
	if archive.is_empty():
		return "Завоевание откроется после первого недельного расчёта."
	var last: Dictionary = archive.back()
	if last["status"] == "frozen":
		return "Во время заморозки недельное разрешение закрыто."
	if last.get("assessment", {}).get("bad", false):
		return "Последний расчёт завершился неблагоприятной неделей."
	if last["quota_granted"] == 0:
		return "Итоги последней недели не дали разрешения на завоевание."
	if last["quota_remaining"] <= 0:
		return "Недельное разрешение использовано."
	if progress >= last["K"]:
		return "Достигнут территориальный предел K."
	if offer.get("code") == "weekly_limit":
		return "Для выбранной группы не хватает разрешения. Доступно клеток: %d." % offer["available"]
	if not offer.get("ok", false):
		return offer.get("message", "Для этой группы недостаточно ресурсов или доступных клеток.")
	return "Завоевание доступно по итогам недели %d." % offer["week"]


func _build_farm(base: TerritoryCampaign) -> void:
	var city := TerritoryCampaign.CAPITAL
	var state: Dictionary = snapshot["campaign"]
	var policy := base.economy.registry.get_version(TerritoryCampaign.BALANCE_VERSION)
	var offer := base.construction.quote(state, city, "farm", policy)
	if offer["ok"]:
		_apply({"kind":"construction", "id":_action_id("farm"), "week":snapshot["last_week"],
			"city":city, "building":"farm", "target_level":offer["level"] + 1, "revision":offer["revision"]})


func _action_id(kind: String) -> String:
	return "chronicle-%s-%d" % [kind, snapshot["campaign"]["operation_ids"].size()]


func _apply(action: Dictionary) -> bool:
	var old_event_count: int = snapshot["campaign"]["history"].size()
	var result := engine.apply(snapshot, action)
	if not result["ok"]:
		return false
	snapshot = result["snapshot"]
	var state: Dictionary = snapshot["campaign"]
	for event: Dictionary in state["history"].slice(old_event_count):
		if event["kind"] == "reclaimed":
			returned_total += event["cells"].size()
	WeeklyArchive.record_report(archive, snapshot, action["kind"] == "week_close")
	return true
