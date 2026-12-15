extends SceneTree
## Real Godot v6 checkpoints. Only selected operations are exported to avoid an O(history²) fixture.

const MARKS := [1, 2, 6, 12, 13, 14, 15, 25, 26, 27, 51, 52, 53, 103, 104, 155, 156, 157, 260, 520]
const CONSTRUCTION := ["farm", "market", "barracks", "walls", "stable", "palace"]


func _initialize() -> void:
	var path := OS.get_cmdline_user_args()[0]
	var file := FileAccess.open(path, FileAccess.WRITE)
	var world := WorldDefinition.new()
	assert(world.load_map())
	var session := CampaignSession.new(world, false, "user://inline-reference/active.json", true, true, true, true)
	var initial := session.prepare_linked_world("00000000-0000-4000-8000-000000008710", "2025-01-06")
	assert(initial["ok"])
	var current := WeeklyArchive.snapshot(initial["state"], initial["weekly"])
	var weekly: Dictionary = initial["weekly"]
	var first: int = current["first_day"]
	for week in range(1, 521):
		var starts := first+(week-1)*7
		var period := week % 26
		var kind := "frozen" if period in [13,14] else "rated"
		var score := -10000 if period == 25 else (0 if period == 0 else 9000)
		var days: Array[Dictionary] = []
		for index in range(7):
			var mark := {"date":WeeklyModel.date(starts+index),"mode":"ordinary","s_bp":score}
			if index == 2 and week % 9 == 1 and kind == "rated":
				mark["mode"] = "flex_neutral"
				mark.erase("s_bp")
			days.append(mark)
		var id := "00000000-0000-4000-8001-%012d" % week
		var event := {"event_id":id,"week_start":WeeklyModel.date(starts),"status":kind}
		if kind == "rated":
			event["rating"] = {"days":days,"t_bp":score,"valid_sets":WeeklyModel.GROUP_PLAN,
				"cardio_credited":week % 2 == 0,"nutrition_threshold_exceeded":week % 13 == 6}
		var action := SyncWire.weekly_command(event,week)
		var result: Dictionary = _step(session,current,weekly,action,{"kind":"week_close"},event,file,week in MARKS)
		current = result["snapshot"]
		weekly = result["weekly"]
		if kind != "rated":
			continue
		for part in range(4):
			var offer := session.weekly_engine.purchase_quote(current,5,true)
			if not offer["ok"]:
				break
			action = {"id":"capture-%d-%d" % [week,part],"kind":"capture","week":week,"quantity":5,
				"revision":offer["revision"], "cells":offer["cells"],"use_logistics":true}
			result = _step(session,current,weekly,action,{"kind":"capture","quantity":5,"use_logistics":true},null,file,week in MARKS and part == 0)
			current = result["snapshot"]
			weekly = result["weekly"]
		if week < 130:
			var capital := "kz_pvl_aksu" if week == 7 else TerritoryCampaign.CAPITAL
			var policy := session.rules.economy.registry.get_version(TerritoryCampaign.BALANCE_VERSION)
			var type: String = CONSTRUCTION[(week-1)%CONSTRUCTION.size()]
			var quote := session.rules.construction.quote(current["campaign"],capital,type,policy)
			if quote["ok"]:
				action = {"id":"build-%d" % week,"kind":"construction","week":week,"city":capital,
					"building":type,"target_level":quote["level"]+1,"revision":quote["revision"]}
				result = _step(session,current,weekly,action,{"kind":"construction","city_id":capital,
					"building":type,"target_level":action["target_level"]},null,file,true)
				current = result["snapshot"]
				weekly = result["weekly"]
	file.close()
	quit()


func _step(session: CampaignSession, current: Dictionary, archive: Dictionary, action: Dictionary,
		intent: Dictionary, event: Variant, file: FileAccess, export_case: bool) -> Dictionary:
	var result := session.weekly_engine.apply(current,action)
	assert(result["ok"], str(result))
	var next: Dictionary = result["snapshot"]
	var updated := WeeklyArchive.append(archive,next,action)
	if export_case:
		var timestamp := "2027-01-04T00:00:00Z"
		var old := SaveDocument.create(current["campaign"],{},SaveDocument.empty_external(),timestamp,archive["actions"].size()+1,archive)
		var value := SaveDocument.create(next["campaign"],{},SaveDocument.empty_external(),timestamp,updated["actions"].size()+1,updated)
		file.store_line(JSON.stringify({"previous":old,"candidate":value,
			"proposal":{"kind":action["kind"],"operation_id":action["id"],"intent":intent},"event":event},"",true,true))
	return {"snapshot":next,"weekly":updated}
