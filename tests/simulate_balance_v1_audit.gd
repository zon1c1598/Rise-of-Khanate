extends SceneTree
## Run with --path . --script tests/simulate_balance_v1_audit.gd -- <report.json>.

const Trial := preload("res://tests/balance_v1_fixture.gd")
const HORIZONS := [4, 12, 26, 52, 104, 156]
const PROFILES := ["sustained", "equilibrium", "stalled", "reversal", "decline"]
const MODES := ["D", "v1-fixed", "v1-indexed"]

var world := WorldDefinition.new()
var checks := 0
var failures := 0


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	if not world.load_map():
		quit(1)
		return
	check(world.cells.size() == 160 and world.cities.size() == 11 and world.start_ids.size() == 5, "real Pavlodar map")
	var results := {}
	for profile: String in PROFILES:
		results[profile] = {}
		for mode: String in MODES:
			results[profile][mode] = simulate(profile, mode)
	var prices := audit_prices()
	var buildings := audit_buildings()
	audit_loss()
	audit_rollback()
	for mode: String in ["v1-fixed", "v1-indexed"]:
		check(results["sustained"][mode]["first_full"] in range(1, 157), "%s sustained campaign completes" % mode)
		check(results["equilibrium"][mode]["low_after12"] < results["equilibrium"][mode]["high_after12"]
			and results["equilibrium"][mode]["high_after12"] <= 45, "%s dynamic equilibrium" % mode)
		check(results["stalled"][mode]["first_full"] == 0 and results["stalled"][mode]["low_after12"] == 23
			and results["stalled"][mode]["high_after12"] == 23, "%s with full warehouses can stay stalled" % mode)
		check(results["reversal"][mode]["lost"] > 0 and results["reversal"][mode]["reacquired"] == results["reversal"][mode]["lost"]
			and results["reversal"][mode]["first_full"] > 18, "%s returns land after neutral pause" % mode)
		check(results["decline"][mode]["first_full"] == 0 and results["decline"][mode]["checkpoints"]["156"]["holdings"] == 5,
			"%s persistent decline reaches but never breaks core" % mode)
	var args := OS.get_cmdline_user_args()
	if not args.is_empty():
		var file := FileAccess.open(args[0], FileAccess.WRITE)
		if file == null or not file.store_string(JSON.stringify({
			"weeks": HORIZONS, "simulations": results, "prices": prices, "construction": buildings,
			"checks": checks, "failed": failures}, "\t") + "\n"):
			quit(1)
			return
	print("Stage 06.1 | %d/%d checks passed" % [checks - failures, checks])
	quit(0 if failures == 0 else 1)


func input_for(profile: String, week: int) -> Dictionary:
	match profile:
		"sustained":
			return active(14, 14, 630, true, 165, 270)
		"equilibrium":
			return active(5 if week <= 8 else (-4 if week % 2 == 1 else 4), 8, 225, week % 2 == 0)
		"stalled":
			return active(6 if week <= 3 else 0, 6, 128)
		"reversal":
			if week <= 8:
				return active(10, 10, 510)
			if week <= 12:
				return active(-12, 0, 70)
			if week <= 18:
				return {"status": "rest" if week < 16 else "recovery"}
			return active(11 if week <= 26 else 5, 10, 535, week % 2 == 1, 165, 240)
		"decline":
			if week <= 8:
				return active(8, 8, 300)
			return active(-10, 0, 65)
	return {}


func active(delta: int, quota: int, power: int, cardio := false, gold := 95, provisions := 145) -> Dictionary:
	return {"status":"active", "limit_delta":delta, "quota":quota, "cardio":cardio,
		"income":{"gold":gold, "provisions":provisions, "power":power, "logistics":16}}


