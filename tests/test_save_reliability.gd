extends SceneTree

const KILL_CHECKPOINT := "verified temporary save; killing writer before replacement"
const KILL_FALLBACK := 4

class FaultStore extends CampaignStore:
	var failure := ""
	var gate: Semaphore

	func _write_verified(location: String, contents: String) -> bool:
		if gate != null and location.begins_with(path + "."):
			gate.wait()
			gate = null
		if failure == "short-write" and location.begins_with(path + "."):
			var partial := FileAccess.open(location, FileAccess.WRITE)
			if partial != null:
				partial.store_string(contents.left(50))
				partial.close()
			return false
		return super._write_verified(location, contents)

	func _replace(source: String, destination: String) -> bool:
		if destination == path and not failure.is_empty():
			if failure == "kill":
				print(KILL_CHECKPOINT)
				OS.kill(OS.get_process_id())
			return false
		return super._replace(source, destination)


var world := WorldDefinition.new()
var root_path := "user://test_stage07_" + CampaignSession.new_id()
var checks := 0
var failures := 0
var sequence := 0
var immediate_result := {}


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	if not world.load_map():
		quit(1)
		return
	var args := OS.get_cmdline_user_args()
	if args.size() == 2 and args[0] == "crash-writer":
		_crash_child(args[1])
		return
	_roundtrip()
	_recovery()
	_migrations()
	_transfer()
	_rotation_and_clock()
	_on_disk_failure()
	_crash()
	_graceful_exit()
	await _concurrent_writes()
	_full_map()
	print("Save reliability | %d/%d checks passed" % [checks - failures, checks])
	quit(0 if failures == 0 else 1)


func _roundtrip() -> void:
	var game := session("roundtrip")
	var empty := game.store.inspect()
	check(not empty["primary"]["exists"] and not empty["backup"]["exists"] and not game.resume()["ok"], "empty slot stays empty")
	check(game.begin()["ok"] and game.store.primary()["save_version"] == 5, "founding writes storage schema 5")
	check(game.state["format_version"] == 4 and game.state["economy"]["active_version"] == 8, "approved game rules retained")
	var before: Dictionary = game.state["resources"].duplicate()
	var preview := game.rules.capture_plan(game.state, 1)
	check(preview["price"]["power"] == 24 and preview["price"]["gold"] == 2 and preview["price"]["provisions"] == 7, "approved capture price")
	var acquisition := command("capture")
	check(game.execute(acquisition)["ok"] and game.state["holdings"].size() == 6, "capture writes territory and ownership")
	check(game.state["resources"]["power"] == before["power"] - 24 and game.state["resources"]["gold"] == before["gold"] - 2, "purchase debits exactly once")
	var config := game.rules.economy.registry.get_version(8)
	var farm := game.rules.construction.quote(game.state, "kz_pvl_atameken", "farm", config)
	var build := command("construction", {"city": farm["city"], "building":farm["building"], "revision":farm["revision"], "target_level":1})
	check(game.execute(build)["ok"], "instant build recorded with stable ID")
	for day in range(1, 9):
		game.execute(EconomyFixtures.event(day, "ideal"))
	var shipment := command("convoy")
	check(game.execute(shipment)["ok"], "weekly logistics marker posted")
	var state := game.state.duplicate(true)
	var cold := session("roundtrip")
	check(cold.resume()["ok"] and cold.state == state, "cold resume restores world, houses, resources, weekly and daily markers")
	check(cold.rules.construction.level(cold.state, "kz_pvl_atameken", "farm") == 1 and cold.state["fortress_records"].has("kz_pvl_atameken"), "fortress and level are restored")
	check(not cold.execute(acquisition)["ok"] and not cold.execute(build)["ok"] and not cold.execute(shipment)["ok"]
		and not cold.execute(EconomyFixtures.event(8,"ideal"))["ok"] and cold.state == state, "replayed capture, build, shipment and development are rejected")
	check(cold.resume()["ok"] and cold.resume()["ok"] and cold.state == state, "repeated loads never award or debit")
	var payload := command("convoy")
	for day in range(9, 16):
		cold.execute(EconomyFixtures.event(day, "ideal"))
	var receipt := {"id":"fixture:nutrition:15","kind":"nutrition","received_at":CampaignSession.now()}
	check(cold.execute(payload, receipt)["ok"], "external receipt committed with its synthetic operation")
	var received := session("roundtrip")
	check(received.resume()["ok"] and received.external["receipts"][receipt["id"]]["operation_id"] == payload["id"], "receipt survives cold load")
	for day in range(16, 23):
		received.execute(EconomyFixtures.event(day,"ideal"))
	var balance_before: Dictionary = received.state["resources"].duplicate()
	check(not received.execute(command("convoy"), receipt)["ok"] and received.state["resources"] == balance_before, "same external ID cannot commit a new valid action")
	var sync: Dictionary = received.external.duplicate(true)
	sync["cursor"] = "fixture-sync-page"
	sync["last_success_at"] = CampaignSession.now()
	var saved := received.store.primary()
	check(received.store.save(received.state, saved["token"], false, received.presentation, sync)["ok"]
		and received.resume()["ok"] and received.external == sync and received.state["resources"] == balance_before,
		"future sync cursor and timestamp persist without any reward")


