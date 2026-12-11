extends SceneTree

var world := WorldDefinition.new()
var checks := 0
var failures := 0
var sequence := 0
var directory := "user://test_economy_" + CampaignSession.new_id()


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	_check(world.load_map(), "Original geography loads")
	_test_input()
	_test_spending_and_fortresses()
	_test_versions()
	_test_disk()
	_test_long_history()
	var slots := DirAccess.open(directory)
	if slots != null:
		for file in slots.get_files() + slots.get_directories():
			slots.remove(file)
		DirAccess.remove_absolute(ProjectSettings.globalize_path(directory))
	print("Economy rules and storage | %d/%d checks passed" % [checks - failures, checks])
	quit(0 if failures == 0 else 1)


func _test_input() -> void:
	var game := _sandbox()
	var opening: Dictionary = game.state["resources"].duplicate()
	var day := EconomyFixtures.event(1, "ideal")
	_check(game.execute(day)["ok"], "Confirmed synthetic event accrues resources")
	for resource: String in EconomyRules.RESOURCES:
		_check(game.state["resources"][resource] > opening[resource], "Development accrues " + resource)
	var snapshot := game.state.duplicate(true)
	_check(game.execute(day).get("code") == "duplicate" and game.state == snapshot, "Duplicate delivery is idempotent")
	day["id"] = "duplicate-period"
	_check(game.execute(day).get("code") == "period" and game.state == snapshot, "Different ID cannot pay the same day")
	var rows := [
		["rest", "protein", true], ["illness", "protein", true], ["leave", "protein", true],
		["active", "incomplete", true], ["active", "missing", false], ["active", "pending", false],
		["active", "flex", true], ["active", "below_range", true], ["active", "above_range", true],
		["active", "missed", true],
	]
	for fixture: Array in rows:
		var previous: Dictionary = game.state["resources"].duplicate()
		day = EconomyFixtures.event(game.state["economy"]["day"] + 1, "rest")
		day["status"] = fixture[0]
		day["nutrition"] = fixture[1]
		day["confirmed"] = fixture[2]
		_check(game.execute(day)["ok"] and game.state["resources"]["power"] == previous["power"],
			"No power penalty or bonus for %s / %s" % [fixture[0], fixture[1]])
	var input := EconomyFixtures.event(game.state["economy"]["day"] + 1, "ideal")
	input["synthetic"] = false
	_check(game.execute(input).get("code") == "source", "Real inputs are disabled")
	var strength := _sandbox()
	var cardio := _sandbox()
	var inactive := _sandbox()
	for index in range(1, 8):
		day = EconomyFixtures.event(index, "rest")
		day["status"] = "active"
		day["nutrition"] = "missing"
		day["strength_pct"] = 40 if index < 3 else 100
		strength.execute(day)
		var amended := day.duplicate(true)
		amended["strength_pct"] = 40 if index < 3 else 350
		amended["cardio"] = true
		cardio.execute(amended)
		inactive.execute(EconomyFixtures.event(index, "rest"))
	_check(strength.state["resources"]["power"] == 310 + 231, "Split weekly strength pays the bounded cumulative budget")
	_check(cardio.state["resources"]["power"] == strength.state["resources"]["power"] + 35,
		"Repeated cardio pays only once and excess training pays zero extra")
	_check(cardio.state["resources"]["logistics"] == strength.state["resources"]["logistics"] + 35,
		"Cardio pays additional logistics")
	_check(inactive.state["holdings"].size() == 5 and inactive.state["resources"]["power"] == 310,
		"Rest and absent cardio cannot damage holdings or resources")
	_check(inactive.state["resources"]["gold"] == opening["gold"] + 8
		and inactive.state["economy"]["paid_week"] == 1, "One bounded passive period without military power")
	var nutrition_game := _sandbox()
	var ranges: Array[int] = []
	for endpoint in ["partial", "goal", "protein"]:
		var input_day := EconomyFixtures.event(nutrition_game.state["economy"]["day"] + 1, "rest")
		input_day["status"] = "active"
		input_day["nutrition"] = endpoint
		var before: int = nutrition_game.state["resources"]["power"]
		nutrition_game.execute(input_day)
		ranges.append(nutrition_game.state["resources"]["power"] - before)
	_check(ranges == [32, 64, 72], "Partial, in-range and protein states share one capped budget")