func simulate(profile: String, mode: String) -> Dictionary:
	var run := Trial.new(world, mode)
	var checkpoints := {}
	var before_pause := {}
	var low := 160
	var high := 0
	var compliant := true
	var duplicate_safe := true
	var neutral_safe := true
	for week in range(1, 157):
		var fixture := input_for(profile, week)
		var accepted := run.settle(week, fixture)
		if not accepted:
			compliant = false
			break
		compliant = compliant and invariants(run)
		while run.buy(TerritoryCampaign.MAX_BATCH) > 0:
			pass
		var current := snapshot(run)
		if week >= 12:
			low = mini(low, current["holdings"])
			high = maxi(high, current["holdings"])
		if week in HORIZONS:
			checkpoints[str(week)] = current
		if week in [1, 12, 26, 156]:
			var old_state: Dictionary = run.state.duplicate(true)
			var old_history: Array = run.history.duplicate(true)
			var old_quota: int = run.quota
			duplicate_safe = (duplicate_safe and not run.settle(week, active(-155, 0, 850))
				and run.state == old_state and run.history == old_history and run.quota == old_quota
				and snapshot(run) == current)
		if week == 12:
			before_pause = current
		if profile == "reversal" and week in range(13, 19):
			neutral_safe = neutral_safe and current == before_pause
		compliant = compliant and invariants(run)
	check(compliant, "%s %s all weekly limits and connected core" % [profile, mode])
	check(duplicate_safe, "%s %s exact duplicate check" % [profile, mode])
	if profile == "reversal":
		check(neutral_safe, "%s 6 neutral weeks keep the complete snapshot" % mode)
	check(run.history.size() == 12 and run.history.front()["week"] == 145
		and run.history.back()["week"] == 156 and not run.settle(1, active(1, 1, 110)),
		"%s %s last 12 weeks and reject evicted week" % [profile, mode])
	return {"first_full": run.first_full, "lost": run.lost, "reacquired": run.reacquired,
		"low_after12": low, "high_after12": high, "checkpoints": checkpoints, "last_12":run.history}


func snapshot(run: Trial) -> Dictionary:
	var controlled := 0
	for city: Dictionary in world.cities:
		controlled += int(city["cell_id"] in run.state["holdings"])
	return {"holdings":run.state["holdings"].size(), "limit":run.limit, "fortresses":controlled,
		"resources":run.state["resources"].duplicate(), "lost":run.lost, "reacquired":run.reacquired}


func invariants(run: Trial) -> bool:
	if not run.rules.connected_to_core(run.state) or run.state["holdings"].size() > run.limit or run.limit > 160:
		return false
	var caps := run.book.caps(run.state)
	for resource: String in EconomyRules.RESOURCES:
		if run.state["resources"][resource] < 0 or run.state["resources"][resource] > caps[resource]:
			return false
	return true


