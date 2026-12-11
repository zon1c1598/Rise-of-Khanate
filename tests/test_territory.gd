extends SceneTree
## Rules, persistence and seeded stress scenario. Every slot is private to this run.

var world := WorldDefinition.new()
var checks := 0
var failures := 0
var _sequence := 0
var _directory := "user://test_territory_" + CampaignSession.new_id()


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	_check(world.load_map(), "Static map and topology load")
	await process_frame
	_test_rules()
	_test_full_region()
	_test_save()
	_test_stress()
	_cleanup()
	print("Territory engine | %d/%d checks passed" % [checks - failures, checks])
	quit(0 if failures == 0 else 1)


func _test_rules() -> void:
	var game := CampaignSession.new(world, true, CampaignStore.PATH, false)
	_check(game.begin()["ok"], "Found a new campaign with a unique ID and opening record")
	_check(game.state["holdings"].size() == 5 and game.rules.connected_to_core(game.state),
		"Five connected territories and protected capital")
	_check(_fortresses(game) == ["kz_pvl_pavlodar"], "Pavlodar is the sole founding fortress")
	_check(game.rules.area_km2(game.state["holdings"]) > 0.0, "Owned area is derived from map triangles")
	_check(game.rules.validate(game.state, true) and not game.rules.validate(game.state),
		"Sandbox validates only in sandbox mode")
	var plan := game.rules.capture_plan(game.state, 1)
	_check(plan["cells"] == [_cell("atameken")] and plan["cost"] == 20, "Deterministic first acquisition preview")
	var command := _command("capture", 1, plan["cells"])
	_check(game.execute(command)["ok"], "Buy one neighboring cell")
	_check(game.state["resources"]["power"] == 290 and _cell("atameken") in game.state["holdings"],
		"Acquisition charges 20 and transfers Atameken")
	var unchanged := game.state.duplicate(true)
	_check(game.execute(command)["code"] == "duplicate" and game.state == unchanged,
		"Repeat operation ID has no effect")
	_check(game.execute(_command("capture", 1, [_cell("atameken")]))["code"] == "adjacency" and game.state == unchanged,
		"Already controlled land cannot be charged again")
	_check(game.execute(_command("capture", 1, [_cell("bayanaul")]))["code"] == "adjacency" and game.state == unchanged,
		"Reject an isolated fortress")
	var broken_route := _command("capture", 2, [_cell("aksu"), _cell("bayanaul")])
	_check(not game.execute(broken_route)["ok"] and game.state == unchanged, "Reject the whole batch if any cell is unavailable")
	var stale := _command("capture")
	stale["revision"] = 0
	_check(game.execute(stale)["code"] == "stale" and game.state == unchanged, "Reject a stale highlighted plan")
	var malformed := _command("capture")
	malformed["quantity"] = "two"
	_check(not game.execute(malformed)["ok"] and game.state == unchanged, "Malformed input leaves state intact")
	plan = game.rules.capture_plan(game.state, 5)
	_check(plan["cells"].size() == 5 and plan["cells"][0] == _cell("aksu"), "Five-cell route includes the second fortress")
	_check(game.execute(_command("capture", 5, plan["cells"]))["ok"] and game.state["holdings"].size() == 11,
		"Buy five cells as a connected operation")
	_check(_cell("aksu") in game.state["holdings"] and _history_has(game, "fortress_captured", "kz_pvl_aksu"),
		"Aksu control and journal entry are recorded")
	_check(game.state["resources"]["power"] == 190, "Batch charges exactly five cells")

	var expensive := CampaignSession.new(world, true, CampaignStore.PATH, false)
	expensive.begin(400)
	var no_money := expensive.state.duplicate(true)
	var quote := expensive.rules.capture_plan(expensive.state, 1)
	_check(not quote["ok"] and quote["cost"] == 400 and not quote["cells"].is_empty(), "Preview explains insufficient funds")
	_check(expensive.execute(_command("capture"))["code"] == "funds" and expensive.state == no_money,
		"Insufficient resources cause no charge or ownership change")

	var loss := CampaignSession.new(world, true, CampaignStore.PATH, false)
	loss.begin()
	loss.execute(_command("capture"))
	var first: Dictionary = loss.state["fortress_records"]["kz_pvl_atameken"].duplicate(true)
	var event := _command("retreat")
	_check(loss.execute(event)["cells"] == [_cell("atameken")], "Retreat removes the external unprotected cell")
	_check(loss.state["lost"] == [_cell("atameken")] and _history_has(loss, "fortress_lost", "kz_pvl_atameken"),
		"Fortress becomes neutral, loss is journaled")
	_check(loss.state["historical_max"] == 6 and loss.state["holdings"].size() == 5, "Peak survives retreat")
	_check(loss.execute(_command("retreat"))["code"] == "protected", "Cannot retreat below protected core")
	_check(loss.execute(_command("capture"))["cells"] == [_cell("atameken")] and _history_has(loss, "reclaimed", "kz_pvl_atameken"),
		"Reclaim the lost fortress with a distinct historical entry")
	_check(loss.state["fortress_records"]["kz_pvl_atameken"] == first, "First control and reward slots survive loss and recapture")
	_check(loss.state["lost"].is_empty() and loss.state["ever_owned"].size() == 6, "Historic ownership survives recapture")


