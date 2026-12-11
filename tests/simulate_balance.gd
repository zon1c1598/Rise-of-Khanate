extends SceneTree

const CAP := TerritoryCampaign.CAPITAL
const SUB := "kz_pvl_atameken"
const HORIZONS := [30, 45, 60, 90, 180, 365, 1095, 1825]
const PROFILES := ["ideal", "good", "ordinary", "unstable"]
# Independent components: food confirmation, partial food, weekly target, cardio, blocked activity.
const INPUTS := {
	"ideal": [98, 0, 100, 100, 0],
	"good": [77, 13, 82, 77, 4],
	"ordinary": [57, 24, 57, 55, 10],
	"unstable": [45, 21, 47, 40, 27],
}
const STRATEGIES := {
	"rush": [], "barracks": ["barracks"], "economy": ["farm","market","stable"],
	"defense": ["walls"], "balanced": ["farm","barracks","market","walls","stable"],
	"hoard": [], "weekly_visits": [], "long_pause": [], "recapture": [],
}

var world := WorldDefinition.new()
var rules := TerritoryCampaign.new()
var violations := 0


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	if not world.load_map():
		quit(1)
		return
	rules.configure(world)
	var args := OS.get_cmdline_user_args()
	var mode := args[0] if not args.is_empty() else "compare"
	var result := {}
	match mode:
		"compare":
			var count := int(args[2]) if args.size() > 2 else 12
			for version in range(5, 9):
				result[str(version)] = sample(version, count)
				print("Compared v", version, " × ", count, " seeds per profile")
		"config-strategies":
			for version in range(5, 9):
				var rows := []
				for profile in ["good", "ordinary"]:
					for strategy in ["rush", "balanced", "economy"]:
						for seed_value in [7081, 7082, 7083]:
							rows.append({"profile":profile,"strategy":strategy,
								"run":simulate(version, profile, strategy, seed_value, 90, false)})
				result[str(version)] = rows
				print("Full variant analysis v", version)
		"monte":
			result = sample(TerritoryCampaign.BALANCE_VERSION, 100)
		"strategies":
			for strategy: String in STRATEGIES:
				result[strategy] = {}
				for profile: String in PROFILES:
					result[strategy][profile] = simulate(TerritoryCampaign.BALANCE_VERSION, profile, strategy, 7081, 1825, false)
				print("Strategies ", strategy)
		"seed":
			var seed_value := int(args[2]) if args.size() > 2 else 7081
			result = simulate(TerritoryCampaign.BALANCE_VERSION, "ordinary", "balanced", seed_value, 365, false)
		_:
			quit(1)
			return
	if args.size() > 1:
		var file := FileAccess.open(args[1], FileAccess.WRITE)
		if file == null or not file.store_string(JSON.stringify(result, "\t") + "\n"):
			violations += 1
	print("Balance run ", mode, " | ", violations, " invariant violations")
	quit(0 if violations == 0 else 1)


func sample(version: int, count: int) -> Dictionary:
	var outputs := {}
	for profile: String in PROFILES:
		var cases := []
		for index in count:
			cases.append(simulate(version, profile, "rush", 7081 + index, 180, true))
		outputs[profile] = cases
	return outputs


func simulate(version: int, profile: String, strategy: String, seed_value: int, horizon: int, compact: bool) -> Dictionary:
	var state := rules.upgrade_economy(rules.found("balance-fixture", EconomyFixtures.date_for(1), 20, true))
	rules.construction.activate(state)
	rules.activate_balance(state, version, true)
	var config := rules.economy.registry.get_version(version)
	var input_rng := RandomNumberGenerator.new()
	var world_rng := RandomNumberGenerator.new()
	input_rng.seed = seed_value
	world_rng.seed = seed_value + 71_907
	var finish := 0
	var loss_count := 0
	var requested_losses := 0
	var reclaimed := 0
	var returned_level := 0
	var serial := 0
	var snapshots := []
	var milestones := {}
	var forts := {}
	for calendar in range(1, horizon + 1):
		if strategy == "long_pause" and calendar in range(22, 181):
			if calendar in HORIZONS:
				snapshots.append(snapshot(state, calendar, loss_count, reclaimed, requested_losses))
			continue
		var next_day: int = state["economy"]["day"] + 1
		var event := input(profile, next_day, calendar, input_rng)
		violations += int(not rules.apply_to_snapshot(state, event)["ok"])

		var retreat := BalanceEvents.retreat_size(calendar, config["retreat"], world_rng)
		if strategy == "recapture" and calendar <= 12:
			retreat = 1 if calendar == 10 else 0
		if retreat > 0 and strategy != "hoard" and state["holdings"].size() > 5:
			requested_losses += retreat
			var result := execute(state, "retreat", calendar, serial, {"quantity": retreat})
			serial += 1
			if result["ok"]:
				loss_count += result["cells"].size()
		var categories: Array = STRATEGIES[strategy]
		if not categories.is_empty():
			var type: String = categories[(calendar - 1) % categories.size()]
			var offer := rules.construction.quote(state, CAP, type, config)
			if offer["code"] == "palace":
				offer = rules.construction.quote(state, CAP, "palace", config)
			if offer["ok"]:
				violations += int(not build(state, offer, calendar, serial)["ok"])
				serial += 1
		if strategy == "recapture" and calendar == 2:
			var offer := rules.construction.quote(state, SUB, "farm", config)
			violations += int(not build(state, offer, calendar, serial)["ok"])
			serial += 1

		var visit := strategy != "hoard" and (strategy != "weekly_visits" or calendar % 7 == 0)
		if strategy == "recapture" and calendar <= 11:
			visit = calendar in [1, 11]
		if visit and state["holdings"].size() < 160:
			var upper := 1 if strategy == "recapture" and calendar <= 11 else 5
			for batch in range(upper, 0, -1):
				var quote := rules.capture_plan(state, batch, true)
				while quote["ok"]:
					var historical: Array = state["ever_owned"].duplicate()
					var result := execute(state, "capture", calendar, serial, {"quantity": batch,"use_logistics": true,"cells":quote["cells"]})
					serial += 1
					if not result["ok"]:
						violations += 1
						break
					for cell: String in result["cells"]:
						reclaimed += int(cell in historical)
					for city: String in quote["fortresses"]:
						if not forts.has(city):
							forts[city] = calendar
					for amount in [40, 80, 160]:
						if state["holdings"].size() >= amount and not milestones.has(str(amount)):
							milestones[str(amount)] = calendar
					if finish == 0 and state["holdings"].size() == 160:
						finish = calendar
					if upper == 1:
						break
					quote = rules.capture_plan(state, batch, true)
		if strategy == "recapture" and calendar == 11:
			returned_level = rules.construction.level(state, SUB, "farm")
			violations += int(returned_level != 1 or not rules.construction.owns(state, SUB))
		if state["holdings"].size() < 5 or state["resources"].values().min() < 0:
			violations += 1
		if compact and finish > 0:
			break
		if calendar in HORIZONS and not compact:
			snapshots.append(snapshot(state, calendar, loss_count, reclaimed, requested_losses))
	if not rules.connected_to_core(state) or (not compact and not rules.validate(state, true)):
		violations += 1
	if compact:
		return {"seed":seed_value,"finish":finish,"holdings":state["holdings"].size(),"losses":loss_count,"reclaimed":reclaimed,
			"requested_losses":requested_losses}
	return {"seed":seed_value,"finish":finish,"fortress_days":forts,"milestones":milestones,
		"returned_level":returned_level,"snapshots":snapshots}


