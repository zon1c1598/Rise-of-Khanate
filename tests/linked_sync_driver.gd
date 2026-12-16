extends SceneTree
## Drives the real linked atlas and captures its rendered viewport for the local E2E.

var _dir := ""
var _atlas: Node


func _initialize() -> void:
	for arg: String in OS.get_cmdline_user_args():
		if arg.begins_with("--driver="):
			_dir = arg.trim_prefix("--driver=")
	_run.call_deferred()


func _run() -> void:
	if _dir.is_empty() or change_scene_to_file("res://scenes/atlas_sync.tscn") != OK:
		quit(1)
		return
	await scene_changed
	_atlas = current_scene
	while not _atlas._init_finished:
		await process_frame
	var sequence := 1
	while true:
		var path := _dir.path_join("request-%d.json" % sequence)
		while not FileAccess.file_exists(path):
			await create_timer(0.1).timeout
		var request: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(path))
		var data: Dictionary = await _act(request)
		var response := _dir.path_join("response-%d.json" % sequence)
		var file := FileAccess.open(response + ".tmp", FileAccess.WRITE)
		file.store_string(JSON.stringify(data))
		file.close()
		DirAccess.rename_absolute(response + ".tmp", response)
		if request["action"] == "quit":
			quit()
			return
		sequence += 1


func _act(request: Dictionary) -> Dictionary:
	var sync: LinkedCampaign = _atlas.sync
	var session: CampaignSession = _atlas.session
	var details := {}
	match request["action"]:
		"key_check":
			var keys := await sync.transport.raw("/v1/keys")
			details["http"] = keys.get("status")
			details["request_result"] = keys.get("result")
			details["origin"] = sync.transport.origin
			details["cert_configured"] = sync.transport.local_tls != null
			details["key_matches"] = keys.get("body", {}).get("keys", []).any(
				func(key): return SyncWire.valid_key(key, sync.authority.pinned_key))
		"pair":
			await _atlas._pair()
			details["code"] = sync.transport.pairing.get("user_code", "")
			details["qr"] = _atlas.qr.texture != null
		"enroll":
			_atlas.first_monday.text = request["monday"]
			await _atlas._enroll()
		"sync":
			await _atlas._synchronize()
		"fill_read_quota":
			for count in range(int(request.get("requests", 150))):
				var reply := await sync.transport.game("/head")
				details["http"] = reply["status"]
				if reply["status"] == 429:
					details["history_http"] = (await sync.transport.game("/history?limit=8&after=-1"))["status"]
					var now := int(Time.get_unix_time_from_system())
					details["retry_at"] = (now - now % 60 + 60) * 1000
				if reply["status"] != 200:
					break
		"recovery":
			for slot in range(2):
				var path := CompactLinkedCampaign.RECOVERY + str(slot)
				var data := LinkedCampaign._read_json(path + ".json")
				var index := int(data.get("receipt", {}).get("sequence", -1))
				if index > int(details.get("recovery_sequence", -1)):
					details["recovery_sequence"] = index
					details["recovery_path"] = ProjectSettings.globalize_path(path + ".json")
			details["retry_at"] = int(sync.transport._retry.get("read", 0)) * 1000
		"refresh":
			var renewed := await sync.transport.renew_access()
			details["refreshed"] = renewed["status"] == 200
		"capture":
			_atlas.hud.menu_overlay.hide()
			_atlas._set_quantity(request["quantity"])
			details["quote"] = _atlas.expansion_plan.get("ok", false)
			_atlas._expand()
			await _after_action()
		"build":
			_atlas.hud.menu_overlay.hide()
			var offer := session.rules.construction.quote(session.state, TerritoryCampaign.CAPITAL, "farm",
				session.rules.economy.registry.get_version(TerritoryCampaign.BALANCE_VERSION))
			# Configurations and revisions come from the same HUD offer used by a click.
			_atlas._open_construction()
			await _atlas._purchase_building(offer)
			details["quote"] = offer.get("ok", false)
			_atlas.hud.construction_panel.hide()
			await _after_action()
		"convoy":
			_atlas.hud.menu_overlay.hide()
			_atlas._on_economy_intent("convoy", {})
			await _after_action()
		"checkpoint":
			await _atlas._checkpoint()
		"stale_quote":
			var quote := session.weekly_quote(1, false)
			var result := await sync.perform({"kind":"capture", "quantity":1, "week":quote["week"], "cells":quote["cells"],
				"revision":quote["revision"] - 1, "use_logistics":false}, session.presentation)
			details["accepted"] = result["ok"]
		"disconnect":
			await _atlas._disconnect()
		"map":
			while _atlas._summary_week > 0:
				_atlas._dismiss_summary()
			if is_instance_valid(_atlas._chronicle):
				_atlas._close_weekly_chronicle()
			_atlas.hud.menu_overlay.hide()
		"chronicle":
			_atlas.hud.menu_overlay.hide()
			_atlas._on_menu_action(&"chronicle")
			_atlas._chronicle.show_tab(1)
		"chart":
			_atlas._chronicle.show_tab(3)
		"menu":
			_atlas._open_menu()
		"report":
			_atlas._show_full_report()
		"shot":
			await process_frame
			await RenderingServer.frame_post_draw
			var image := root.get_texture().get_image()
			details["shot"] = [image.get_width(), image.get_height()]
			details["shot_ok"] = image.save_png(request["path"]) == OK
	var state := session.state
	var weekly := session.weekly
	var holdings: Array = state.get("holdings", [])
	var fortresses: Array[String] = []
	for city: Dictionary in _atlas.world.cities:
		if city["cell_id"] in holdings:
			fortresses.append(city["id"])
	var reports: Array = weekly.get("archive", [])
	var compact := sync is CompactLinkedCampaign
	return details.merged({"linked":not sync.authority.refresh.is_empty(), "online":sync.online, "busy":sync.busy or _atlas.ui_busy,
		"message":sync.status, "pending":FileAccess.file_exists(CompactLinkedCampaign.JOURNAL_V2 if compact else LinkedCampaign.JOURNAL),
		"hash":sync.active.get("checkpoint_sha256", ""), "slot":ProjectSettings.globalize_path(session.store.path),
		"head":sync.active.get("commit_id", ""), "sequence":(sync as CompactLinkedCampaign)._receipt.get("sequence", -1) if compact else -1,
		"weeks":reports.size(), "holdings":holdings.size(), "resources":state.get("resources", {}),
		"summary_week":_atlas._summary_week,
		"fortresses":fortresses, "generation":sync.generation,
		"quota":weekly.get("snapshot", {}).get("limits", {}).get("remaining", 0),
		"archive":reports.map(func(row: Dictionary) -> Dictionary:
			return {"week":row["week"], "status":row["status"], "start":row["start"], "end":row["end"],
				"lost":row["lost_cells"], "granted":row["quota_granted"]})})


func _after_action() -> void:
	await create_timer(0.25).timeout
	while _atlas._input_locked or _atlas.sync.busy:
		await process_frame