func _test_full_region() -> void:
	var game := CampaignSession.new(world, true, CampaignStore.PATH, false)
	game.begin()
	var ok := true
	var rounds := 0
	while game.state["holdings"].size() < world.cells.size() and rounds < 100:
		if game.state["resources"]["power"] < 100:
			ok = game.execute(_command("test_supply"))["ok"] and ok
		ok = game.execute(_command("capture", 5))["ok"] and _invariants(game) and ok
		rounds += 1
	_check(ok and game.state["holdings"].size() == 160 and _fortresses(game).size() == 11,
		"All 160 cells and eleven fortresses can be acquired")
	_check(game.rules.capture_plan(game.state, 5)["frontier"] == 0, "No land beyond the region is claimable")
	var result := game.execute(_command("retreat"))
	_check(result["ok"] and world.perimeter_cells.has(result["cells"][0]) and _invariants(game),
		"First retreat from full ownership uses the administrative perimeter")
	ok = true
	rounds = 0
	while game.state["holdings"].size() > 5 and rounds < 40:
		ok = game.execute(_command("retreat", 5))["ok"] and _invariants(game) and ok
		rounds += 1
	_check(ok and game.state["holdings"].size() == 5 and game.state["historical_max"] == 160,
		"Repeated retreats preserve the core and historic full ownership")
	_check(game.rules.validate(game.state, true), "Replay of full conquest and retreat reproduces the snapshot")


func _test_save() -> void:
	var path := _directory + "/active.json"
	var game := CampaignSession.new(world, false, path, false)
	_check(not game.store.inspect()["primary"]["exists"] and game.begin()["ok"], "Create a local slot")
	if game.state.is_empty():
		return
	var opening := game.state.duplicate(true)
	_check(game.begin()["code"] == "confirm" and game.state == opening, "New campaign needs overwrite confirmation")
	_check(not game.execute(_command("test_supply"))["ok"] and game.state == opening,
		"Ordinary campaign rejects test resource grants")
	var first := _command("capture")
	_check(game.execute(first)["ok"], "Persist acquisition and payment together")
	var before_race := game.state.duplicate(true)
	var concurrent := CampaignSession.new(world, false, path, false)
	_check(concurrent.resume()["ok"] and concurrent.state == before_race, "New session resumes exact saved state")
	_check(concurrent.execute(first)["code"] == "duplicate", "Operation ID survives restart")
	_check(game.execute(_command("capture"))["ok"], "Commit a second revision and keep the previous revision")
	var snapshot := game.state.duplicate(true)
	_check(not concurrent.execute(_command("capture"))["ok"] and concurrent.state == before_race,
		"Stale loaded session cannot overwrite newer revision")
	var loaded := CampaignSession.new(world, false, path, false)
	_check(loaded.resume()["ok"] and loaded.state == snapshot, "Reopen after the second commit")
	var verified := FileAccess.get_file_as_string(path)
	var wrapper: Dictionary = JSON.parse_string(verified)
	var tampered: Dictionary = JSON.parse_string(wrapper["payload"])
	tampered["resources"]["power"] = 999
	wrapper["payload"] = JSON.stringify(tampered)
	wrapper["sha256"] = String(wrapper["payload"]).sha256_text()
	var forged := JSON.stringify(wrapper)
	_write(path, forged)
	_check(not loaded.resume()["ok"] and not loaded.store.inspect()["primary"]["ok"],
		"Reject an inconsistent payload even with a matching checksum")
	_check(loaded.begin()["code"] == "confirm" and FileAccess.get_file_as_string(path) == forged,
		"Damaged slot stays on disk pending explicit user action")
	_write(path, "{ truncation")
	_check(not loaded.resume()["ok"] and not loaded.store.inspect()["primary"]["ok"],
		"Reject interrupted JSON cleanly")
	_check(loaded.restore_backup()["ok"] and loaded.state == before_race, "Restore the previous verified revision")
	var restored := CampaignSession.new(world, false, path, false)
	_check(restored.resume()["ok"] and restored.state == before_race, "Restored revision can be reopened again")
	_check(restored.execute(first)["code"] == "duplicate", "Restoring preserves IDs present in the backup")
	_check(restored.execute(_command("retreat"))["ok"] and restored.state["lost"] == [_cell("atameken")],
		"An accepted retreat persists loss in the ordinary slot")
	var after_loss := CampaignSession.new(world, false, path, false)
	_check(after_loss.resume()["ok"] and after_loss.state == restored.state and after_loss.state["historical_max"] == 6,
		"Restart after retreat retains the peak and loss history")
	_check(after_loss.execute(_command("capture"))["ok"] and _history_has(after_loss, "reclaimed", "kz_pvl_atameken"),
		"Reacquisition after restart retains the fortress history")
	_check(restored.begin(25, true)["ok"] and restored.state["campaign_id"] != snapshot["campaign_id"]
		and restored.state["settings"]["capture_power_cost"] == 25, "Confirmed new game gets a new ID and configured cost")

	var fault := CampaignSession.new(world, false, _directory + "/fault.json", false)
	fault.begin()
	var disk := FileAccess.get_file_as_string(_directory + "/fault.json")
	var memory := fault.state.duplicate(true)
	DirAccess.make_dir_absolute(ProjectSettings.globalize_path(_directory + "/fault.json.bak"))
	_check(not fault.execute(_command("capture"))["ok"] and fault.state == memory
		and FileAccess.get_file_as_string(_directory + "/fault.json") == disk,
		"Backup write failure rolls back payment and ownership")


