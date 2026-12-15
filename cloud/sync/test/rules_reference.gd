extends SceneTree
## Produces normal campaign documents through the game session, independent of the HTTP verifier.

func _initialize() -> void:
	var args := OS.get_cmdline_user_args()
	var world := WorldDefinition.new()
	assert(world.load_map())
	var examples: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://docs/sync/v1/fixtures.json"))
	var event: Dictionary = CampaignStore._normalize_numbers(examples["rated"])
	event["week_start"] = "2025-01-06"
	for day in range(7):
		event["rating"]["days"][day]["date"] = "2025-01-%02d" % (day + 6)
	var session := CampaignSession.new(world, false, "user://871-reference/active.json", true, true, true, true)
	var genesis := session.prepare_linked_world("00000000-0000-4000-8000-000000000871", event["week_start"])
	assert(genesis["ok"])
	var cases: Dictionary = {"genesis":{"mode":"genesis", "candidate":_doc(genesis, 1), "proposal":{"week_start":event["week_start"]}}}
	session.state = genesis["state"]
	session.weekly = genesis["weekly"]
	_add(cases, session, SyncWire.weekly_command(event, 1), {"kind":"week_close"}, event)
	var offer := session.weekly_quote(5, true)
	assert(offer["ok"])
	_add(cases, session, {"kind":"capture", "id":"00000000-0000-4000-8000-000000000873", "week":1, "quantity":5,
		"use_logistics":true, "revision":offer["revision"], "cells":offer["cells"]},
		{"kind":"capture", "quantity":5, "use_logistics":true})
	var policy := session.rules.economy.registry.get_version(TerritoryCampaign.BALANCE_VERSION)
	var capital := TerritoryCampaign.CAPITAL
	var build := session.rules.construction.quote(session.state, capital, "farm", policy)
	assert(build["ok"])
	_add(cases, session, {"kind":"construction", "id":"probe-farm", "city":capital, "building":"farm",
		"target_level":1, "revision":build["revision"]}, {"kind":"construction","city_id":capital,"building":"farm","target_level":1})
	_add(cases, session, {"kind":"convoy","id":"probe-convoy"}, {"kind":"convoy"})
	var second := session.weekly_quote(5, true)
	_add(cases, session, {"kind":"capture", "id":"probe-second", "week":1, "quantity":5,
		"use_logistics":true, "revision":second["revision"], "cells":second["cells"]}, {"kind":"capture","quantity":5,"use_logistics":true},null,"second_batch")
	var remaining := session.weekly_quote(2, true)
	assert(remaining["ok"] and not session.weekly_quote(3, true)["ok"])
	_add(cases, session, {"kind":"capture", "id":"probe-last-two", "week":1, "quantity":2,
		"use_logistics":true, "revision":remaining["revision"], "cells":remaining["cells"]}, {"kind":"capture","quantity":2,"use_logistics":true},null,"tight_capture")
	var adverse: Dictionary = event.duplicate(true)
	adverse["event_id"] = "00000000-0000-4000-8000-000000000872"
	adverse["week_start"] = "2025-01-13"
	adverse["rating"]["t_bp"] = -8000
	for day in range(7):
		adverse["rating"]["days"][day]["date"] = "2025-01-%02d" % (day+13)
		adverse["rating"]["days"][day]["s_bp"] = -8000
	_add(cases, session, SyncWire.weekly_command(adverse,2), {"kind":"week_close"}, adverse,"territorial_losses")
	var file := FileAccess.open(args[0], FileAccess.WRITE)
	file.store_string(JSON.stringify(cases,"",true,true))
	file.close()
	quit()


func _add(cases: Dictionary, session: CampaignSession, action: Dictionary, intent: Dictionary, event: Variant = null, name := "") -> void:
	var previous := _doc({"state":session.state,"weekly":session.weekly},cases.size())
	var next := session.prepare_linked_operation(action)
	assert(next["ok"],str(next))
	cases[action["kind"] if name.is_empty() else name] = {"mode":"operation","previous":previous,"candidate":_doc(next,cases.size()+1),
		"proposal":{"operation_id":action["id"],"kind":action["kind"],"intent":intent},"event":event}
	session.state = next["state"]
	session.weekly = next["weekly"]


func _doc(result: Dictionary, generation: int) -> Dictionary:
	return SaveDocument.create(result["state"],{},SaveDocument.empty_external(),"2027-01-04T00:00:00Z",generation,result["weekly"])
