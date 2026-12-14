extends SceneTree
## Synthetic compatibility evidence. This is not a production score adapter.

const FIXTURES := "res://docs/sync/v1/fixtures.json"

var checks := 0
var failed := 0


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var fixtures: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(FIXTURES))
	var world := WorldDefinition.new()
	if not world.load_map():
		quit(1)
		return
	var rules := TerritoryCampaign.new()
	rules.configure(world)
	var base := rules.upgrade_economy(rules.found("sync-contract-probe", "2027-01-04T00:00:00Z", 20, false))
	rules.construction.activate(base)
	rules.activate_balance(base, TerritoryCampaign.BALANCE_VERSION, true)
	var engine := WeeklyCampaign.new(world)
	var weekly := WeeklyArchive.open(engine, base, fixtures["rated"]["week_start"])
	var state := WeeklyArchive.snapshot(base, weekly)
	var command := _synthetic(fixtures["rated"], 1)
	state = engine.apply(state, command)["snapshot"]
	weekly = WeeklyArchive.append(weekly, state, command)
	var rated: Dictionary = state["reports"].back()
	_check(is_equal_approx(rated["assessment"]["N"], 0.8) and is_equal_approx(rated["assessment"]["T"], 0.6)
		and rated["assessment"]["cardio"] and rated["K"] == 98 and rated["quota_granted"] == 12,
		"worked example: approved scores, cardio, K and quota")
	var offer := engine.purchase_quote(state, 1, true)
	var take := {"kind":"capture", "id":"sync-probe-capture", "week":1, "quantity":1, "cells":offer["cells"],
		"revision":offer["revision"], "use_logistics":true}
	state = engine.apply(state, take)["snapshot"]
	weekly = WeeklyArchive.append(weekly, state, take)
	_check(weekly["archive"].back()["quota_remaining"] == 11
		and weekly["archive"].back()["acquired_count"] == 1, "capture follows local territory engine and updates the report")
	command = _synthetic(fixtures["frozen"], 2)
	state = engine.apply(state, command)["snapshot"]
	weekly = WeeklyArchive.append(weekly, state, command)
	var neutral: Dictionary = state["reports"].back()
	_check(neutral["status"] == "frozen" and neutral["start"] == neutral["end"] and neutral["R"] == rated["R"]
		and not engine.purchase_quote(state, 1)["ok"], "freeze records no damage or growth, and closes the old allowance")
	var pending := _synthetic(fixtures["pending"], 3)
	_check(engine.apply(state, pending)["code"] == "pending" and state["last_week"] == 2,
		"pending has no campaign effect")
	command = _synthetic(fixtures["rated_after_pending"], 3)
	state = engine.apply(state, command)["snapshot"]
	weekly = WeeklyArchive.append(weekly, state, command)
	var latest: Dictionary = state["reports"].back()
	_check(latest["assessment"]["evaluated_days"] == 6 and latest["assessment"]["D"] == 0
		and latest["next_flex_on"] == "2027-02-03" and latest["quota_granted"] == 12,
		"resolved third week honors the scored days and flex cooldown")
	_check(engine.apply(state, command)["code"] == "duplicate"
		and engine.apply(state, _synthetic(fixtures["correction_after_commit"], 1))["code"] == "week_order",
		"old revisions are not a second week settlement")
	var path := "user://sync82-test-" + CampaignSession.new_id() + "/active.json"
	var store := CampaignStore.new(rules, path, true, engine)
	_check(store.save(state["campaign"], "", false, {}, {}, false, 0, weekly)["ok"], "current v6 accepts the real fixture result")
	var reopened := CampaignSession.new(world, false, path, true, true, true, true)
	_check(reopened.resume()["ok"] and reopened.weekly["archive"].size() == 3
		and reopened.weekly["snapshot"]["limits"]["remaining"] == 12
		and reopened.state["holdings"].size() == 6, "reloaded current v6 preserves archive, allowance and map")
	print("Stage 08.2 Godot probe | %d/%d checks passed" % [checks - failed, checks])
	quit(0 if failed == 0 else 1)


func _synthetic(packet: Dictionary, week: int) -> Dictionary:
	# The local fixture supplies arbitrary known values that agree with these specific flags.
	# A future production adapter must pass policy outputs directly and must not invent calories.
	var action := {"kind":"week_close", "id":packet["event_id"], "week":week, "synthetic":true,
		"monday":packet["week_start"], "status": "active" if packet["status"] == "rated" else packet["status"]}
	if packet["status"] != "rated":
		return action
	var rating: Dictionary = packet["rating"]
	var days: Array = []
	for row: Dictionary in rating["days"]:
		days.append({"calories":2100, "protein_g":120, "score":float(row.get("s_bp", 0)) / 10000.0,
			"flex":row["mode"] == "flex_neutral"})
	action.merge({"days":days, "training_score":float(rating["t_bp"]) / 10000.0,
		"validated_sets":rating["valid_sets"], "cardio":rating["cardio_credited"]})
	return action


func _check(ok: bool, label: String) -> void:
	checks += 1
	if not ok:
		failed += 1
		push_error(label)