func _test_stress() -> void:
	var game := CampaignSession.new(world, true, CampaignStore.PATH, false)
	game.begin()
	var rng := RandomNumberGenerator.new()
	rng.seed = 802121
	var commands := 0
	var rejected := 0
	var charged := 0
	var supplied := 0
	var ok := true
	for round in 320:
		var kind: String = ["capture", "capture", "capture", "retreat", "retreat", "test_supply"][rng.randi_range(0, 5)]
		var before := game.state
		var result := game.execute(_command(kind, rng.randi_range(1, 5)))
		if result["ok"]:
			commands += 1
			if kind == "capture":
				charged += result["cells"].size() * TerritoryCampaign.DEFAULT_COST
			elif kind == "test_supply":
				supplied += TerritoryCampaign.SUPPLY
		else:
			rejected += 1
			ok = game.state == before and ok
		ok = _invariants(game) and game.state["historical_max"] >= before["historical_max"] and ok
		ok = game.state["resources"]["power"] == TerritoryCampaign.INITIAL_RESOURCES["power"] + supplied - charged and ok
	_check(ok and commands > 200 and rejected > 0, "320 seeded commands preserve balance, connectivity, history and protection after each step")
	print("Stress scenario | %d accepted, %d refused" % [commands, rejected])
	_check(game.rules.validate(game.state, true), "Stress journal replay matches the final snapshot")


func _invariants(game: CampaignSession) -> bool:
	var state := game.state
	var owned := game.rules.holdings_set(state)
	if owned.size() != state["holdings"].size() or not game.rules.connected_to_core(state):
		return false
	if state["historical_max"] < owned.size() or state["resources"]["power"] < 0:
		return false
	for id: String in state["lost"]:
		if owned.has(id) or not id in state["ever_owned"]:
			return false
	for id: String in owned:
		if not id in state["ever_owned"]:
			return false
	return true


func _history_has(game: CampaignSession, kind: String, fortress: String) -> bool:
	return game.state["history"].any(func(event: Dictionary) -> bool:
		return event["kind"] == kind and fortress in event["fortresses"])


func _fortresses(game: CampaignSession) -> Array[String]:
	var result: Array[String] = []
	for city in world.cities:
		if city["cell_id"] in game.state["holdings"]:
			result.append(city["id"])
	return result


func _cell(slug: String) -> String:
	return world.cities_by_id["kz_pvl_" + slug]["cell_id"]


func _command(kind: String, quantity := 1, ids := []) -> Dictionary:
	_sequence += 1
	var result := {"id": "test_%d" % _sequence, "at": "2026-12-11T12:00:00Z",
		"kind": kind, "quantity": quantity, "reason": "Автоматизированная проверка"}
	if not ids.is_empty():
		result["cells"] = ids
	return result


func _write(path: String, content: String) -> void:
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_string(content)
	file.close()


func _cleanup() -> void:
	var directory := DirAccess.open(_directory)
	if directory == null:
		return
	for entry in directory.get_files() + directory.get_directories():
		directory.remove(entry)
	DirAccess.remove_absolute(ProjectSettings.globalize_path(_directory))


func _check(condition: bool, message: String) -> void:
	checks += 1
	if not condition:
		failures += 1
		push_error(message)
	else:
		print("PASS ", message)