func _recovery() -> void:
	var game := session("recovery")
	game.begin()
	game.execute(command("capture"))
	var raw := PackedByteArray([123,34,6,0,125])
	var path := game.store.path
	write_bytes(path, raw)
	var cold := session("recovery")
	check(not cold.resume()["ok"] and FileAccess.get_file_as_bytes(path) == raw, "startup never overwrites damaged primary")
	var recovery: Dictionary = cold.store.inspect()["backup"]
	check(recovery["ok"] and recovery["state"]["holdings"].size() == 5 and recovery["updated_at"].ends_with("Z"), "latest verified backup includes progress and date")
	check(not cold.restore_backup(recovery["path"], recovery["token"])["ok"], "recovery requires explicit confirmation")
	check(cold.restore_backup()["ok"] and cold.state["holdings"].size() == 5, "verified recovery refreshes campaign")
	var preserved := path + ".backups/damaged-" + FileAccess.get_sha256(path) + ".original"
	var quarantine := DirAccess.get_files_at(path + ".backups")
	for item in quarantine:
		if item.begins_with("damaged-"):
			preserved = path + ".backups/" + item
	check(FileAccess.get_file_as_bytes(preserved) == raw, "damaged source preserved byte for byte")
	var nothing := session("nothing")
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(nothing.store.path.get_base_dir()))
	write_bytes(nothing.store.path, raw)
	check(not nothing.restore_backup()["ok"] and not nothing.begin()["ok"] and FileAccess.get_file_as_bytes(nothing.store.path) == raw, "no valid backup never starts a new game")
	var future := session("future")
	future.begin()
	rewrite(future.store.path, func(body: Dictionary) -> void: body["save_version"] = 6)
	var future_token := FileAccess.get_sha256(future.store.path)
	check(future.store.primary()["code"] == "future" and not future.resume()["ok"]
		and FileAccess.get_sha256(future.store.path) == future_token, "future version explicitly rejected and untouched")


func _migrations() -> void:
	for version in [1, 2, 3, 4]:
		var name := "legacy-%d" % version
		var path := slot(name)
		var previous := CampaignSession.new(world, false, path, version >= 2, version >= 3, version >= 4)
		if version == 4:
			previous.store.versioned = false
		previous.begin()
		previous.execute(command("capture"))
		var old := previous.state.duplicate(true)
		var raw := FileAccess.get_file_as_bytes(path)
		var token := FileAccess.get_sha256(path)
		var migrated := session(name)
		check(migrated.resume()["ok"] and migrated.store.primary()["save_version"] == 5, "historical schema %d migrates" % version)
		check(old["resources"] == migrated.state["resources"] and old["holdings"] == migrated.state["holdings"]
			and old["operation_ids"] == migrated.state["operation_ids"], "schema %d preserves resources, territory and IDs" % version)
		check(FileAccess.get_file_as_bytes("%s.v%d-%s.json" % [path, version, token]) == raw, "schema %d archive is exact" % version)
		check(migrated.presentation.is_empty() and migrated.external == SaveDocument.empty_external(), "schema %d has safe defaults" % version)
		var second := session(name)
		check(second.resume()["ok"] and second.state == migrated.state, "schema %d opens again after update" % version)
	var blocked := CampaignSession.new(world, false, slot("migration-blocked"), false)
	blocked.begin()
	var hash := FileAccess.get_sha256(blocked.store.path)
	DirAccess.make_dir_absolute(ProjectSettings.globalize_path(blocked.store.path + ".v1-" + hash + ".json"))
	var failed := session("migration-blocked")
	check(not failed.resume()["ok"] and FileAccess.get_sha256(blocked.store.path) == hash, "failed migration never overwrites original")