func audit_prices() -> Array[Dictionary]:
	var fixed := Trial.new(world, "v1-fixed")
	var indexed := Trial.new(world, "v1-indexed")
	var answer: Array[Dictionary] = []
	var stages := Trial.new(world, "v1-fixed")
	for held in [5, 6, 20, 44, 45, 46, 80, 120, 155, 159]:
		for attempt in 20:
			if stages.state["holdings"].size() == held:
				break
			var week: int = stages.last_week + 1
			stages.settle(week, active(160, held - stages.state["holdings"].size(), 800, true, 850, 800))
			while stages.buy(5) > 0:
				pass
		if stages.state["holdings"].size() != held:
			check(false, "cost fixture could not reach %d holdings" % held)
			return answer
		var start: Dictionary = stages.state
		var lot := mini(5, 160 - held)
		var zero := {"discount":0, "discount_cap":6}
		var cap := {"discount":6, "discount_cap":6}
		var row := {"owned":held, "lot":lot, "d_one":fixed.book.quote(start, 1, false, zero),
			"indexed_one":indexed.book.quote(start, 1, false, zero),
			"indexed_lot":indexed.book.quote(start, lot, false, zero)}
		var discounted: Dictionary = indexed.book.quote(start, lot, true, cap)
		check(discounted["logistics"] == 0 and discounted["power"] == row["indexed_lot"]["base"] - lot * 6,
			"holding %d: fixed monetary discount ceiling and no wasted logistics" % held)
		var partial := start.duplicate()
		partial["resources"] = {"logistics":1}
		var one_discount: Dictionary = indexed.book.quote(partial, lot, true, {"discount":3,"discount_cap":6})
		check(one_discount["logistics"] == 1 and one_discount["logistics_discount"] == 2,
			"holding %d: only available logistics" % held)
		answer.append(row)
	check(answer[0]["indexed_one"]["base"] == 24 and answer[1]["indexed_one"]["base"] == 25
		and answer[4]["indexed_one"]["base"] == 48 and answer[9]["indexed_one"]["base"] == 117, "indexed tariff uses integer ceiling")
	check(answer[0]["indexed_lot"]["base"] == 128 and answer[0]["indexed_lot"]["gold"] == 14
		and answer[0]["indexed_lot"]["provisions"] == 39, "group price sums sequential rates")
	var at_cap := Trial.new(world, "v1-fixed")
	check(at_cap.buy(1) == 0 and not at_cap.settle(2, active(8, 4, 150))
		and at_cap.last_week == 0, "no capture before calculation and no gap")
	at_cap.settle(1, active(30, 1, 500))
	check(at_cap.buy(5) == 1 and at_cap.buy(1) == 0, "quota exhausted rather than carried")
	var cardio := Trial.new(world, "v1-fixed")
	var without := Trial.new(world, "v1-fixed")
	cardio.settle(1, active(4, 2, 50, true))
	without.settle(1, active(4, 2, 50, false))
	check(cardio.limit == without.limit and cardio.quota == without.quota and cardio.lost == without.lost
		and cardio.state["resources"]["power"] - without.state["resources"]["power"] == 35, "cardio positive credit only")
	check(cardio.claim_flex(1) and not cardio.claim_flex(10) and cardio.claim_flex(11)
		and cardio.claim_flex(40) and not cardio.claim_flex(41) and cardio.next_flex_day == 50, "flex day cooldown and no banking")
	return answer


func audit_buildings() -> Dictionary:
	var run := Trial.new(world, "v1-fixed")
	var results := {}
	var city := TerritoryCampaign.CAPITAL
	for kind: String in ["palace", "farm", "barracks", "market", "walls", "stable"]:
		var rows := []
		for level in range(1, 6):
			run.book.credit(run.state, run._command("stock"), "audit_stock", kind, run.book.caps(run.state))
			var quote := run.rules.construction.quote(run.state, city, kind, run.ruleset)
			var success := run.build(city, kind)
			check(success and run.rules.construction.level(run.state, city, kind) == level and invariants(run),
				"%s level %d uses stock catalogue and warehouse checks" % [kind, level])
			rows.append({"gold":quote["gold"], "provisions":quote["provisions"], "effect":quote["next_effect"],
				"caps_after_build":run.book.caps(run.state)})
		results[kind] = rows
	var effects := run.rules.construction.effects(run.state)
	check(effects["discount"] == 5 and effects["convoy_bonus"] == 5 and effects["logistics"] == 22
		and effects["gold"] == 56 and effects["provisions"] == 85 and effects["defense"] == 55,
		"live effects of all five levels match catalogue and convoy cap")
	var planned := run.rules.capture_plan(run.state, 1, true)
	check(planned["price"]["power"] == 18 and planned["price"]["logistics"] == 1
		and planned["price"]["provisions"] == 7 and planned["price"]["gold"] == 2,
		"maximum barracks and logistics discount cannot stack beyond six")
	return results


