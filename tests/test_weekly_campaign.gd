extends SceneTree

const BASE_DATE := "2027-01-04"
const PROFILES := {"all_positive":[1.0,1.0], "below_full":[0.8,0.56], "regular_negative":[0.85,0.6]}
const HORIZONS := [4,12,26,52,104,156]

var _world := WorldDefinition.new()
var _engine: WeeklyCampaign
var _base := TerritoryCampaign.new()
var _checks := 0
var _failures := 0
var _examples := {}


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	if not _world.load_map():
		quit(1)
		return
	_base.configure(_world)
	_engine = WeeklyCampaign.new(_world)
	check(_world.cells.size() == 160 and _world.cities.size() == 11 and _world.start_ids.size() == 5, "actual map")
	_formulas()
	_actions()
	_flex_and_freeze()
	_losses_and_rollback()
	var chart := _simulate()
	chart["report_examples"] = _examples
	var args := OS.get_cmdline_user_args()
	if not args.is_empty():
		var file := FileAccess.open(args[0], FileAccess.WRITE)
		if file == null or not file.store_string(JSON.stringify(chart, "\t") + "\n"):
			quit(1)
			return
	print("Stage 06.2 | %d/%d checks passed" % [_checks - _failures, _checks])
	quit(0 if _failures == 0 else 1)


func _seed(id := "synthetic-weekly") -> Dictionary:
	var state := _base.upgrade_economy(_base.found(id, BASE_DATE + "T12:00:00Z", 20, false))
	_base.construction.activate(state)
	_base.activate_balance(state, TerritoryCampaign.BALANCE_VERSION, true)
	return state


func _weekly() -> Dictionary:
	return _engine.open(_seed(), BASE_DATE)


func _formulas() -> void:
	check(WeeklyModel.rated_limit(0.60) == 73 and WeeklyModel.rated_limit(0.90) == 160
		and WeeklyModel.rated_limit(-0.1) == 5 and WeeklyModel.rated_limit(0.68) == 93, "limits from owner formula")
	check(WeeklyModel.quota(0.949, 1.0, false) == 18
		and WeeklyModel.quota(1.0, 1.0, true) == 0, "quota is floor and bad week veto")
	check(WeeklyModel.damage_losses(30, 0.5) == 2 and WeeklyModel.damage_losses(160, 8.0) == 77,
		"half-up and half-cap")
	check(WeeklyModel.over_limit_losses(40, 37) == 2 and WeeklyModel.over_limit_losses(39, 40) == 0, "half excess")
	check(WeeklyModel.retained(8.0) == 0.5, "hard resource floor")
	var days := _days(1.0)
	days[0]["calories"] = 3570
	var score := WeeklyModel.evaluate(days, 0.8, WeeklyModel.GROUP_PLAN, 10, 10)
	check(score["weekly_calories"] == 16170 and not score["bad"], "exact calorie threshold is allowed in scored fixture")
	days[0]["calories"] += 1
	score = WeeklyModel.evaluate(days, 0.8, WeeklyModel.GROUP_PLAN, 10, 10)
	check(score["bad"] and score["D"] == 0, "total-only veto does not create damage")
	days[1]["score"] = -0.5
	score = WeeklyModel.evaluate(days, -0.2, WeeklyModel.GROUP_PLAN, 10, 10)
	check(is_equal_approx(score["D"], 0.7) and is_equal_approx(score["N"], 5.5 / 7.0)
		and is_equal_approx(score["Q"], 0.5 * (5.5 / 7.0 - 0.2)), "negative day stays in damage despite positive mean")
	var sets := WeeklyModel.GROUP_PLAN.duplicate()
	sets["back"] += 12
	sets["chest"] = 0
	check(is_equal_approx(WeeklyModel.evaluate(days, 0.8, sets, 10, 10)["volume"], 46.0 / 58.0),
		"group ceiling forbids transferring sets")
	check(_engine.open(_seed(), "2027-01-05").is_empty(), "reject non-Monday epoch")


