extends SceneTree
## Generate the compact outcome of every accepted operation using the Godot rules.
## The fixture owns its mutable state, so it can skip transactional deep copies of history.
const TYPES := ["palace", "farm", "market", "barracks", "walls", "stable"]


func _initialize() -> void:
	var file := FileAccess.open(OS.get_cmdline_user_args()[0], FileAccess.WRITE)
	var world := WorldDefinition.new()
	assert(world.load_map())
	for profile in 4:
		_profile(file, world, profile, 520 if profile == 0 else 260)
	file.close()
	quit()


func _profile(file: FileAccess, world: WorldDefinition, profile: int, weeks: int) -> void:
	var session := CampaignSession.new(world, false, "user://compact-parity/unused.json", true,true,true,true)
	var world_id := "00000000-0000-4000-9000-%012d" % (profile + 500)
	var founded := session.prepare_linked_world(world_id,"2015-01-05","2015-01-01T00:00:00Z")
	assert(founded["ok"])
	var position := WeeklyArchive.snapshot(founded["state"],founded["weekly"])
	var engine := session.weekly_engine
	var policy := engine._policy
	var rng := RandomNumberGenerator.new()
	rng.seed = 870110 + profile
	file.store_line(JSON.stringify({"profile":profile,"world":world_id,"first_day":position["first_day"],
		"state":CompactJournal.projection(position["campaign"],position)},"",true,true))
	for week in range(1,weeks+1):
		var first: int = position["first_day"]+(week-1)*7
		var epoch := week % 26
		var ordinal := week * 100
		var status := "frozen" if epoch in [13,14] else "rated"
		var score := rng.randi_range(8600,10000)
		if not epoch in [0,1,2,3,4] and week % (9+profile) == 0:
			score = -rng.randi_range(2500,10000)
		var days: Array[Dictionary] = []
		for offset in 7:
			var row := {"date":WeeklyModel.date(first+offset),"mode":"ordinary","s_bp":score}
			if offset == 2 and week % 9 == 1 and status == "rated":
				row["mode"] = "flex_neutral"
				row.erase("s_bp")
			days.append(row)
		var event := {"event_id":_id(profile,ordinal),"week_start":WeeklyModel.date(first),"status":status}
		if status == "rated":
			event["rating"] = {"days":days,"t_bp":score,"valid_sets":WeeklyModel.GROUP_PLAN,
				"cardio_credited":week % 2 == 0,"nutrition_threshold_exceeded":epoch == 10}
		_emit(file,engine,position,SyncWire.weekly_command(event,week),{"kind":"week_close"},event)
		if status == "frozen":
			continue
		if week <= 170:
			var building: String = TYPES[(week-1)%TYPES.size()]
			var city := "kz_pvl_aksu" if week in [22,34] and building != "palace" else TerritoryCampaign.CAPITAL
			var q := engine._territory.construction.quote(position["campaign"],city,building,policy)
			if q.get("ok",false):
				var build := {"kind":"construction","id":_id(profile,ordinal+1),"week":week,"city":city,
					"building":building,"target_level":q["level"]+1,"revision":q["revision"]}
				_emit(file,engine,position,build,{"kind":"construction","city_id":city,"building":building,"target_level":build["target_level"]})
		for part in 4:
			var quantity := 1+ rng.randi_range(0,4)
			var logistics := part % 2 == 0
			var offer := engine.purchase_quote(position,quantity,logistics)
			if not offer["ok"]:
				continue
			var action := {"kind":"capture","id":_id(profile,ordinal+5+part),"week":week,
				"quantity":quantity,"use_logistics":logistics,"revision":offer["revision"],"cells":offer["cells"]}
			_emit(file,engine,position,action,{"kind":"capture","quantity":quantity,"use_logistics":logistics})
		# The weekly economy permits one convoy if balances and capacity allow it.
		var state: Dictionary = position["campaign"]
		var effects := engine._territory.construction.effects(state)
		var cost := engine._book.convoy_delta(policy,effects)
		if week % 3 == 0 and engine._book.affordable(state["resources"],cost).is_empty() \
				and state["resources"]["logistics"]+cost["logistics"] <= engine._book.caps(state)["logistics"]:
			_emit(file,engine,position,{"kind":"convoy","id":_id(profile,ordinal+12),"week":week},{"kind":"convoy"})


func _emit(file: FileAccess, engine: WeeklyCampaign, position: Dictionary, action: Dictionary, intent: Dictionary, event: Variant = null) -> void:
	var previous := int(position["campaign"]["economy"]["ledger"].size())
	var error := engine._close(position,action) if action["kind"] == "week_close" else engine._operation(position,action)
	assert(error.is_empty(),str(error,action))
	var state: Dictionary = position["campaign"]
	var ledger: Array = []
	for row: Dictionary in state["economy"]["ledger"].slice(previous):
		var summary := {"kind":row["kind"],"delta":row["delta"],"balance":row["balance"],"overflow":row["overflow"]}
		if row.has("pricing"):
			summary["pricing"] = row["pricing"]
		ledger.append(summary)
	var report: Dictionary = position["reports"].back()
	file.store_line(JSON.stringify({"id":action["id"],"intent":intent,"event":event,"action":action,
		"state":CompactJournal.projection(state,position),"ledger":ledger,"report":report},"",true,true))


func _id(profile: int, ordinal: int) -> String:
	return "00000000-0000-4000-8%03d-%012d" % [profile,ordinal]