func _test_spending_and_fortresses() -> void:
	var game := _sandbox()
	var before: Dictionary = game.state["resources"].duplicate()
	_check(game.execute(_command("convoy"))["ok"] and game.state["resources"]["gold"] == before["gold"] - 30
		and game.state["resources"]["provisions"] == before["provisions"] - 40
		and game.state["resources"]["logistics"] == before["logistics"] + 8, "Convoy spends gold and provisions and adds logistics")
	_check(game.execute(_command("convoy")).get("code") == "period", "Fast repeat convoy does not spend twice")
	var first := _command("capture", {"use_logistics": true})
	var quote := game.rules.capture_plan(game.state, 1, true)
	_check(quote["cost"] == 18 and quote["logistics_cost"] == 1, "Logistics offers a limited discount")
	_check(game.execute(first)["ok"] and game.state["resources"]["power"] == 292
		and game.state["resources"]["logistics"] == before["logistics"] + 7, "Territory and both debits commit atomically")
	var cell: String = world.cities_by_id["kz_pvl_atameken"]["cell_id"]
	_check(cell in game.state["holdings"] and game.state["resources"]["provisions"] == before["provisions"] - 10,
		"First capture of Atameken brings the configured provisions")
	var fixed: Dictionary = game.state["fortress_records"]["kz_pvl_atameken"].duplicate(true)
	game.execute(_command("retreat"))
	_check(cell not in game.state["holdings"], "Retreat removes control")
	for day in range(1, 8):
		game.execute(EconomyFixtures.event(day, "ideal"))
	_check(not _ledger_has(game, "fortress_weekly", "kz_pvl_atameken"), "Lost fortress stops its weekly bonus")
	var provisions: int = game.state["resources"]["provisions"]
	game.execute(_command("capture"))
	_check(cell in game.state["holdings"] and game.state["resources"]["provisions"] == provisions
		and game.state["fortress_records"]["kz_pvl_atameken"] == fixed, "Recapture restores control without duplicating first reward")
	for day in range(8, 15):
		game.execute(EconomyFixtures.event(day, "ideal"))
	_check(_ledger_has(game, "fortress_weekly", "kz_pvl_atameken"), "Recaptured fortress resumes its weekly bonus")
	var safety := _sandbox()
	for step in 30:
		safety.execute(_command("capture", {"quantity": 5}))
	var stable := safety.state.duplicate(true)
	_check(safety.execute(_command("capture", {"quantity": 5})).get("code") == "funds"
		and safety.state == stable and safety.state["resources"]["power"] >= 0, "Insufficient funds changes neither balance nor holdings")
	for resource: String in EconomyRules.RESOURCES:
		_check(safety.execute(_command("test_supply", {"resource": resource}))["ok"],
			"Sandbox can separately grant " + resource)
	_check(game.rules.validate(game.state, true), "All posted rows are deterministically replayable")


func _test_versions() -> void:
	var game := _sandbox()
	game.execute(_command("capture"))
	_check(game.execute(_command("change_economy", {"next_version": 3}))["ok"], "Install a new version as a logged operation")
	var before: int = game.state["resources"]["power"]
	var quote := game.rules.capture_plan(game.state, 1)
	game.execute(_command("capture"))
	_check(quote["cost"] == 22 and game.state["resources"]["power"] == before - 22 + 24,
		"New rule uses a new tariff and awards Aksu only once")
	var purchase_rows: Array = game.state["economy"]["ledger"].filter(func(row): return row["kind"] == "capture")
	_check(purchase_rows[0]["version"] == 2 and purchase_rows[0]["delta"]["power"] == -20
		and purchase_rows[1]["version"] == 3 and purchase_rows[1]["delta"]["power"] == -22
		and game.rules.validate(game.state, true), "Replay keeps each historical tariff")
	var corrupt := game.state.duplicate(true)
	corrupt["economy"]["commands"][0]["version"] = 3
	_check(not game.rules.validate(corrupt, true), "Substitution of a historical rule version is rejected")