func _actions() -> void:
	var start := _weekly()
	check(not _engine.purchase_quote(start, 1)["ok"], "cannot purchase before closing")
	var packet := _action(start, 1.0, 1.0)
	packet["synthetic"] = false
	check(_engine.apply(start, packet)["code"] == "synthetic_only", "real inputs cannot reach weekly pipeline")
	packet["synthetic"] = true
	packet["monday"] = "2027-01-05"
	check(_engine.apply(start, packet)["code"] == "calendar", "week attaches to its exact dates")
	packet["monday"] = BASE_DATE
	var pending := packet.duplicate(true)
	pending["status"] = "pending"
	check(_engine.apply(start, pending)["code"] == "pending" and start["last_week"] == 0,
		"unconfirmed week is not classified or closed")
	var snapshot := _accept(start, packet)
	check(start["last_week"] == 0 and start["reports"].is_empty(), "valid settlement creates detached candidate")
	check(_engine.apply(snapshot, packet)["code"] == "duplicate", "same close id rejected")
	packet["id"] = "altered-id"
	check(_engine.apply(snapshot, packet)["code"] == "week_order", "same closed week rejected with a new id")
	var report: Dictionary = snapshot["reports"].back()
	check(report["quota_granted"] == 20 and report["K"] == 160 and report["start"]["territories"] == 5, "perfect week grants twenty")
	check(report["earned"]["gold"] == 7 * 17 + 44 + 8 + 8 and report["earned"]["power"] + report["overflow"]["power"] == 7 * 68 + 217
		and report["overflow"]["power"] == 3,
		"authored daily and weekly vectors plus retained passive rules")
	var with_cardio := _action(start, 1.0, 1.0)
	with_cardio["cardio"] = true
	var cardio := _accept(start, with_cardio)
	check(cardio["reports"].back()["earned"]["logistics"] - report["earned"]["logistics"] == 35
		and not cardio["reports"].back()["assessment"]["bad"] and cardio["limits"] == snapshot["limits"], "cardio affects only positive credits")
	var base := _engine.purchase_quote(snapshot, 1)
	check(base["price"]["base"] == 24 and base["price"]["provisions"] == 7 and base["price"]["gold"] == 2, "constant purchase price")
	var offer := _trade(snapshot, 1, false)
	var copy := snapshot.duplicate(true)
	var stale := offer.duplicate()
	stale["revision"] -= 1
	check(_engine.apply(snapshot, stale)["code"] == "stale" and snapshot == copy, "stale quote has no effect")
	snapshot = _accept(snapshot, offer)
	check(_engine.apply(snapshot, offer)["code"] == "duplicate" and snapshot["limits"]["remaining"] == 19, "capture costs and quota applied once")
	report = snapshot["reports"].back()
	check(report["net_territories"] == 1 and report["acquired_cells"].size() == 1
		and report["spent"]["power"] == 24 and report["spent"]["gold"] == 2, "weekly report tracks all settled actions")
	var convoy := {"kind":"convoy","id":"convoy-first","week":1}
	snapshot = _accept(snapshot, convoy)
	convoy["id"] = "convoy-again"
	check(not _engine.apply(snapshot, convoy)["ok"], "existing weekly convoy limit is retained")
	_examples["active_with_capture_and_convoy"] = snapshot["reports"].back()


func _flex_and_freeze() -> void:
	var snapshot := _weekly()
	var packet := _action(snapshot, 1, 1)
	packet["days"][0] = {"flex":true, "calories":5000, "protein_g":120}
	snapshot = _accept(snapshot, packet)
	var report: Dictionary = snapshot["reports"].back()
	check(report["assessment"]["weekly_calories"] == 14700 and report["assessment"]["evaluated_days"] == 6
		and report["assessment"]["nutrition_days"][0]["score"] == null and report["next_flex_on"] == "2027-01-14", "flex is neutral at boundary")
	packet = _action(snapshot, 1, 1)
	packet["days"][0]["flex"] = true
	check(_engine.apply(snapshot, packet)["code"] == "assessment", "cannot stack flex or shorten cooldown")
	packet["days"][0]["flex"] = false
	packet["days"][3] = {"flex":true, "calories":5001, "protein_g":120, "score":-0.5}
	snapshot = _accept(snapshot, packet)
	report = snapshot["reports"].back()
	check(report["assessment"]["bad"] and report["assessment"]["D"] == 0.5
		and report["assessment"]["evaluated_days"] == 7 and report["quota_granted"] == 0, "over 5000 flex remains an ordinary bad day")
	var holdings: Dictionary = snapshot["reports"].back()["end"]
	var evaluation: Array = snapshot["evaluated"].duplicate()
	snapshot = _accept(snapshot, _freeze(snapshot))
	snapshot = _accept(snapshot, _freeze(snapshot))
	check(snapshot["reports"].back()["end"] == holdings and snapshot["evaluated"] == evaluation
		and snapshot["reports"].back()["quota_remaining"] == 0, "freeze has no income, losses or R changes")
	_examples["frozen"] = snapshot["reports"].back()
	check(_engine.apply(snapshot, _freeze(snapshot))["code"] == "freeze_limit", "two consecutive freezes")
	for i in 2:
		snapshot = _accept(snapshot, _action(snapshot, 1, 1))
		snapshot = _accept(snapshot, _freeze(snapshot))
		snapshot = _accept(snapshot, _freeze(snapshot))
	snapshot = _accept(snapshot, _action(snapshot, 1, 1))
	check(_engine.apply(snapshot, _freeze(snapshot))["code"] == "freeze_limit", "six frozen weeks per calendar year of Monday")


