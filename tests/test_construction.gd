extends SceneTree

const CAP := TerritoryCampaign.CAPITAL
const SUB := "kz_pvl_atameken"
var world := WorldDefinition.new()
var passed := 0
var total := 0
var serial := 0
var folder := "user://test_build_" + CampaignSession.new_id()


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	check(world.load_map(), "geography")
	var game := fresh()
	var builder := game.rules.construction
	check(builder.catalog["buildings"].size() == 6, "six catalog entries")
	check(builder.quote(game.state, CAP, "palace")["code"] == "funds", "insufficient gold")
	check(builder.quote(game.state, SUB, "farm")["code"] == "ownership", "neutral fortress")
	check(build(game, CAP, "farm")["ok"], "first farm")
	check(builder.quote(game.state, CAP, "farm")["code"] == "palace", "palace prerequisite")
	var bad := order(game, CAP, "farm")
	bad["target_level"] = 5
	check(not game.execute(bad)["ok"], "no level skipping")
	var first := order(game, CAP, "walls")
	fund(game, 400)
	check(game.execute(first)["code"] == "stale", "changed revision invalidates preview")
	first = order(game, CAP, "walls")
	check(game.execute(first)["ok"], "walls built")
	check(game.execute(first)["code"] == "duplicate", "duplicate op ignored")
	for type: String in ConstructionPanel.ORDER:
		while builder.level(game.state, CAP, type) < 5:
			var offer := builder.quote(game.state, CAP, type)
			fund(game, offer["gold"])
			if not build(game, CAP, type)["ok"]:
				break
		check(builder.level(game.state, CAP, type) == 5 and builder.quote(game.state, CAP, type)["code"] == "maximum", type + " levels 1–5")
	check(game.rules.validate(game.state, true), "full history replays")
	var capture := game.execute(cmd("capture", {"quantity": 2, "use_logistics": true}))
	check(capture["ok"], "take Atameken and Aksu")
	check(builder.quote(game.state, SUB, "palace")["code"] == "placement" and builder.quote(game.state, SUB, "barracks")["code"] == "placement", "capital and rank limits")
	var quote := game.rules.capture_plan(game.state, 1, true)
	check(quote["cost"] == 14 and quote["logistics_cost"] == 1, "combined discounts capped and nonzero")

	game = fresh()
	game.execute(cmd("capture"))
	check(build(game, SUB, "farm")["ok"], "develop Atameken")
	var week_bonus: int = builder.effects(game.state)["provisions"]
	check(game.execute(cmd("retreat"))["ok"], "loss of built fortress")
	check(builder.level(game.state, SUB, "farm") == 1 and builder.effects(game.state)["provisions"] == 0
		and builder.quote(game.state, SUB, "farm")["code"] == "ownership", "neutral buildings inactive and retained")
	for day in range(1, 8):
		game.execute(EconomyFixtures.event(day, "missing"))
	check(game.state["economy"]["ledger"].all(func(row): return row["kind"] != "building_weekly"), "no retroactive building income")
	check(game.execute(cmd("capture"))["ok"] and builder.effects(game.state)["provisions"] == week_bonus, "recapture reactivates old building")
	for day in range(8, 15):
		game.execute(EconomyFixtures.event(day, "missing"))
	var last: Dictionary = game.state["economy"]["ledger"].back()
	check(last["kind"] == "building_weekly" and last["delta"]["provisions"] == 12 and last["delta"]["power"] == 0, "bounded weekly farm output")
	check(not game.execute(EconomyFixtures.event(14, "missing"))["ok"], "period is paid once")
	check(game.state["fortress_records"][SUB]["reward_keys"].size() == 1, "no repeated first reward")
	var wall_game := fresh()
	fund(wall_game, 400)
	build(wall_game, CAP, "walls")
	wall_game.execute(cmd("capture", {"quantity": 5}))
	var loss: Dictionary = wall_game.execute(cmd("retreat", {"quantity": 3}))
	check(loss["ok"] and loss["cells"].size() == 2, "walls mitigate larger test retreat")
	fund(wall_game, 200)
	build(wall_game, CAP, "stable")
	check(wall_game.execute(cmd("convoy"))["ok"] and wall_game.state["economy"]["ledger"].back()["delta"]["logistics"] == 11,
		"stables improve convoy cargo")

	_nutrition()
	_save_tests()
	print("Construction | %d/%d checks passed" % [passed, total])
	quit(0 if total == passed else 1)