func _transfer() -> void:
	var source := session("exporter")
	var target := session("importer")
	source.begin()
	source.execute(command("capture", {"quantity":2}))
	target.begin()
	var output := root_path + "/travel.rok-save"
	check(source.export_current(output)["ok"], "portable export file created")
	var preview := target.preview_import(output)
	check(preview["ok"] and preview["state"]["holdings"].size() == 7 and preview["save_version"] == 5, "import shows version and progress before replacement")
	var old_token := FileAccess.get_sha256(target.store.path)
	check(not target.import_save(output, preview["token"], preview["expected_primary"], false)["ok"]
		and FileAccess.get_sha256(target.store.path) == old_token, "declined import leaves the slot intact")
	check(target.import_save(output, preview["token"], preview["expected_primary"], true)["ok"]
		and target.state == source.state, "confirmed import replaces world atomically")
	check(target.store.backups().any(func(copy): return copy["token"] == old_token and copy["path"].get_file().begins_with("manual-")), "manual copy taken before import")
	check(session("importer").resume()["ok"], "imported campaign opens again")
	rewrite(output, func(body: Dictionary) -> void: body["campaign"]["resources"]["power"] = 999999)
	var protected := FileAccess.get_sha256(target.store.path)
	check(not target.preview_import(output)["ok"] and FileAccess.get_sha256(target.store.path) == protected, "valid checksum cannot legitimize a modified resource total")
	write_bytes(output, "{\"incomplete\":".to_utf8_buffer())
	check(not target.preview_import(output)["ok"], "partially written portable file rejected")
	var old := CampaignSession.new(world, false, slot("old-exporter"), false)
	old.begin()
	old.execute(command("capture"))
	check(old.export_current(output)["ok"], "historical package can be transferred to a fresh installation")
	var fresh := session("fresh-import")
	var historical := fresh.preview_import(output)
	check(historical["ok"] and fresh.import_save(output, historical["token"], historical["expected_primary"], true)["ok"]
		and fresh.store.primary()["save_version"] == 5 and fresh.state["resources"] == old.state["resources"],
		"fresh installation imports and archives the historical format")


func _rotation_and_clock() -> void:
	var game := session("rotation")
	game.store.clock = func(): return "2027-01-01T02:00:00Z"
	game.begin()
	check(game.backup_current()["ok"], "manual backup creation")
	for day in range(2, 11):
		var date := "2027-01-%02dT02:00:00Z" % day
		game.store.clock = func(): return date
		game.execute(EconomyFixtures.event(day - 1, "ideal"))
	var copies := game.store.backups()
	check(copies.filter(func(c): return c["path"].get_file().begins_with("auto-") or c["path"].ends_with(".bak")).size() == 5, "five verified rotating versions")
	check(copies.filter(func(c): return c["path"].get_file().begins_with("daily-")).size() == 7, "daily history limited to seven dates")
	check(copies.filter(func(c): return c["path"].get_file().begins_with("manual-")).size() == 1, "manual version survives rotation")
	var previous_day: int = game.state["economy"]["day"]
	var resources: Dictionary = game.state["resources"].duplicate()
	game.store.clock = func(): return "2026-07-01T02:00:00Z"
	var primary := game.store.primary()
	var saved := game.store.save(game.state, primary["token"])
	check(saved["ok"] and game.store.primary()["generation"] > primary["generation"], "clock reversal never rewinds slot generations")
	check(game.resume()["ok"] and game.state["economy"]["day"] == previous_day and game.state["resources"] == resources, "clock change never advances timers or earns resources")