func input(profile: String, day: int, calendar: int, rng: RandomNumberGenerator) -> Dictionary:
	var settings: Array = INPUTS[profile]
	var weekday := (day - 1) % 7
	var blocked := rng.randi_range(1, 100) <= int(settings[4])
	var nutrition_roll := rng.randi_range(1, 100)
	var protein := rng.randi_range(1, 100) <= 45
	var cardio := rng.randi_range(1, 100) <= int(settings[3])
	var status := "rest" if weekday in [1, 3, 5, 6] else "active"
	if blocked:
		status = ["illness","leave","pending"][calendar % 3]
	var nutrition := "missing"
	if day % 10 == 0:
		nutrition = "flex"
	elif nutrition_roll <= int(settings[0]):
		nutrition = "protein" if protein else "goal"
	elif nutrition_roll <= int(settings[0]) + int(settings[1]):
		nutrition = "partial"
	var strength: int = [33,33,67,67,100,100,100][weekday] * int(settings[2]) / 100
	return {"id":"synthetic-balance-day-%d" % day,"kind":"development","at":EconomyFixtures.date_for(calendar),
		"reason":"Синтетический профиль","day":day,"synthetic":true,"status":status,"confirmed":not blocked,
		"nutrition":nutrition,"nutrition_confirmed":not blocked,"strength_pct":strength,"cardio":weekday == 4 and cardio}


func snapshot(state: Dictionary, day: int, losses: int, reclaimed: int, requested: int) -> Dictionary:
	var earned := EconomyRules.zero()
	var spent := EconomyRules.zero()
	var overflow := EconomyRules.zero()
	var sources := {}
	var building_spend := EconomyRules.zero()
	var overflow_rows := 0
	var discounts := 0
	var logistics_discount := 0
	for row: Dictionary in state["economy"]["ledger"]:
		var group: Dictionary = sources.get(row["kind"], EconomyRules.zero())
		var lost := 0
		for key: String in EconomyRules.RESOURCES:
			var delta: int = row["delta"][key]
			var waste: int = row.get("overflow", {}).get(key, 0)
			earned[key] += maxi(0, delta)
			spent[key] -= mini(0, delta)
			overflow[key] += waste
			lost += waste
			group[key] += delta
			if row["kind"] == "construction":
				building_spend[key] -= delta
		if row.has("pricing"):
			var price: Dictionary = row["pricing"]
			discounts += price["standing_discount"] + price["logistics_discount"]
			logistics_discount += price["logistics_discount"]
		sources[row["kind"]] = group
		overflow_rows += int(lost > 0)
	var buildings := {}
	for id: String in state["construction"]["buildings"]:
		buildings[id] = state["construction"]["buildings"][id]["level"]
	var controlled := 0
	for city: Dictionary in world.cities:
		controlled += int(city["cell_id"] in state["holdings"])
	return {"day":day,"processed":state["economy"]["day"],"holdings":state["holdings"].size(),"fortresses":controlled,
		"resources":state["resources"].duplicate(),"earned":earned,"spent":spent,"overflow":overflow,"overflow_rows":overflow_rows,
		"sources":sources,"building_spend":building_spend,"buildings":buildings,"losses":losses,
		"reclaimed":reclaimed,"requested_losses":requested,"peak":state["historical_max"],
		"discounts":discounts,"logistics_discount":logistics_discount}


func build(state: Dictionary, offer: Dictionary, day: int, serial: int) -> Dictionary:
	return execute(state,"construction",day,serial,{"city":offer["city"],"building":offer["building"],
		"target_level":offer["level"]+1,"revision":offer["revision"]})


func execute(state: Dictionary, kind: String, day: int, serial: int, fields: Dictionary) -> Dictionary:
	var event := {"id":"balance-%d-%d" % [day,serial],"kind":kind,"at":EconomyFixtures.date_for(day),"reason":"Сценарий баланса"}
	event.merge(fields)
	return rules.apply_to_snapshot(state, event)
