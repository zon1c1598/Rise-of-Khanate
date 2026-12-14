extends SceneTree
## Deterministic audit driver. Progress comes from WeeklyCampaign and the production v6 store.

const START := "2027-01-04"
const HORIZONS := [4, 12, 26, 52, 104, 156]
const PROFILES := ["growth", "limited", "stalled", "regular_losses", "decline", "recovery"]
const BUILDINGS := ["palace", "farm", "barracks", "market", "walls", "stable"]
const ACTIVE := "active"
const CAPITAL := TerritoryCampaign.CAPITAL
const RESOURCES := EconomyRules.RESOURCES
const BOOK_FIELDS := ["earned", "passive", "building", "capture", "damage", "other", "overflow"]
const SLOT := "user://stage065-proof/active.json"

var world := WorldDefinition.new()
var rules := TerritoryCampaign.new()
var engine: WeeklyCampaign
var policy: Dictionary
var checks := 0
var failures := 0


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	if not world.load_map():
		quit(1)
		return
	rules.configure(world)
	engine = WeeklyCampaign.new(world)
	policy = rules.economy.registry.get_version(TerritoryCampaign.BALANCE_VERSION)
	var args := OS.get_cmdline_user_args()
	if args.size() != 2 or args[0] not in ["run", "reload"]:
		push_error("usage: audit_weekly_balance.gd -- run|reload <output-directory>")
		quit(1)
		return
	var output: String = args[1]
	if args[0] == "reload":
		_reload_process(output)
	else:
		_suite(output)
	print("Stage 06.5 | %d/%d checks passed" % [checks - failures, checks])
	quit(0 if failures == 0 else 1)


func _suite(output: String) -> void:
	var report := {"horizons": HORIZONS, "profiles": {}, "buildings": {}, "points": {},
		"formula_edges": _formula_edges(), "construction_catalog": rules.construction.balanced_catalog,
		"economy": {"capture": policy["capture"], "caps": policy["caps"],
			"nutrition_daily": policy["nutrition_daily"], "strength_weekly": policy["strength_weekly"],
			"cardio_weekly": policy["cardio_weekly"], "passive_weekly": policy["passive_weekly"],
			"building_provisions": policy["building_provisions"]}}
	var series := PackedStringArray(["profile,week,cells,K,fortresses,captured,lost,reclaimed,quota,quota_remaining,N,T,Q,D,R,gold,provisions,power,logistics"])
	var anchor: Dictionary
	for name: String in PROFILES:
		var trial := _simulate(name, 156)
		for row: String in trial["series"]:
			series.append(row)
		report["profiles"][name] = trial["summary"]
		if name == "recovery":
			anchor = trial["run"]
	_check(report["profiles"]["growth"]["first_full"] > 0, "sustained positive input can complete the actual province")
	_check(report["profiles"]["limited"]["final"]["cells"] == 93 and report["profiles"]["limited"]["first_full"] == 0,
		"R=0.68 holds exactly 93 territories after three years")
	_check(report["profiles"]["stalled"]["final"]["cells"] == 5 and report["profiles"]["stalled"]["captured"] == 0
		and report["profiles"]["stalled"]["final"]["resources"]["power"] == report["profiles"]["stalled"]["final"]["caps"]["power"],
		"full military stock cannot replace weekly permission")
	_check(report["profiles"]["regular_losses"]["lost"] > 0 and report["profiles"]["regular_losses"]["reclaimed"] > 0
		and report["profiles"]["regular_losses"]["first_full"] == 0, "periodic harm has repeated reversible losses")
	_check(report["profiles"]["decline"]["minimum_after_12"] == 5 and report["profiles"]["decline"]["final"]["cells"] == 5,
		"prolonged decline stops at the protected connected core")
	_check(report["profiles"]["recovery"]["minimum_after_12"] == 5 and report["profiles"]["recovery"]["final"]["cells"] == 160
		and report["profiles"]["recovery"]["reclaimed"] > 0, "sustained recovery can reclaim all cells")
	_check(report["profiles"]["growth"]["lost"] == 0 and report["profiles"]["limited"]["lost"] == 0,
		"no unsolicited losses in stable runs")

	for building: String in ["none"] + BUILDINGS:
		var arm := _simulate("growth", 52, building)
		report["buildings"][building] = arm["summary"]
		if building != "none":
			_check(arm["summary"]["target_level"] == 5, "reached all five levels for " + building)
	report["points"] = _points()
	report["walls"] = _wall_trial()
	report["persistence"] = _persistence(anchor, output)
	report["checks"] = checks
	report["failures"] = failures
	_write(output.path_join("summary.json"), JSON.stringify(report, "\t", true, true) + "\n")
	_write(output.path_join("weekly.csv"), "\n".join(series) + "\n")


