extends SceneTree

var world := WorldDefinition.new()
var count := 0
var failures := 0
var seq := 0
var folder := "user://test_stage06_" + CampaignSession.new_id()


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	check(world.load_map(), "world loads")
	var session := CampaignSession.new(world, true)
	check(session.begin()["ok"], "new profile opens")
	var rules := session.rules
	var state := session.state
	var config := rules.economy.registry.get_version(TerritoryCampaign.BALANCE_VERSION)
	check(EconomyRules.RESOURCES.all(func(key): return state["resources"][key] == int(config["opening"][key])) and state["format_version"] == 4, "new opening posted only once")
	var catalog := rules.construction.catalog_for(state)
	for type: String in catalog["buildings"]:
		var spec: Dictionary = catalog["buildings"][type]
		var last := 0
		for level in spec["levels"].size():
			var gate: int = level if type == "palace" else level + 1
			var limit: int = int(config["caps"]["gold"]) + int(catalog["warehouses"]["gold"][gate])
			check(int(spec["levels"][level]) > last and int(spec["gold"][level]) <= limit
				and int(config["building_provisions"][level]) <= int(config["caps"]["provisions"]),
				"%s level %d adds value and fits the reachable warehouse" % [type,level+1])
			last = int(spec["levels"][level])
	var price := rules.capture_plan(state, 2, true)
	var initial: Dictionary = state["resources"].duplicate()
	var purchase := session.execute(order("capture", {"quantity": 2,"use_logistics": true}))
	check(purchase["ok"] and session.state["holdings"].size()==7 and session.state["resources"]["provisions"] >= 0
		and session.state["economy"]["ledger"].any(func(row): return row.get("pricing", {}).get("provisions", -1)==price["price"]["provisions"]),
		"published capture quote is atomically posted")
	var materials := rules.construction.quote(session.state, TerritoryCampaign.CAPITAL, "farm", config)
	check(materials["ok"] and session.execute(build(materials))["ok"], "farm pays displayed costs")
	var after_farm: Dictionary = session.state["resources"]
	check(after_farm["gold"] < initial["gold"] and after_farm["provisions"] >= 0, "balances remain nonnegative")
	check(session.execute(order("convoy"))["ok"] and session.execute(order("convoy")).get("code")=="period", "one shipment per period")
	_discounts_and_defense(session, config)
	var rng_a := RandomNumberGenerator.new()
	var rng_b := RandomNumberGenerator.new()
	rng_a.seed = 7081
	rng_b.seed = 7081
	var matched := true
	for day in range(1,366):
		matched = matched and BalanceEvents.retreat_size(day, config["retreat"], rng_a) == BalanceEvents.retreat_size(day, config["retreat"], rng_b)
	check(matched, "independent retreat RNG repeats exactly")
	var nutrient_session := CampaignSession.new(world, true)
	nutrient_session.begin()
	_nutrition(nutrient_session)
	_early_migrations()
	_migration()
	_long_history(rules)
	print("Stage 06 balance | %d/%d checks passed" % [count-failures,count])
	quit(0 if failures==0 else 1)


func _discounts_and_defense(session: CampaignSession, config: Dictionary) -> void:
	var capital := TerritoryCampaign.CAPITAL
	var construction := session.rules.construction
	for level in range(1, 6):
		_fund(session)
		var palace := construction.quote(session.state, capital, "palace", config)
		check(session.execute(build(palace))["ok"], "palace %d is reachable by actual payments" % level)
		for type in ["barracks", "walls"]:
			_fund(session)
			var offer := construction.quote(session.state, capital, type, config)
			check(session.execute(build(offer))["ok"], "%s %d builds through the live rules" % [type, level])
	_fund(session)
	check(session.execute(order("capture", {"quantity":5}))["ok"], "owned frontier is large enough to retreat")
	var price := session.rules.capture_plan(session.state, 1, true)
	check(price["price"]["power"] == 18 and price["price"]["limit"] == 6
		and price["price"]["standing_discount"] == 6 and price["price"]["logistics"] == 0,
		"barracks, specialization and logistics share the same nonzero cap")
	check(construction.effects(session.state)["defense"] == 55, "maximum wall protection is limited")
	var defenses := session.rules.retreat_plan(session.state, 5)
	var retreat := order("retreat", {"quantity":5})
	check(defenses.size() == 3 and session.execute(retreat)["ok"], "walls may prevent at most two losses")
	var balance_before_repeat: Dictionary = session.state["balance"].duplicate(true)
	var resources_before_repeat: Dictionary = session.state["resources"].duplicate()
	check(not session.execute(retreat)["ok"] and session.state["balance"] == balance_before_repeat
		and session.state["resources"] == resources_before_repeat,
		"repeated retreat cannot credit more protection or spend resources")


func _fund(session: CampaignSession) -> void:
	for resource in ["gold", "provisions", "power", "logistics"]:
		var cap: int = session.rules.economy.caps(session.state)[resource]
		while session.state["resources"][resource] < cap:
			if not session.execute(order("test_supply", {"resource":resource}))["ok"]:
				break