func _on_disk_failure() -> void:
	var game := session("fault")
	var fault := FaultStore.new(game.rules, game.store.path)
	game.store = fault
	game.begin()
	var previous := game.state.duplicate(true)
	var hash := FileAccess.get_sha256(fault.path)
	fault.failure = "short-write"
	check(not game.execute(command("capture"))["ok"] and FileAccess.get_sha256(fault.path) == hash
		and game.state == previous and not Array(DirAccess.get_files_at(fault.path.get_base_dir())).any(func(name): return name.ends_with(".tmp")),
		"short write cannot replace the primary and its temporary file is removed")
	fault.failure = "rename"
	check(not game.execute(command("capture"))["ok"] and FileAccess.get_sha256(fault.path) == hash
		and game.state == previous and fault.inspect()["backup"]["ok"], "interrupted final replacement keeps primary, memory and a valid backup")
	fault.failure = ""
	check(game.execute(command("capture"))["ok"], "writes can be retried after a recovered I/O fault")
	var bad := root_path + "/blocked"
	write_bytes(bad, "not a directory".to_utf8_buffer())
	var inaccessible := CampaignSession.new(world, false, bad + "/active.json")
	check(not inaccessible.begin()["ok"] and inaccessible.state.is_empty(), "nonwritable store cannot report success")
	if OS.get_name() == "Linux":
		var restricted := root_path + "/permissions"
		DirAccess.make_dir_absolute(ProjectSettings.globalize_path(restricted))
		var permissions := FileAccess.UNIX_READ_OWNER | FileAccess.UNIX_EXECUTE_OWNER
		var changed := FileAccess.set_unix_permissions(restricted, permissions) == OK
		var denied := CampaignSession.new(world, false, restricted + "/active.json")
		var refused: bool = not denied.begin()["ok"] and denied.state.is_empty()
		FileAccess.set_unix_permissions(restricted, permissions | FileAccess.UNIX_WRITE_OWNER)
		check(changed and refused, "actual denied file permissions do not publish a save")


func _crash() -> void:
	var game := session("process")
	game.begin()
	var original := FileAccess.get_file_as_bytes(game.store.path)
	var output := []
	var exit_code := OS.execute(OS.get_executable_path(), ["--headless", "--path", ProjectSettings.globalize_path("res://"),
		"--script", "tests/test_save_reliability.gd", "--", "crash-writer", game.store.path], output, true)
	var leftover := DirAccess.get_files_at(game.store.path.get_base_dir())
	var reached_rename := false
	for file in leftover:
		if file.begins_with("active.json.") and file.ends_with(".tmp"):
			reached_rename = true
	# Godot's Windows OS.kill calls TerminateProcess with exit status zero.
	# The child can reach a normal exit only through KILL_FALLBACK.
	var killed := exit_code == 0 if OS.get_name() == "Windows" else exit_code != 0 and exit_code != KILL_FALLBACK
	check(killed and not output.is_empty() and String(output[0]).contains(KILL_CHECKPOINT) and reached_rename
		and FileAccess.get_file_as_bytes(game.store.path) == original,
		"killed writer leaves the previous save intact and temporary data ignored (exit %d)" % exit_code)
	var recovered := session("process")
	check(recovered.resume()["ok"] and recovered.execute(command("capture"))["ok"], "fresh process resumes and can commit after crash")


func _crash_child(path: String) -> void:
	var game := CampaignSession.new(world, false, path)
	game.store = FaultStore.new(game.rules, path)
	if game.resume()["ok"]:
		game.store.failure = "kill"
		game.execute(command("capture"))
	quit(KILL_FALLBACK)