func _new_run(label: String) -> Dictionary:
	var base := rules.upgrade_economy(rules.found("audit65-" + label, START + "T00:00:00Z", 20, false))
	rules.construction.activate(base)
	rules.activate_balance(base, TerritoryCampaign.BALANCE_VERSION, true)
	var journal := WeeklyArchive.open(engine, base, START)
	_check(not journal.is_empty(), "valid balance D checkpoint " + label)
	return {"snapshot": WeeklyArchive.snapshot(base, journal), "weekly": journal}


func _apply(run: Dictionary, command: Dictionary) -> void:
	var result := engine.apply(run["snapshot"], command)
	if not result["ok"]:
		_check(false, "%s %s: %s" % [command["id"], command["kind"], result])
		return
	run["snapshot"] = result["snapshot"]
	run["weekly"] = WeeklyArchive.append(run["weekly"], run["snapshot"], command)


func _command(week: int, scores: Array, t: float, cardio := false) -> Dictionary:
	var days: Array = []
	for s in scores:
		days.append({"score": s, "calories": 2100, "protein_g": 120, "flex": false})
	var day := int(Time.get_unix_time_from_datetime_string(START + "T00:00:00Z")) / 86400 + (week - 1) * 7
	return {"kind": "week_close", "id": "close-%03d" % week, "week": week, "synthetic": true,
		"monday": WeeklyModel.date(day), "status": ACTIVE, "days": days, "training_score": t,
		"validated_sets": WeeklyModel.GROUP_PLAN.duplicate(), "cardio": cardio}


func _uniform(s: float) -> Array:
	var values: Array = []
	values.resize(7)
	values.fill(s)
	return values


func _synthetic(profile: String, week: int) -> Dictionary:
	match profile:
		"limited":
			return _command(week, _uniform(0.8), 0.56)
		"stalled":
			return _command(week, _uniform(0.8), 0.0)
		"regular_losses":
			var values := _uniform(0.85)
			if week % 4 == 0:
				values[0] = -0.5
			return _command(week, values, 0.60)
		"decline", "recovery":
			if week > 12 and (profile == "decline" or week <= 30):
				return _command(week, _uniform(-1.0), -1.0)
	return _command(week, _uniform(1.0), 1.0, week % 2 == 0)


