extends SceneTree
## Measures cold validation and view writes with persisted campaign histories.

var world := WorldDefinition.new()
var sampling := false
var longest_frame_ms := 0
var last_frame := 0
var frames := 0
var write_result := {}


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	if not world.load_map():
		quit(1)
		return
	var folder := "user://bench_stage07_" + CampaignSession.new_id()
	var campaign := CampaignSession.new(world, false, folder + "/seed.json")
	var state := campaign.rules.upgrade_economy(campaign.rules.found("bench-stage07", EconomyFixtures.date_for(1), 20, false))
	campaign.rules.construction.activate(state)
	campaign.rules.activate_balance(state, TerritoryCampaign.BALANCE_VERSION, true)
	var city: Dictionary = world.cities_by_id[TerritoryCampaign.CAPITAL]
	process_frame.connect(_frame_sample)
	for day in range(1, 1826):
		var action := EconomyFixtures.event(day, "stable")
		if not campaign.rules.apply_to_snapshot(state, action)["ok"]:
			quit(1)
			return
		if day % 7 == 0:
			var plan := campaign.rules.capture_plan(state, 5, true)
			if plan["ok"]:
				campaign.rules.apply_to_snapshot(state, _order("capture", day, {"quantity":5,"cells":plan["cells"],"use_logistics":true}))
		if day % 21 == 0:
			campaign.rules.apply_to_snapshot(state, _order("retreat", day, {"quantity":3}))
		if day in [365, 1825]:
			var slot := folder + "/%d.json" % day
			if not CampaignStore.new(campaign.rules, slot).save(state, "")["ok"]:
				quit(1)
				return
			var opened := CampaignSession.new(world, false, slot)
			var start := Time.get_ticks_msec()
			if not opened.resume()["ok"] or opened.state != state:
				quit(1)
				return
			var load_ms := Time.get_ticks_msec() - start
			var view := {"camera":{"x":city["position"].x,"y":city["position"].y,"zoom_ratio":2.75,"overview":false},
				"layers":{"grid":false}, "reduced_motion":true, "quantity":1,"logistics":false,
				"city":city["id"],"cell":city["cell_id"]}
			var timings: Array[int] = []
			var frame_gaps: Array[int] = []
			var frame_counts: Array[int] = []
			for index in 5:
				await process_frame
				view = view.duplicate(true)
				view["camera"]["zoom_ratio"] += 0.1
				start = Time.get_ticks_msec()
				frames = 0
				longest_frame_ms = 0
				last_frame = start
				sampling = true
				_write(opened, view)
				while opened.save_in_progress():
					await process_frame
				sampling = false
				if not write_result["ok"]:
					quit(1)
					return
				timings.append(Time.get_ticks_msec() - start)
				frame_gaps.append(longest_frame_ms)
				frame_counts.append(frames)
			timings.sort()
			var file := FileAccess.open(slot, FileAccess.READ)
			print("SAVE_BENCH days=%d rows=%d bytes=%d cold_ms=%d write_ms=%s max_frame_ms=%d min_frames=%d" % [
				day,state["economy"]["ledger"].size(),file.get_length(),load_ms,timings,frame_gaps.max(),frame_counts.min()])
	quit(0)


func _order(kind: String, day: int, fields: Dictionary) -> Dictionary:
	var record := {"kind":kind,"id":"bench-save-%s-%d" % [kind,day],"at":EconomyFixtures.date_for(day),"reason":"Bench fixture"}
	record.merge(fields)
	return record


func _write(opened: CampaignSession, view: Dictionary) -> void:
	write_result = await opened.save_progress(view, self)


func _frame_sample() -> void:
	if sampling:
		var timestamp := Time.get_ticks_msec()
		longest_frame_ms = maxi(longest_frame_ms, timestamp - last_frame)
		last_frame = timestamp
		frames += 1