func _losses_and_rollback() -> void:
	var run := _weekly()
	run = _accept(run, _action(run, 1, 1))
	run = _buy_all(run)
	check(run["campaign"]["holdings"].size() == 25 and run["limits"]["remaining"] == 0, "twenty purchased in four real batches")
	var city := "kz_pvl_atameken"
	var build := _base.construction.quote(run["campaign"], city, "farm", _base.economy.registry.get_version(8))
	run = _accept(run, {"kind":"construction","id":"farm-atameken","week":1,"city":city,
		"building":"farm","target_level":1,"revision":build["revision"]})
	var initial_reward_count := _first_rewards(run)
	var action := _action(run, -1, -1)
	var frozen_state := run.duplicate(true)
	var invalid := run.duplicate(true)
	var events: Array = invalid["campaign"]["history"]
	invalid["campaign"]["history"] = events.filter(func(event: Dictionary) -> bool: return event["kind"] != "captured")
	var before_bad := invalid.duplicate(true)
	check(_engine.apply(invalid, action)["code"] == "connected_loss" and invalid == before_bad,
		"failed loss aborts whole transaction even after provisional debits")
	run = _accept(run, action)
	var report: Dictionary = run["reports"].back()
	check(frozen_state["campaign"]["holdings"].size() == 25 and run["campaign"]["holdings"].size() == 10
		and report["losses_by_cause"] == {"damage":10,"excess":5}, "damage precedes half-excess loss")
	check(report["spent"]["logistics"] == 0 and report["spent"]["power"] > 0 and report["net_territories"] == -15,
		"loss report and protected logistics")
	check(report["spent"]["gold"] == ceili(float(report["start"]["resources"]["gold"]) * 0.5)
		and report["spent"]["power"] == ceili(float(report["start"]["resources"]["power"]) * 0.5)
		and report["earned"]["gold"] == 8, "damage floors retained balances, inactive week gives no fortress bonus")
	_examples["active_with_losses"] = report
	run = _accept(run, _action(run, -1, -1))
	run = _accept(run, _action(run, -1, -1))
	run = _accept(run, _action(run, -1, -1))
	check(run["campaign"]["holdings"].size() == 5 and _base.connected_to_core(run["campaign"]),
		"start cells survive continued losses")
	check(_base.construction.level(run["campaign"], city, "farm") == 1
		and _base.construction.effects(run["campaign"])["provisions"] == 0
		and _base.construction.effects(run["campaign"])["discount"] == 0
		and run["reports"].any(func(row: Dictionary) -> bool: return city in row["lost_fortresses"]),
		"lost fortress shown and its buildings are dormant")
	for i in 14:
		run = _buy_all(_accept(run, _action(run, 1, 1)))
	check(_base.construction.owns(run["campaign"], city) and _base.construction.effects(run["campaign"])["provisions"] == 16,
		"recapture returns the existing farm")
	var required: Dictionary = run["campaign"]["fortress_records"][city]
	check(required["reward_keys"].size() == 1 and _first_rewards(run) >= initial_reward_count
		and run["reports"].any(func(row: Dictionary) -> bool: return city in row["returned_fortresses"]),
		"recapture in report without a duplicate first reward")
	check(run["reports"].size() == 12 and run["evaluated"].size() == 12 and run["reports"].front()["week"] == 8,
		"12 calendar reports and ratings retained")