func _simulate(profile: String, count: int, building := "none") -> Dictionary:
	var run := _new_run(profile + "-" + building)
	var sums := _book()
	var sums_losses := {"damage": 0, "excess": 0}
	var milestones := {}
	var capture_count := 0
	var lost_count := 0
	var returned := 0
	var fortress_lost := 0
	var fortress_returned := 0
	var first_full := 0
	var min_after := 160
	var series := PackedStringArray()
	var independent_q: Array[float] = []
	var purchase := {"base_power": 0, "power_spent": 0, "standing_savings": 0, "logistics_savings": 0}
	var building_log: Array = []
	var build_income := EconomyRules.zero()
	for week in range(1, count + 1):
		var command := _synthetic(profile, week)
		_apply(run, command)
		if profile == "recovery" and week == 6:
			_check(_build(run, "farm", building_log, "kz_pvl_atameken"), "real farm built in Atameken before the sustained decline")
		var movement := _advance_actions(run, building, building_log, purchase)
		returned += movement
		var state: Dictionary = run["snapshot"]["campaign"]
		var final: Dictionary = run["weekly"]["archive"].back()
		var row := _point(state, final)
		_verify_week(state, final, command, independent_q)
		_add_book(sums, final)
		for kind: String in sums_losses:
			sums_losses[kind] += final["losses_by_cause"][kind]
		for ledger: Dictionary in state["economy"]["ledger"].slice(final["ledger_start"]):
			if ledger["kind"] == "weekly_buildings":
				for key: String in RESOURCES:
					build_income[key] += ledger["delta"][key]
		capture_count += row["captured"]
		lost_count += row["lost"]
		fortress_lost += final["lost_fortresses"].size()
		fortress_returned += final["returned_fortresses"].size()
		if row["cells"] == 160 and first_full == 0:
			first_full = week
		if week > 12:
			min_after = mini(min_after, row["cells"])
		if week in HORIZONS:
			milestones[str(week)] = row
		series.append(_csv_row(profile, row, movement))
	var final_state: Dictionary = run["snapshot"]["campaign"]
	return {"run": run, "series": series, "summary": {"milestones": milestones,
		"final": _point(final_state, run["weekly"]["archive"].back()), "first_full": first_full,
		"captured": capture_count, "lost": lost_count, "reclaimed": returned, "losses_by_cause": sums_losses,
		"fortress_losses": fortress_lost, "fortress_returns": fortress_returned, "minimum_after_12": min_after,
		"totals": sums, "purchase": purchase, "building_income": build_income, "building_operations": building_log,
		"target_level": rules.construction.level(final_state, CAPITAL, building)}}


func _advance_actions(run: Dictionary, building: String, built: Array, purchase: Dictionary) -> int:
	if building != "none":
		var state: Dictionary = run["snapshot"]["campaign"]
		var level := rules.construction.level(state, CAPITAL, building)
		if level < 5:
			var target := building
			if building != "palace" and level > 0 and rules.construction.level(state, CAPITAL, "palace") < level + 1:
				target = "palace"
			_build(run, target, built)
	return _buy(run, 160, purchase)


func _build(run: Dictionary, type: String, journal: Array, city := CAPITAL) -> bool:
	var state: Dictionary = run["snapshot"]["campaign"]
	var offer := rules.construction.quote(state, city, type, policy)
	if not offer["ok"]:
		return false
	var week: int = run["snapshot"]["last_week"]
	_apply(run, {"kind": "construction", "id": "build-%s-%d" % [type, offer["level"] + 1],
		"week": week, "city": city, "building": type, "target_level": offer["level"] + 1, "revision": offer["revision"]})
	journal.append({"week": week, "city": city, "kind": type, "level": offer["level"] + 1,
		"gold": offer["gold"], "provisions": offer["provisions"], "effect": offer["next_effect"]})
	return true


func _buy(run: Dictionary, target: int, tally := {}) -> int:
	var returned := 0
	for batch in 4:
		var snapshot: Dictionary = run["snapshot"]
		var state: Dictionary = snapshot["campaign"]
		var size: int = state["holdings"].size()
		var quantity := mini(5, target - size)
		while quantity > 0:
			var offer := engine.purchase_quote(snapshot, quantity, true)
			if offer["ok"]:
				var price: Dictionary = offer["price"]
				var actual: int = offer["cells"].size()
				_check(price["base"] == 24 * actual and price["provisions"] == 7 * actual and price["gold"] == 2 * actual
					and price["power"] == price["base"] - price["standing_discount"] - price["logistics_discount"]
					and price["power"] >= (24 - price["limit"]) * actual, "fixed capture base and bounded discounts")
				if not tally.is_empty():
					tally["base_power"] += price["base"]
					tally["power_spent"] += price["power"]
					tally["standing_savings"] += price["standing_discount"]
					tally["logistics_savings"] += price["logistics_discount"]
				_apply(run, {"kind": "capture", "id": "take-%03d-%d" % [snapshot["last_week"], batch],
					"week": snapshot["last_week"], "quantity": quantity, "cells": offer["cells"],
					"revision": offer["revision"], "use_logistics": true})
				for event: Dictionary in run["snapshot"]["campaign"]["history"].slice(state["history"].size()):
					if event["kind"] == "reclaimed":
						returned += event["cells"].size()
				break
			quantity -= 1
		if quantity <= 0:
			break
	return returned