func _nutrition() -> void:
	var game := fresh()
	for status in ["active", "rest", "illness", "leave", "missing", "pending"]:
		var day: int = game.state["economy"]["day"] + 1
		var e := EconomyFixtures.event(day, "rest")
		e.merge({"status": status, "confirmed": false, "nutrition": "goal", "nutrition_confirmed": true, "strength_pct": 100, "cardio": true}, true)
		var before: int = game.state["resources"]["power"]
		check(game.execute(e)["ok"] and game.state["resources"]["power"] == before + 64, "independent nutrition: " + status)
	for status in ["flex", "incomplete", "missing", "below_range", "above_range", "pending"]:
		var e := EconomyFixtures.event(game.state["economy"]["day"] + 1, "rest")
		e.merge({"nutrition": status, "nutrition_confirmed": true}, true)
		var before: int = game.state["resources"]["power"]
		check(game.execute(e)["ok"] and game.state["resources"]["power"] == before, "protected neutral input: " + status)
	var waiting := EconomyFixtures.event(game.state["economy"]["day"] + 1, "rest")
	waiting.merge({"nutrition": "goal", "nutrition_confirmed": false}, true)
	var before: int = game.state["resources"]["power"]
	check(game.execute(waiting)["ok"] and game.state["resources"]["power"] == before, "unconfirmed food cannot pay")


func _save_tests() -> void:
	for format in [1, 2]:
		var path := folder + "/v%d.json" % format
		var old := CampaignSession.new(world, false, path, format == 2, false)
		old.begin()
		old.execute(cmd("capture"))
		if format == 2:
			var legacy_rest := EconomyFixtures.event(1, "rest")
			legacy_rest["nutrition"] = "goal"
			old.execute(legacy_rest)
		var original := FileAccess.get_file_as_string(path)
		var current := CampaignSession.new(world, false, path, true, true, false)
		var migrated := current.resume()
		check(migrated["ok"] and current.state.get("format_version") == 3, "migration v%d" % format)
		if not migrated["ok"]:
			continue
		for key in ["holdings","resources","history","historical_max","operation_ids","fortress_records"]:
			check(current.state[key] == old.state[key], "v%d preserves %s" % [format,key])
		check(current.state["construction"]["buildings"].is_empty(), "no free building on migration")
		check(FileAccess.get_file_as_string("%s.v%d-%s.json" % [path,format,original.sha256_text()]) == original, "byte-exact archived source")
		if format == 2:
			check(current.state["economy"]["ledger"] == old.state["economy"]["ledger"], "historical v2 nutrition unchanged")
		check(build(current, SUB, "farm")["ok"], "durable construction")
		var reopened := CampaignSession.new(world, false, path, true, true, false)
		check(reopened.resume()["ok"] and reopened.state == current.state, "restart preserves building and ledger")
		var sandbox := fresh()
		build(sandbox, CAP, "farm")
		check(reopened.state == current.state and current.store.inspect()["primary"]["state"] == current.state, "sandbox isolated")
		var bytes := FileAccess.get_file_as_string(path)
		var candidate := order(current, CAP, "farm")
		DirAccess.remove_absolute(ProjectSettings.globalize_path(path + ".bak"))
		DirAccess.make_dir_absolute(ProjectSettings.globalize_path(path + ".bak"))
		check(not current.execute(candidate)["ok"] and FileAccess.get_file_as_string(path) == bytes
			and current.rules.construction.level(current.state, CAP, "farm") == 0, "failed write rolls back gold and building")
		DirAccess.remove_absolute(ProjectSettings.globalize_path(path + ".bak"))
		check(current.execute(candidate)["ok"], "retry after failed write")
		FileAccess.open(path, FileAccess.WRITE).store_string("damaged")
		check(reopened.restore_backup()["ok"] and reopened.rules.construction.level(reopened.state, SUB, "farm") == 1
			and reopened.rules.construction.level(reopened.state, CAP, "farm") == 0, "backup recovery restores last verified levels")


func fresh() -> CampaignSession:
	var game := CampaignSession.new(world, true, CampaignStore.PATH, true, true, false)
	game.begin()
	return game


func fund(game: CampaignSession, gold: int) -> void:
	while game.state["resources"]["gold"] < gold:
		if not game.execute(cmd("test_supply", {"resource": "gold"}))["ok"]:
			break


func build(game: CampaignSession, city: String, type: String) -> Dictionary:
	return game.execute(order(game, city, type))


func order(game: CampaignSession, city: String, type: String) -> Dictionary:
	return cmd("construction", {"city":city,"building":type,"target_level":game.rules.construction.level(game.state,city,type)+1,"revision":game.state["operation_ids"].size()})


func cmd(kind: String, extras := {}) -> Dictionary:
	serial += 1
	var entry := {"id":"build-test-%d" % serial,"at":"2027-01-01T12:00:00Z","kind":kind,"reason":"Проверка строительства"}
	entry.merge(extras)
	return entry


func check(ok: bool, label: String) -> void:
	total += 1
	if ok:
		passed += 1
		print("PASS ", label)
	else:
		push_error(label)
