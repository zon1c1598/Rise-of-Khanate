class_name CompactJournal
extends RefCounted
## The caller authenticates each receipt. This class checks the exact record digest
## and applies accepted commands to a private Godot session before any disk write.

var session: CampaignSession
var receipt: Dictionary = {}
var base_head := ""


func _init(target: CampaignSession, starting_receipt := {}) -> void:
	session = CampaignSession.new(target.rules.world, false, target.store.path, true, true, true, true)
	receipt = starting_receipt
	base_head = str(starting_receipt.get("head", ""))
	if not receipt.is_empty():
		session.state = target.state
		session.weekly = target.weekly


func replay(entry: Dictionary) -> Dictionary:
	var proof: Variant = entry.get("receipt")
	var raw: Variant = entry.get("record_json")
	if not SyncWire.valid_compact_receipt(proof) or not raw is String or raw.sha256_text() != proof["record_sha256"]:
		return {}
	if proof["sequence"] != (0 if receipt.is_empty() else receipt["sequence"] + 1) \
			or proof["parent_head"] != receipt.get("head"):
		return {}
	if not receipt.is_empty() and (proof["world_id"] != receipt["world_id"] or proof["account_ref"] != receipt["account_ref"]):
		return {}
	var record: Variant = CampaignStore._normalize_numbers(JSON.parse_string(raw))
	if not record is Dictionary or record.get("version") != 2 \
			or record.get("rules") != "weekly1/economy8/construction2/" + str(session.rules.world.manifest["map_version"]) \
			or record.get("world_id") != proof["world_id"] \
			or record.get("account") != proof["account_ref"] or record.get("sequence") != proof["sequence"] \
			or record.get("parent_head") != proof["parent_head"] or record.get("request_id") != proof["request_id"] \
			or record.get("operation_id") != proof["operation_id"]:
		return {}
	var result: Dictionary
	if receipt.is_empty():
		if record.get("kind") != "genesis" or not SyncWire.monday(record.get("first_week")) \
				or not TerritoryCampaign.valid_date(record.get("created_at")):
			return {}
		result = session.prepare_linked_world(record["world_id"], record["first_week"], record["created_at"])
	else:
		var action: Variant = record.get("action")
		if not action is Dictionary or action.get("id") != proof["operation_id"] or action.get("kind") != record.get("kind"):
			return {}
		result = session.prepare_linked_operation(action)
	if not result.get("ok", false):
		return {}
	session.state = result["state"]
	session.weekly = result["weekly"]
	receipt = proof
	return result


func save(target: CampaignSession, view: Dictionary) -> Dictionary:
	if receipt.is_empty():
		return {"ok":false}
	var previous: Dictionary = target.store.primary()
	var generation := maxi(int(previous.get("generation", 0)) + 1, int(receipt["sequence"]) + 1)
	var body := SaveDocument.create(session.state, view, SaveDocument.empty_external(),
		CampaignSession.now(), generation, session.weekly)
	var payload := JSON.stringify(body, "", true, true)
	return target.install_linked_checkpoint(JSON.stringify({"sha256":payload.sha256_text(),"payload":payload}),
		CampaignStore._file_token(target.store.path))


func matches_state(raw: Variant) -> bool:
	if not raw is String or receipt.is_empty() or raw.sha256_text() != receipt["state_sha256"]:
		return false
	var expected: Variant = CampaignStore._normalize_numbers(JSON.parse_string(raw))
	return expected is Dictionary and WeeklyArchive.same_record(projection(session.state, session.weekly["snapshot"]), expected)


static func projection(state: Dictionary, w: Dictionary) -> Dictionary:
	var order: Array = []
	for event: Dictionary in state["history"]:
		match event["kind"]:
			"captured":
				for id in event["cells"]:
					if id not in order:
						order.append(id)
			"retreated":
				for id in event["cells"]:
					order.erase(id)
	return {"holdings":state["holdings"],"lost":state["lost"],"ever":state["ever_owned"],"order":order,
		"historical":state["historical_max"],"first":state["fortress_records"],"resources":state["resources"],
		"warehouse":state["balance"]["warehouse"],"wall":state["balance"]["wall_remainder"],
		"buildings":state["construction"]["buildings"],"gameDay":state["economy"]["day"],
		"convoy":state["economy"]["convoy_week"],"revision":state["operation_ids"].size(),
		"lastWeek":w["last_week"],"firstDay":w["first_day"],"originalDay":w["original_game_day"],
		"limits":w["limits"],"flex":w["flex"],"freeze":w["freeze"],"evaluated":w["evaluated"],
		"status":null if w["reports"].is_empty() else w["reports"].back()["status"]}