func _verify_week(state: Dictionary, report: Dictionary, action: Dictionary, window: Array[float]) -> void:
	var values: Array = action["days"].map(func(day: Dictionary): return float(day["score"]))
	var n := float(values.reduce(func(acc, value): return acc + value, 0.0)) / 7.0
	var t: float = action["training_score"]
	var q := (n + t) / 2.0
	var d := maxf(-t, 0)
	for value: float in values:
		d += maxf(-value, 0)
	window.append(q)
	if window.size() > 12:
		window.pop_front()
	var r := float(window.reduce(func(acc, value): return acc + value, 0.0)) / float(window.size())
	var k := int(floor(5.0 + 155.0 * pow(clampf(r / 0.90, 0.0, 1.0), 2.0) + 1e-9))
	var bad: bool = values.min() < 0
	var quota := 0 if bad else int(floor(maxf(0.0, minf(n, t)) * 20 + 1e-9))
	var score: Dictionary = report["assessment"]
	_check(is_equal_approx(score["N"], n) and is_equal_approx(score["Q"], q) and is_equal_approx(score["D"], d)
		and is_equal_approx(report["R"], r) and report["K"] == k and report["quota_granted"] == quota,
		"independent N/Q/D/R/K and weekly quota")
	var start_count: int = report["start"]["territories"]
	var direct := mini(floori(0.12 * d * (start_count - 5) + 0.5 + 1e-9), floori(float(start_count - 5) * 0.5))
	var excess := ceili(float(maxi(0, start_count - direct - k)) * 0.5)
	_check(report["losses_by_cause"] == {"damage": direct, "excess": excess} and report["lost_count"] == direct + excess
		and report["end"]["territories"] == start_count - direct - excess + report["acquired_count"]
		and report["quota_remaining"] == quota - report["acquired_count"]
		and (report["acquired_count"] == 0 or report["end"]["territories"] <= k),
		"ordered losses and purchase bounds")
	var held: Dictionary = report["start"]["resources"].duplicate()
	var book := _book()
	var damage_seen := EconomyRules.zero()
	for ledger: Dictionary in state["economy"]["ledger"].slice(report["ledger_start"]):
		var id: String = ledger["kind"]
		if id == "weekly_damage":
			for key: String in RESOURCES:
				damage_seen[key] = -ledger["delta"][key]
		if id in ["weekly_nutrition", "weekly_strength", "weekly_cardio"]:
			for key: String in RESOURCES:
				held[key] += ledger["delta"][key]
		if id in ["weekly_nutrition", "weekly_strength", "weekly_cardio"]:
			for key: String in RESOURCES:
				book["earned"][key] += ledger["delta"][key] + ledger["overflow"].get(key, 0)
	var caps := rules.economy.caps(state)
	var good := rules.connected_to_core(state)
	for key: String in RESOURCES:
		var expected_credit := 0
		for value: float in values:
			expected_credit += floori(maxf(0.0, value) * policy["nutrition_daily"][key] + 1e-9)
		expected_credit += floori(maxf(0.0, t) * policy["strength_weekly"][key] + 1e-9)
		if action["cardio"]:
			expected_credit += policy["cardio_weekly"][key]
		var expected_loss := 0 if key == "logistics" else int(held[key]) - floori(float(held[key]) * maxf(0.5, 1.0 - 0.10 * d) + 1e-9)
		var row: Dictionary = report["resource_rows"][key]
		good = good and expected_credit == book["earned"][key] and expected_loss == damage_seen[key]
		good = good and row["start"] + row["earned"] + row["passive"] - row["building"] - row["capture"] - row["damage"] - row["other"] == row["end"]
		good = good and row["end"] >= 0 and row["end"] <= caps[key]
	_check(good, "credit vectors, retention, full resource reconciliation, caps and connected core")
	var current_forts: Array[String] = []
	for city: Dictionary in world.cities:
		if city["cell_id"] in state["holdings"]:
			current_forts.append(city["id"])
	var actual: Array = report["end"]["fortresses"].duplicate()
	actual.sort()
	current_forts.sort()
	_check(actual == current_forts and state["holdings"].size() >= 5
		and state["fortress_records"].values().all(func(record): return record["reward_keys"].size() <= 1),
		"real fortresses, protected five cells and one-time reward records")