func audit_loss() -> void:
	var run := Trial.new(world, "v1-fixed")
	run.settle(1, active(45, 36, 850, true, 800, 800))
	while run.buy(5) > 0:
		pass
	check(run.rules.construction.owns(run.state, "kz_pvl_atameken") and run.rules.construction.owns(run.state, "kz_pvl_aksu"),
		"acquired actual Atameken and Aksu")
	check(run.build("kz_pvl_atameken", "farm") and run.rules.construction.effects(run.state)["provisions"] == 16
		and run.rules.construction.effects(run.state)["discount"] == 1, "built farm and got Aksu specialty")
	var ledger: Array = run.state["economy"]["ledger"]
	var first_rewards := ledger.filter(func(row: Dictionary) -> bool: return row["kind"] == "fortress_first").size()
	var from_history: Array = []
	for event: Dictionary in run.state["history"]:
		if event["kind"] == "captured":
			from_history.append_array(event["cells"])
	from_history.reverse()
	run.settle(2, active(-150, 0, 1))
	check(run.history.back()["loss"] == from_history and run.state["holdings"].size() == 5, "exact reverse of acquisition when no bridges block it")
	check(run.rules.construction.level(run.state, "kz_pvl_atameken", "farm") == 1
		and run.rules.construction.effects(run.state)["provisions"] == 0 and run.rules.construction.effects(run.state)["discount"] == 0,
		"lost buildings retain levels and effects stop")
	check(run.history.back()["earned"]["provisions"] == 159, "loss week excludes the lost fortresses and farm from income")
	run.settle(3, active(45, 36, 850, true, 800, 800))
	while run.buy(5) > 0:
		pass
	check(run.rules.construction.owns(run.state, "kz_pvl_atameken") and run.rules.construction.effects(run.state)["provisions"] == 16
		and run.rules.construction.effects(run.state)["discount"] == 1, "recapture restores farm and actual Aksu effect")
	check(ledger.filter(func(row: Dictionary) -> bool: return row["kind"] == "fortress_first").size() == first_rewards,
		"no first reward on reacquisition")
	run.settle(4, active(0, 0, 1))
	check(run.history.back()["earned"]["provisions"] > 159 + 16,
		"reactivated actual fortresses and farm pay on a later settlement")
	audit_bridge(run)


func audit_bridge(run: Trial) -> void:
	var core := {}
	for id: String in world.start_ids:
		core[id] = true
	for id: String in run.rules.frontier(core):
		var owned := core.duplicate()
		owned[id] = true
		for neighbor: String in run.rules.frontier(owned):
			if neighbor in run.rules.frontier(core):
				continue
			owned[neighbor] = true
			var artificial := {"holdings":owned.keys()}
			var sequence: Array[String] = [neighbor, id]
			check(run.rules.reverse_connected(artificial, sequence, 1) == [neighbor], "real bridge skipped for reverse-order loss")
			return
	check(false, "articulation fixture exists on the Pavlodar graph")


func audit_rollback() -> void:
	var path := "user://audit_06_1_" + CampaignSession.new_id() + "/active.json"
	var game := CampaignSession.new(world, false, path)
	check(game.begin()["ok"], "temporary D storage fixture")
	var command := EconomyFixtures.event(1, "ideal")
	var receipt := {"id":"audit:weekly:0001", "kind":"reward", "received_at":EconomyFixtures.date_for(7)}
	check(game.execute(command, receipt)["ok"] and game.external["receipts"].has(receipt["id"]), "current slot retains receipt")
	var slot := game.store.inspect()
	var latest: Dictionary = slot["primary"]
	var backup: Dictionary = slot["backup"]
	check(game.restore_backup(backup["path"], backup["token"], true, latest["token"])["ok"]
		and not game.external["receipts"].has(receipt["id"]), "old backup legitimately lacks later receipt")
	check(game.store.primary()["generation"] > latest["generation"] and game.execute(command, receipt)["ok"],
		"new local generation after restore does not protect a former week")


func check(valid: bool, name: String) -> void:
	checks += 1
	if not valid:
		failures += 1
		push_error(name)