func _nutrition(session: CampaignSession) -> void:
	for f in [["rest","goal",true,61],["illness","goal",false,0],["leave","goal",false,0],
		["rest","flex",true,0],["rest","incomplete",true,0],["missing","missing",false,0],
		["pending","goal",false,0],["active","below_range",true,0],["active","above_range",true,0],
		["rest","goal",false,0]]:
		var day: int = session.state["economy"]["day"]+1
		var event := EconomyFixtures.event(day,"rest")
		event.merge({"status":f[0],"nutrition":f[1],"nutrition_confirmed":f[2],"confirmed":false,"strength_pct":500},true)
		if day == 10:
			event["nutrition_confirmed"] = true
			event["nutrition_enabled"] = false
		var before: Dictionary = session.state["resources"].duplicate()
		var territory: Array = session.state["holdings"].duplicate()
		check(session.execute(event)["ok"] and session.state["resources"]["power"]==before["power"]+f[3]
			and session.state["holdings"]==territory and session.state["resources"]["gold"]>=before["gold"],
			"nutrition protection %s/%s day %d" % [f[0],f[1],day])
	var capped := []
	for strength in [100,500]:
		var fresh := CampaignSession.new(world, true)
		fresh.begin()
		var event := EconomyFixtures.event(1,"ideal")
		event.merge({"strength_pct":strength,"nutrition":"missing","cardio":false},true)
		fresh.execute(event)
		capped.append(fresh.state["resources"]["power"])
	check(capped[0]==capped[1], "excess training cannot earn extra power")


func _migration() -> void:
	var path := folder + "/old.json"
	var old := CampaignSession.new(world, false, path, true, true, false)
	old.begin()
	old.execute(order("capture"))
	var offer := old.rules.construction.quote(old.state,"kz_pvl_atameken","farm")
	old.execute(build(offer))
	var raw := FileAccess.get_file_as_string(path)
	var newer := CampaignSession.new(world, false, path)
	var loaded := newer.resume()
	check(loaded["ok"] and newer.state.get("format_version")==4, "format 3 archived and migrated")
	if not loaded["ok"]:
		return
	for k in ["resources","holdings","history","ever_owned","historical_max","operation_ids","fortress_records"]:
		check(newer.state[k]==old.state[k], "migration preserves "+k)
	check(newer.state["construction"]["buildings"]==old.state["construction"]["buildings"],"levels survive policy update")
	check(newer.state["economy"]["ledger"]==old.state["economy"]["ledger"], "historical ledger exact")
	check(FileAccess.get_file_as_string(path+".v3-"+raw.sha256_text()+".json")==raw,"original bytes archived")
	check(newer.rules.validate(newer.state), "combined replay with version boundary")
	var result := newer.execute(order("retreat"))
	check(result["ok"] and newer.rules.construction.effects(newer.state)["provisions"]==0,"built fortress loses benefits on loss")
	result = newer.execute(order("capture"))
	check(result["ok"] and newer.rules.construction.level(newer.state,"kz_pvl_atameken","farm")==1
		and newer.rules.construction.effects(newer.state)["provisions"]>0,"same building active after recapture")


func _early_migrations() -> void:
	for format in [1, 2]:
		var path := folder + "/early-%d.json" % format
		var source := CampaignSession.new(world, false, path, format == 2, false)
		source.begin()
		source.execute(order("capture"))
		var raw := FileAccess.get_file_as_string(path)
		var migrated := CampaignSession.new(world, false, path)
		check(migrated.resume()["ok"] and migrated.state.get("format_version") == 4, "format %d opens directly in v4" % format)
		check(migrated.state.get("resources") == source.state["resources"] and migrated.state.get("history") == source.state["history"]
			and migrated.state.get("construction", {}).get("buildings") == {},
			"format %d keeps the opening, operations and buildings" % format)
		check(FileAccess.get_file_as_string("%s.v%d-%s.json" % [path, format, raw.sha256_text()]) == raw,
			"format %d original is byte identical" % format)


func _long_history(rules: TerritoryCampaign) -> void:
	var state := rules.upgrade_economy(rules.found("long-history",EconomyFixtures.date_for(1),20,false))
	rules.construction.activate(state)
	rules.activate_balance(state,TerritoryCampaign.BALANCE_VERSION,true)
	var policy := rules.economy.registry.get_version(TerritoryCampaign.BALANCE_VERSION)
	var farm := rules.construction.quote(state, TerritoryCampaign.CAPITAL, "farm", policy)
	check(rules.apply_to_snapshot(state, build(farm))["ok"], "long history includes a building purchase")
	for day in range(1,1826):
		var accepted := rules.apply_to_snapshot(state,EconomyFixtures.event(day,"stable"))
		if not accepted["ok"]:
			check(false,"long history applies")
			return
		if day % 14 == 0:
			rules.apply_to_snapshot(state, order("retreat", {"quantity":3}))
		if day % 7 == 0:
			var plan := rules.capture_plan(state, 5, true)
			if plan["ok"]:
				rules.apply_to_snapshot(state, order("capture", {"quantity":5, "cells":plan["cells"], "use_logistics":true}))
		if day in [365,1825]:
			var file := folder+"/history-%d.json" % day
			var begin := Time.get_ticks_msec()
			var replay := rules.validate(state)
			var finish := Time.get_ticks_msec()
			var store := CampaignStore.new(rules,file)
			var saved := store.save(state,"")
			var opened: Dictionary = store.inspect()["primary"]
			check(replay and saved["ok"] and opened["ok"] and opened["state"]==state, "persist/reopen at %d days" % day)
			print("HISTORY days=%d rows=%d bytes=%d audit_ms=%d save_and_open_ms=%d" % [
				day,state["economy"]["ledger"].size(),FileAccess.get_file_as_string(file).length(),
				finish-begin,Time.get_ticks_msec()-finish])


func build(offer: Dictionary) -> Dictionary:
	return order("construction",{"city":offer["city"],"building":offer["building"],
		"revision":offer["revision"],"target_level":offer["level"]+1})


func order(kind: String, payload := {}) -> Dictionary:
	seq += 1
	var command := {"id":"stage06-test-%d" % seq,"at":EconomyFixtures.date_for(seq),"reason":"Проверка баланса","kind":kind}
	command.merge(payload)
	return command


func check(result: bool, label: String) -> void:
	count += 1
	if result:
		print("PASS ",label)
	else:
		push_error(label)
		failures += 1