func _simulate() -> Dictionary:
	var chart := {"horizons":HORIZONS, "profiles":{}, "point_A":{}}
	for name: String in PROFILES:
		var settings: Array = PROFILES[name]
		var run := _weekly()
		# Owner scenario 10 specifies zero opening resources, tested on the separate fixture.
		run["campaign"]["resources"] = EconomyRules.zero()
		var first_full := 0
		var checkpoints := {}
		var invariant := true
		var total_losses := 0
		for week in range(1, 157):
			var command := _action(run, settings[0], settings[1])
			if name == "regular_negative" and week % 4 == 0:
				command["days"][0]["score"] = -0.5
			run = _accept(run, command)
			invariant = invariant and _valid(run)
			run = _buy_all(run)
			invariant = invariant and _valid(run)
			var report: Dictionary = run["reports"].back()
			total_losses += report["lost_cells"].size()
			if first_full == 0 and report["end"]["territories"] == 160:
				first_full = week
			if week in HORIZONS:
				checkpoints[str(week)] = {"territories":report["end"]["territories"], "fortresses":report["end"]["fortresses"].size(),
					"resources":report["end"]["resources"], "R":report["R"], "K":report["K"], "total_losses":total_losses}
		check(invariant, "%s resource caps and connected core every week" % name)
		chart["profiles"][name] = {"first_full":first_full,"checkpoints":checkpoints}
	check(chart["profiles"]["all_positive"]["first_full"] > 0 and chart["profiles"]["below_full"]["first_full"] == 0
		and chart["profiles"]["below_full"]["checkpoints"]["156"]["territories"] == 93
		and chart["profiles"]["regular_negative"]["checkpoints"]["156"]["total_losses"] > 0, "synthetic mechanism checks separated from owner scenarios")
	var point := _seed("point-A-geometry")
	var i := 0
	while point["holdings"].size() < 40:
		i += 1
		var packet := EconomyFixtures.event(i, "ideal")
		if not _base.apply_to_snapshot(point, packet)["ok"]:
			break
		while point["holdings"].size() < 40:
			var amount := mini(40 - point["holdings"].size(), 5)
			var offer := _base.capture_plan(point, amount)
			if not offer["ok"]:
				break
			var command := {"kind":"capture","id":"point-capture-%d" % point["operation_ids"].size(),
				"at":BASE_DATE + "T12:00:00Z","reason":"Actual early expansion fixture", "quantity":amount,"cells":offer["cells"]}
			if not _base.apply_to_snapshot(point, command)["ok"]:
				break
		if i == 200:
			break
	check(point["holdings"].size() == 40, "real map point A reference size")
	var actual: Array[String] = []
	for city: Dictionary in _world.cities:
		if city["cell_id"] in point["holdings"]:
			actual.append(city["id"])
	chart["point_A"] = {"territories":point["holdings"].size(), "held_fortresses":actual,"K_at_R_0_60":WeeklyModel.rated_limit(0.60)}
	return chart


func _valid(run: Dictionary) -> bool:
	var state: Dictionary = run["campaign"]
	var cap := _base.economy.caps(state)
	for key: String in EconomyRules.RESOURCES:
		if state["resources"][key] < 0 or state["resources"][key] > cap[key]:
			return false
	return _base.connected_to_core(state) and state["holdings"].size() <= 160


func _first_rewards(run: Dictionary) -> int:
	return run["campaign"]["economy"]["ledger"].filter(func(row: Dictionary) -> bool: return row["kind"] == "fortress_first").size()


func _buy_all(snapshot: Dictionary) -> Dictionary:
	for i in 20:
		var placed := false
		for quantity in range(5, 0, -1):
			var trade := _trade(snapshot, quantity, true)
			if trade.is_empty():
				continue
			snapshot = _accept(snapshot, trade)
			placed = true
			break
		if not placed:
			break
	return snapshot


func _trade(snapshot: Dictionary, quantity: int, logistics: bool) -> Dictionary:
	var offer := _engine.purchase_quote(snapshot, quantity, logistics)
	if not offer["ok"]:
		return {}
	return {"kind":"capture","id":"buy-%d" % snapshot["campaign"]["operation_ids"].size(), "week":offer["week"],
		"quantity":quantity,"use_logistics":logistics,"cells":offer["cells"],"revision":offer["revision"]}


func _days(score: float) -> Array:
	var result := []
	for i in 7:
		result.append({"score":score,"calories":2100,"protein_g":120,"flex":false})
	return result


func _action(snapshot: Dictionary, score: float, training: float) -> Dictionary:
	var ordinal: int = snapshot["last_week"] + 1
	return {"kind":"week_close","id":"close-%d" % ordinal,"week":ordinal,"synthetic":true,"status":"active",
		"monday":WeeklyModel.date(snapshot["first_day"] + (ordinal - 1) * 7),
		"days":_days(score),"training_score":training,"validated_sets":WeeklyModel.GROUP_PLAN.duplicate(),"cardio":false}


func _freeze(snapshot: Dictionary) -> Dictionary:
	var packet := _action(snapshot, 0, 0)
	packet["status"] = "frozen"
	return packet


func _accept(snapshot: Dictionary, action: Dictionary) -> Dictionary:
	var result := _engine.apply(snapshot, action)
	if not result["ok"]:
		check(false, "%s was rejected: %s" % [action.get("kind"), result.get("code")])
		return snapshot
	return result["snapshot"]


func check(valid: bool, message: String) -> void:
	_checks += 1
	if not valid:
		_failures += 1
		push_error(message)
