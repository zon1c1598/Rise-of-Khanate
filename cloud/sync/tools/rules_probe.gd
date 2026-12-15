extends SceneTree
## Runs only inside the verifier process, with trusted project resources and private input paths.

func _initialize() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() != 2:
		quit(2)
		return
	var packet: Variant = CampaignStore._normalize_numbers(JSON.parse_string(FileAccess.get_file_as_string(args[0])))
	var output := FileAccess.open(args[1], FileAccess.WRITE)
	if output == null:
		quit(2)
		return
	output.store_string(JSON.stringify({"valid": packet is Dictionary and _verify(packet)}))
	output.close()
	quit()


func _verify(packet: Dictionary) -> bool:
	var world := WorldDefinition.new()
	if not world.load_map():
		return false
	var rules := TerritoryCampaign.new()
	rules.configure(world)
	var engine := WeeklyCampaign.new(world)
	var candidate: Variant = packet.get("candidate")
	if not candidate is Dictionary or candidate.get("save_version") != 6 or not SaveDocument.valid(candidate, world):
		return false
	var campaign: Dictionary = candidate["campaign"]
	var weekly: Dictionary = candidate["weekly"]
	var proposal: Dictionary = packet.get("proposal", {})
	if packet.get("mode") == "genesis":
		return weekly["monday"] == proposal.get("week_start") and weekly["actions"].is_empty() \
			and rules.connected_to_core(campaign) and campaign.get("holdings", []).size() == WeeklyModel.CORE \
			and campaign.get("balance", {}).get("fresh", false) and campaign.get("history", []).size() == 1 \
			and campaign.get("settings", {}).get("capture_power_cost") == TerritoryCampaign.DEFAULT_COST \
			and campaign.get("operation_ids", {}).is_empty() and campaign.get("economy", {}).get("commands", [null]).is_empty() \
			and not WeeklyArchive.replay(engine, campaign, weekly).is_empty()
	var previous: Variant = packet.get("previous")
	if not previous is Dictionary or previous.get("save_version") != 6 or not SaveDocument.valid(previous, world):
		return false
	var parent := WeeklyArchive.replay(engine, previous["campaign"], previous["weekly"])
	if parent.is_empty() or previous["world_id"] != candidate["world_id"] or weekly["actions"].is_empty():
		return false
	var snapshot := WeeklyArchive.snapshot(parent["state"], parent["weekly"])
	var action: Variant = weekly["actions"].back()
	if not action is Dictionary or action.get("id") != proposal.get("operation_id") or action.get("kind") != proposal.get("kind"):
		return false
	var expected_week: int = snapshot["last_week"] + (1 if action["kind"] == "week_close" else 0)
	if action.get("week") != expected_week:
		return false
	if action["kind"] == "week_close":
		var event: Variant = packet.get("event")
		if not event is Dictionary or event.get("status") not in ["rated", "frozen"] \
				or not WeeklyArchive.same_record(SyncWire.weekly_command(event, expected_week), action):
			return false
	else:
		var intent: Dictionary = proposal.get("intent", {})
		match action["kind"]:
			"capture":
				if action.get("quantity") != intent.get("quantity") or action.get("use_logistics") != intent.get("use_logistics"):
					return false
			"construction":
				if action.get("city") != intent.get("city_id") or action.get("building") != intent.get("building") or action.get("target_level") != intent.get("target_level"):
					return false
			"convoy":
				pass
			_:
				return false
	var result := engine.apply(snapshot, action)
	return result["ok"] and rules.connected_to_core(result["snapshot"]["campaign"]) \
		and WeeklyArchive.same_record(result["snapshot"]["campaign"], campaign) \
		and WeeklyArchive.same_record(WeeklyArchive.append(parent["weekly"], result["snapshot"], action), weekly)