func _formula_edges() -> Dictionary:
	_check(WeeklyModel.rated_limit(-0.5) == 5 and WeeklyModel.rated_limit(0.60) == 73
		and WeeklyModel.rated_limit(0.68) == 93 and WeeklyModel.rated_limit(0.90) == 160, "K thresholds")
	_check(WeeklyModel.damage_losses(30, 0.5) == 2 and WeeklyModel.damage_losses(160, 8.0) == 77
		and WeeklyModel.over_limit_losses(40, 37) == 2 and WeeklyModel.retained(12.0) == 0.5, "loss rounding and caps")
	var normal := _command(1, _uniform(1.0), 1.0)
	normal["days"][0]["calories"] = 3570
	var days: Array = normal["days"]
	var exact := WeeklyModel.evaluate(days, 1.0, WeeklyModel.GROUP_PLAN, 20, 20)
	days[0]["calories"] += 1
	var excess := WeeklyModel.evaluate(days, 1.0, WeeklyModel.GROUP_PLAN, 20, 20)
	_check(not exact["bad"] and excess["bad"] and excess["D"] == 0, "calorie threshold veto without fictitious harm")
	var only_training := WeeklyModel.evaluate(_command(1, _uniform(1.0), -0.25)["days"], -0.25, WeeklyModel.GROUP_PLAN, 20, 20)
	_check(not only_training["bad"] and only_training["D"] == 0.25
		and WeeklyModel.quota(only_training["N"], only_training["T"], false) == 0, "negative T alone retains independent veto math")
	var flex: Array = _command(1, _uniform(1.0), 1.0)["days"]
	flex[1] = {"calories": 5000, "protein_g": 120, "flex": true, "score": -0.5}
	var frozen_flex := WeeklyModel.evaluate(flex, 1.0, WeeklyModel.GROUP_PLAN, 20, 20)
	flex[1]["calories"] = 5001
	var over_flex := WeeklyModel.evaluate(flex, 1.0, WeeklyModel.GROUP_PLAN, 20, 20)
	_check(frozen_flex["evaluated_days"] == 6 and frozen_flex["weekly_calories"] == 14700
		and frozen_flex["D"] == 0 and over_flex["evaluated_days"] == 7 and over_flex["D"] == 0.5
		and frozen_flex["next_flex_day"] == 31, "flex threshold and non-stacking ten day rule")
	return {"threshold": 16170, "exclusive_bad_at": 16171, "flex_neutral_through": 5000,
		"negative_T_only": {"D": only_training["D"], "bad": only_training["bad"]}}


func _points() -> Dictionary:
	var run := _new_run("point-ab")
	for week in range(1, 13):
		_apply(run, _command(week, _uniform(0.6), 0.6))
		_buy(run, 40)
	var a: Dictionary = run["snapshot"]["campaign"]
	var point_a := _point(a, run["weekly"]["archive"].back())
	_check(point_a["cells"] == 40 and point_a["K"] == 73 and is_equal_approx(point_a["R"], 0.6),
		"point A constructed on real connected cells with twelve explicit scores")
	var b_adverse := run.duplicate()
	var scores := _uniform(0.9)
	scores[0] = -0.5
	_apply(b_adverse, _command(13, scores, -0.5))
	_buy(b_adverse, 160)
	var b_positive := run.duplicate()
	_apply(b_positive, _command(13, _uniform(1.0), 1.0))
	_buy(b_positive, 160)
	var b1: Dictionary = b_adverse["weekly"]["archive"].back()
	var b2: Dictionary = b_positive["weekly"]["archive"].back()
	_check(b1["start"]["territories"] == 40 and b1["lost_count"] == 4 and b1["quota_granted"] == 0
		and b2["start"]["territories"] == 40 and b2["acquired_count"] == 20 and b2["lost_count"] == 0,
		"paired B branches share the actual point A and demonstrate adverse and positive outcomes")
	return {"A": point_a, "A_report": run["weekly"]["archive"].back(), "A_holdings": a["holdings"],
		"B_adverse": b1, "B_positive": b2,
		"B_adverse_purchases": b_adverse["snapshot"]["campaign"]["economy"]["ledger"].slice(b1["ledger_start"]),
		"B_positive_purchases": b_positive["snapshot"]["campaign"]["economy"]["ledger"].slice(b2["ledger_start"])}