func _test_disk() -> void:
	var path := directory + "/active.json"
	var legacy := CampaignSession.new(world, false, path, false)
	_check(legacy.begin(27)["ok"], "Create a version-1 campaign using a non-default tariff")
	var old_buy := _command("capture")
	legacy.execute(old_buy)
	var original := FileAccess.get_file_as_string(path)
	var migrated := CampaignSession.new(world, false, path, true, false)
	var result := migrated.resume()
	_check(result["ok"] and migrated.state.get("format_version") == 2, "Open and migrate a version-1 save")
	if not result["ok"]:
		return
	_check(migrated.state["resources"] == legacy.state["resources"] and migrated.state["holdings"] == legacy.state["holdings"]
		and migrated.state["history"] == legacy.state["history"] and migrated.state["historical_max"] == legacy.state["historical_max"],
		"Migration keeps historic resources, territory, journal and record")
	var archive := "%s.v1-%s.json" % [path, original.sha256_text()]
	_check(FileAccess.get_file_as_string(archive) == original and FileAccess.get_file_as_string(path + ".bak") == original,
		"Byte-exact original and backup remain available")
	_check(migrated.state["economy"]["ledger"][1]["delta"]["power"] == -27 and migrated.execute(old_buy).get("code") == "duplicate",
		"Migration retains v1 tariff and delivered IDs")
	var another := _command("development")
	another.merge(EconomyFixtures.event(1, "ideal"))
	migrated.execute(another)
	var reopened := CampaignSession.new(world, false, path, true, false)
	_check(reopened.resume()["ok"] and reopened.state == migrated.state, "Restart retains economic event history and balances")
	_check(reopened.execute(another).get("code") == "duplicate", "Duplicate economic event remains blocked after restart")
	var before := reopened.state.duplicate(true)
	var sandbox := _sandbox()
	sandbox.execute(_command("test_supply", {"resource": "gold"}))
	_check(reopened.state == before and reopened.store.inspect()["primary"]["state"] == before,
		"Sandbox cannot alter ordinary memory or disk")
	var fault_path := directory + "/fault.json"
	var fault := CampaignSession.new(world, false, fault_path, true, false)
	fault.begin()
	var durable := FileAccess.get_file_as_string(fault_path)
	var memory := fault.state.duplicate(true)
	DirAccess.make_dir_absolute(ProjectSettings.globalize_path(fault_path + ".bak"))
	_check(not fault.execute(_command("capture", {"use_logistics": true}))["ok"] and fault.state == memory
		and FileAccess.get_file_as_string(fault_path) == durable, "Failed purchase write rolls back ownership and all economic rows")
	_check(not reopened.execute(_command("test_supply"))["ok"], "Normal mode rejects unrestricted grants")
	var blocked_path := directory + "/blocked-migration.json"
	var old := CampaignSession.new(world, false, blocked_path, false)
	old.begin()
	var old_text := FileAccess.get_file_as_string(blocked_path)
	DirAccess.make_dir_absolute(ProjectSettings.globalize_path("%s.v1-%s.json" % [blocked_path, old_text.sha256_text()]))
	var blocked := CampaignSession.new(world, false, blocked_path, true, false)
	_check(not blocked.resume()["ok"] and blocked.state.is_empty() and FileAccess.get_file_as_string(blocked_path) == old_text,
		"Archive failure aborts migration and keeps the working v1 bytes")


func _test_long_history() -> void:
	var path := directory + "/year.json"
	var game := CampaignSession.new(world, false, path, true, false)
	var state := game.rules.upgrade_economy(game.rules.found("test-year", EconomyFixtures.date_for(1), 20, false))
	var before := Time.get_ticks_msec()
	for day in range(1, 366):
		state = game.rules.apply(state, EconomyFixtures.event(day, "ideal"))["state"]
	var built := Time.get_ticks_msec()
	_check(state["economy"]["day"] == 365 and state["economy"]["ledger"].size() > 900,
		"Full year retains a long signed ledger")
	var caps: Dictionary = game.rules.economy.registry.get_version(2)["caps"]
	for resource: String in EconomyRules.RESOURCES:
		_check(state["resources"][resource] == int(caps[resource]), "Accumulation respects the cap for " + resource)
	_check(game.rules.validate(state), "Replay verifies all entries of a full year")
	var verified := Time.get_ticks_msec()
	_check(game.store.save(state, "")["ok"] and game.resume()["ok"] and game.state == state,
		"Year-long ledger survives verified disk save and reload")
	print("Long ledger | %d rows | build %d ms | replay %d ms | save and reopen %d ms" % [
		state["economy"]["ledger"].size(), built - before, verified - built, Time.get_ticks_msec() - verified,
	])


func _ledger_has(game: CampaignSession, kind: String, detail: String) -> bool:
	return game.state["economy"]["ledger"].any(func(row: Dictionary) -> bool:
		return row["kind"] == kind and row["detail"] == detail)


func _sandbox() -> CampaignSession:
	var game := CampaignSession.new(world, true, CampaignStore.PATH, true, false)
	game.begin()
	return game


func _command(kind: String, extras := {}) -> Dictionary:
	sequence += 1
	var packet := {"id": "economy-test-%d" % sequence, "kind": kind, "reason": "Проверка экономики",
		"at": "2027-01-01T12:00:00Z"}
	packet.merge(extras, true)
	return packet


func _check(condition: bool, label: String) -> void:
	checks += 1
	if condition:
		print("PASS ", label)
	else:
		failures += 1
		push_error(label)