func _graceful_exit() -> void:
	var game := session("graceful")
	var output := []
	var exit_code := OS.execute(OS.get_executable_path(), ["--headless", "--path", ProjectSettings.globalize_path("res://"),
		"--script", "tests/test_save_ui.gd", "--", "close-fixture", game.store.path], output, true)
	check(exit_code == 0 and game.resume()["ok"] and game.presentation.get("city") == "kz_pvl_aksu"
		and game.presentation.get("layers", {}).get("grid"), "graceful window close waits for final camera and preferences")


func _concurrent_writes() -> void:
	var game := session("background")
	var fault := FaultStore.new(game.rules, game.store.path)
	game.store = fault
	game.begin()
	var city: Dictionary = world.cities_by_id["kz_pvl_pavlodar"]
	var view := {"camera":{"x":city["position"].x,"y":city["position"].y,"zoom_ratio":2.75,"overview":false},
		"layers":{"grid":true, "roads":false}, "reduced_motion":true, "logistics":true, "quantity":3,
		"city":city["id"], "cell":city["cell_id"]}
	var gate := Semaphore.new()
	fault.gate = gate
	_run_background(game, command("capture"), view)
	check(game.save_in_progress() and not game.execute(command("capture"))["ok"], "second command while writing also cannot spend")
	gate.post()
	while game.save_in_progress():
		await process_frame
	check(immediate_result.get("ok", false) and game.state["holdings"].size() == 6, "background commit posts one change only")
	var reopened := session("background")
	check(reopened.resume()["ok"] and reopened.presentation == view, "camera, zoom, options and purchase mode travel in the save")
	var before: int = reopened.store.primary()["generation"]
	check((await reopened.save_progress(view, self)).get("unchanged", false)
		and reopened.store.primary()["generation"] == before, "identical autosave/manual request avoids writes")
	view = view.duplicate(true)
	view["camera"]["zoom_ratio"] = 3.1
	check((await reopened.save_progress(view, self))["ok"] and reopened.store.primary()["generation"] == before + 1, "changed presentation commits exactly once")


func _run_background(game: CampaignSession, packet: Dictionary, view: Dictionary) -> void:
	immediate_result = await game.execute_background(packet, view, self)


func _full_map() -> void:
	var game := session("whole")
	game.begin()
	var primary := game.store.primary()
	var state := game.state.duplicate(true)
	for day in range(1, 70):
		game.rules.apply_to_snapshot(state, EconomyFixtures.event(day, "ideal"))
		while state["holdings"].size() < 160:
			var plan := game.rules.capture_plan(state, 5, true)
			if not plan["ok"]:
				break
			game.rules.apply_to_snapshot(state, command("capture", {"cells":plan["cells"],"quantity":5,"use_logistics":true}))
	check(state["holdings"].size() == 160, "test developed all 160 territories on approved rules")
	check(game.store.save(state, primary["token"])["ok"], "full province writes using real audited campaign")
	var cold := session("whole")
	check(cold.resume()["ok"] and cold.state == state and cold.state["fortress_records"].size() == 11, "all 160 cells and 11 fortress records survive reload")


func session(name: String) -> CampaignSession:
	return CampaignSession.new(world, false, slot(name))


func slot(name: String) -> String:
	return root_path + "/" + name + "/active.json"


func command(kind: String, fields := {}) -> Dictionary:
	sequence += 1
	var result := {"kind":kind,"id":"stage07-test-%d" % sequence,"at":CampaignSession.now(),"reason":"Save reliability fixture"}
	result.merge(fields)
	return result


func rewrite(path: String, edit: Callable) -> void:
	var envelope: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(path))
	var body: Dictionary = JSON.parse_string(envelope["payload"])
	edit.call(body)
	var payload := JSON.stringify(body)
	write_bytes(path, JSON.stringify({"sha256":payload.sha256_text(), "payload":payload}).to_utf8_buffer())


func write_bytes(path: String, bytes: PackedByteArray) -> void:
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_buffer(bytes)
	file.close()


func check(ok: bool, label: String) -> void:
	checks += 1
	if ok:
		print("PASS ", label)
	else:
		failures += 1
		push_error(label)