func _wall_trial() -> Dictionary:
	var arms := {}
	for building: String in ["none", "walls"]:
		var run := _new_run("defense-" + building)
		var purchases: Array = []
		var week := 0
		while week < 52:
			week += 1
			_apply(run, _command(week, _uniform(0.8), 0.8))
			if building == "walls":
				var state: Dictionary = run["snapshot"]["campaign"]
				var current := rules.construction.level(state, CAPITAL, building)
				if current < 5:
					var castle := rules.construction.level(state, CAPITAL, "palace")
					_build(run, "palace" if current > 0 and castle < current + 1 else building, purchases)
			_buy(run, 40)
		var state: Dictionary = run["snapshot"]["campaign"]
		var effects := rules.construction.effects(state)
		var d_cells := rules.retreat_plan(state, 5)
		_apply(run, _command(week + 1, _uniform(-1.0), -1.0))
		var report: Dictionary = run["weekly"]["archive"].back()
		arms[building] = {"holdings_before": report["start"]["territories"], "wall_level": rules.construction.level(state, CAPITAL, "walls"),
			"defense": effects["defense"], "D_retreat_cells": d_cells.size(), "weekly_loss": report["lost_cells"],
			"losses_by_cause": report["losses_by_cause"], "builds": purchases}
	_check(arms["none"]["holdings_before"] == 40 and arms["walls"]["holdings_before"] == 40
		and arms["walls"]["wall_level"] == 5 and arms["walls"]["defense"] > 0
		and arms["walls"]["weekly_loss"] == arms["none"]["weekly_loss"]
		and arms["walls"]["D_retreat_cells"] < arms["none"]["D_retreat_cells"],
		"wall V protects under D but has zero effect on the same weekly territorial loss")
	return arms


func _persistence(run: Dictionary, output: String) -> Dictionary:
	var state: Dictionary = run["snapshot"]["campaign"]
	var journal: Dictionary = run["weekly"]
	var game := CampaignSession.new(world, false, SLOT, true, true, true, true)
	game.store.clock = func(): return "2030-01-06T00:00:00Z"
	var existing := game.store.primary()
	var start := Time.get_ticks_usec()
	var written := game.store.save(state, existing["token"], true, {}, {}, false, 0, journal)
	var write_ms := (Time.get_ticks_usec() - start) / 1000.0
	_check(written["ok"], "full three-year journal passes verified v6 save")
	var second := game.store.save(state, written.get("token", ""), false, {}, {}, false, 0, journal)
	_check(second["ok"], "previous generation of the same complete history is backed up")
	var proof := {"cells": state["holdings"].size(), "peak": state["historical_max"], "resources": state["resources"],
		"history_events": state["history"].size(), "ledger_rows": state["economy"]["ledger"].size(),
		"operations": state["operation_ids"].size(), "recorded_actions": journal["actions"].size(),
		"archive_weeks": journal["archive"].size(), "rolling_reports": journal["snapshot"]["reports"].size(),
		"K": journal["snapshot"]["limits"]["hold"]}
	var content := FileAccess.get_file_as_bytes(SLOT)
	proof["v6_bytes"] = content.size()
	var times := []
	for iteration in 3:
		var restarted := CampaignSession.new(world, false, SLOT, true, true, true, true)
		start = Time.get_ticks_usec()
		var loaded := restarted.resume()
		times.append((Time.get_ticks_usec() - start) / 1000.0)
		_check(loaded["ok"] and WeeklyArchive.same_record(state, restarted.state)
			and WeeklyArchive.same_record(journal, restarted.weekly), "v6 restores exact complete campaign and reports")
	var backup := game.store.backups().front() as Dictionary
	_write(SLOT, "{truncated")
	var recovering := CampaignSession.new(world, false, SLOT, true, true, true, true)
	_check(not recovering.resume()["ok"] and recovering.store.inspect()["backup"]["ok"], "broken three-year primary offers verified recovery")
	start = Time.get_ticks_usec()
	var restored := recovering.restore_backup(backup["path"], backup["token"], true, recovering.store.primary()["token"])
	var recovery_ms := (Time.get_ticks_usec() - start) / 1000.0
	_check(restored["ok"] and WeeklyArchive.same_record(journal, recovering.weekly)
		and WeeklyArchive.same_record(state, recovering.state), "full three-year archive survives recovery, without a partial commit")
	var chronicle = load("res://src/ui/chronicle/weekly_demo.gd").new(recovering)
	_check(chronicle.archive.size() == 156 and chronicle.archive.front()["week"] == 1
		and chronicle.archive.back()["week"] == 156 and chronicle.returned_total > 0,
		"actual chronicle model reads all 156 archived weeks after recovery")
	var duplicate := recovering.execute(journal["actions"].front())
	_check(duplicate.get("code") == "duplicate", "operation IDs still suppress duplicates after recovery")
	var timing := {"verified_write_ms": write_ms, "cold_store_resume_ms": times, "restore_ms": recovery_ms}
	_write(output.path_join("timings.json"), JSON.stringify(timing, "\t", true, true) + "\n")
	return proof


