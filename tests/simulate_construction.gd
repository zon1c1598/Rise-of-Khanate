extends SceneTree

const CAP := TerritoryCampaign.CAPITAL
const SUB := "kz_pvl_atameken"
const HORIZONS := [30, 60, 90, 365]
const PLANS := {
	"base": [], "rush": [], "barracks": ["barracks"], "economy": ["farm","market","stable"],
	"defense": ["walls"], "balanced": ["farm","barracks","market","walls","stable"],
	"recapture": [], "hoard": [], "pause": [],
}
var map := WorldDefinition.new()
var serial := 0
var invalid := 0


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	if not map.load_map():
		quit(1)
		return
	var results := {}
	for plan: String in PLANS:
		results[plan] = simulate(plan)
		print("SIM ", plan, ": ", results[plan]["finish"], " days")
	var args := OS.get_cmdline_user_args()
	if not args.is_empty():
		var file := FileAccess.open(args[0], FileAccess.WRITE)
		file.store_string(JSON.stringify(results, "\t") + "\n")
	print("Construction simulations | %d strategies | %d invariant violations" % [results.size(), invalid])
	quit(0 if invalid == 0 else 1)


func simulate(plan: String) -> Dictionary:
	var game := CampaignSession.new(map, true, CampaignStore.PATH, true, true, false)
	game.begin()
	var done := 0
	var losses := 0
	var recovered := 0
	var power := 0
	var gold := 0
	var snapshots := []
	var returned_level := 0
	for day in range(1, 366):
		if plan != "pause":
			var result := game.execute(EconomyFixtures.event(day, "stable"))
			invalid += int(not result["ok"])
			var preferred: Array = PLANS[plan]
			if not preferred.is_empty():
				# Alternate priorities within a strategy and raise the palace between upgrades.
				var type: String = preferred[(day - 1) % preferred.size()]
				var offer := game.rules.construction.quote(game.state, CAP, type)
				if offer["code"] == "palace":
					offer = game.rules.construction.quote(game.state, CAP, "palace")
				if offer["ok"]:
					gold += buy(game, offer, day)
			if plan == "recapture":
				if day == 1:
					power += game.rules.capture_plan(game.state, 1)["cost"]
					invalid += int(not game.execute(command("capture", day))["ok"])
					gold += buy(game, game.rules.construction.quote(game.state, SUB, "farm"), day)
				elif day == 10:
					var loss := game.execute(command("retreat", day))
					invalid += int(not loss["ok"])
					losses += loss.get("cells", []).size()
				elif day == 11:
					power += game.rules.capture_plan(game.state, 1)["cost"]
					var gain := game.execute(command("capture", day))
					invalid += int(not gain["ok"])
					recovered += gain.get("cells", []).size()
					returned_level = game.rules.construction.level(game.state, SUB, "farm")
			elif day in [35, 70] and plan not in ["rush", "hoard"]:
				var loss := game.execute(command("retreat", day, {"quantity": 3}))
				invalid += int(not loss["ok"])
				losses += loss.get("cells", []).size()
			if plan != "hoard" and (plan != "recapture" or day > 11):
				var use_logistics := true
				for batch in range(5, 0, -1):
					var offer := game.rules.capture_plan(game.state, batch, use_logistics)
					while offer["ok"]:
						var gain := game.execute(command("capture", day, {"quantity": batch,"use_logistics": use_logistics}))
						if not gain["ok"]:
							invalid += 1
							break
						power += offer["cost"]
						if not done and game.state["holdings"].size() == 160:
							done = day
						offer = game.rules.capture_plan(game.state, batch, use_logistics)
					if game.state["holdings"].size() == 160:
						break
		if day in HORIZONS:
			var rows: Dictionary = game.state["construction"]["buildings"]
			snapshots.append({"day":day,"holdings":game.state["holdings"].size(),"resources":game.state["resources"].duplicate(),
				"gold_spent":gold,"power_spent":power,"losses":losses,"buildings":rows.size()})
		if not game.rules.connected_to_core(game.state):
			invalid += 1
	invalid += int(not game.rules.validate(game.state, true))
	return {"finish": done, "recaptured": recovered, "returned_level": returned_level, "snapshots": snapshots}


func buy(game: CampaignSession, offer: Dictionary, day: int) -> int:
	if not offer["ok"]:
		invalid += 1
		return 0
	var result := game.execute(command("construction", day, {"city":offer["city"],"building":offer["building"],
		"revision":offer["revision"],"target_level":offer["level"] + 1}))
	invalid += int(not result["ok"])
	return offer["gold"] if result["ok"] else 0


func command(kind: String, day: int, fields := {}) -> Dictionary:
	serial += 1
	var event := {"id":"construction-sim-%d" % serial,"kind":kind,"at":EconomyFixtures.date_for(day),"reason":"Синтетическая симуляция"}
	event.merge(fields)
	return event
