extends SceneTree


func _initialize() -> void:
	var args := OS.get_cmdline_user_args()
	var world := WorldDefinition.new()
	assert(world.load_map())
	var save_path := args[1]
	var target := CampaignSession.new(world,false,save_path,true,true,true,true)
	var data: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(args[0]))
	var replay := CompactJournal.new(target)
	var corrupt: Dictionary = data["items"][0].duplicate(true)
	corrupt["record_json"] += " "
	assert(replay.replay(corrupt).is_empty())
	# Node authenticates these exact receipts before writing the transcript.
	for entry: Dictionary in data["items"]:
		assert(not replay.replay(entry).is_empty(), str(entry.get("receipt",{})))
	assert(replay.matches_state(data["state_json"]))
	assert(replay.save(target,{})["ok"])
	var restarted := CampaignSession.new(world,false,save_path,true,true,true,true)
	assert(restarted.resume()["ok"])
	assert(WeeklyArchive.same_record(restarted.state,target.state))
	assert(WeeklyArchive.same_record(restarted.weekly,target.weekly))
	assert(restarted.weekly["actions"].size() == data["items"].size()-1)
	print("Compact transcript and v6 restart | ",data["items"].size()," signed entries, full history restored")
	quit()