func _reload_process(output: String) -> void:
	var proof: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(output.path_join("summary.json")))["persistence"]
	var game := CampaignSession.new(world, false, SLOT, true, true, true, true)
	var start := Time.get_ticks_usec()
	var result := game.resume()
	var elapsed := (Time.get_ticks_usec() - start) / 1000.0
	_check(result["ok"] and WeeklyArchive.same_record(game.state["resources"], proof["resources"])
		and game.state["holdings"].size() == proof["cells"] and game.weekly["archive"].size() == 156
		and game.weekly["snapshot"]["limits"]["hold"] == proof["K"]
		and game.state["operation_ids"].size() == proof["operations"], "separate Godot process restores the proven three-year history")
	_write(output.path_join("reload.json"), JSON.stringify({"separate_process_resume_ms": elapsed}, "\t") + "\n")


func _point(state: Dictionary, report: Dictionary) -> Dictionary:
	var outcome: Dictionary = report["assessment"]
	return {"week": report["week"], "cells": state["holdings"].size(), "K": report["K"], "R": report["R"],
		"N": outcome["N"], "T": outcome["T"], "Q": outcome["Q"], "D": outcome["D"],
		"fortresses": report["end"]["fortresses"], "captured": report["acquired_count"], "lost": report["lost_count"],
		"quota": report["quota_granted"], "quota_remaining": report["quota_remaining"],
		"resources": state["resources"], "caps": rules.economy.caps(state)}


func _csv_row(profile: String, point: Dictionary, reclaimed: int) -> String:
	var values := PackedStringArray([profile, str(point["week"]), str(point["cells"]), str(point["K"]),
		str(point["fortresses"].size()), str(point["captured"]), str(point["lost"]), str(reclaimed),
		str(point["quota"]), str(point["quota_remaining"])])
	for key: String in ["N", "T", "Q", "D", "R"]:
		values.append("%.12f" % point[key])
	for key: String in RESOURCES:
		values.append(str(point["resources"][key]))
	return ",".join(values)


func _book() -> Dictionary:
	var columns := {}
	for field: String in BOOK_FIELDS:
		columns[field] = EconomyRules.zero()
	return columns


func _add_book(book: Dictionary, report: Dictionary) -> void:
	for field: String in BOOK_FIELDS:
		for key: String in RESOURCES:
			book[field][key] += report["resource_rows"][key][field]


func _write(path: String, contents: String) -> void:
	var file := FileAccess.open(path, FileAccess.WRITE)
	_check(file != null and file.store_string(contents), "write audit artifact " + path.get_file())
	if file != null:
		file.close()


func _check(ok: bool, label: String) -> void:
	checks += 1
	if not ok:
		failures += 1
		push_error(label)
