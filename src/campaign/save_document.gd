class_name SaveDocument
extends RefCounted
## The storage schema evolves independently of the replayed campaign rules.

const VERSION := 5
const WEEKLY_VERSION := 6
const GAME_VERSION := "0.7.0"
const LAYERS := ["water", "roads", "settlements", "boundary", "start", "order", "grid"]
const EVENT_KINDS := ["training", "nutrition", "reward"]


static func create(campaign: Dictionary, presentation: Dictionary, external: Dictionary,
		updated_at: String, generation: int, weekly := {}) -> Dictionary:
	var document := {
		"save_version": VERSION, "game_version": GAME_VERSION,
		"world_id": campaign["campaign_id"], "created_at": campaign["created_at"],
		"updated_at": updated_at, "generation": generation, "campaign": campaign,
		"presentation": presentation, "external": external,
	}
	if not weekly.is_empty():
		document["save_version"] = WEEKLY_VERSION
		document["weekly"] = weekly
	return document


static func empty_external() -> Dictionary:
	return {"receipts": {}, "last_success_at": "", "cursor": ""}


static func valid(doc: Dictionary, world: WorldDefinition) -> bool:
	var campaign: Variant = doc.get("campaign")
	var version: Variant = doc.get("save_version")
	if not campaign is Dictionary or version not in [VERSION, WEEKLY_VERSION]:
		return false
	if (version == WEEKLY_VERSION and not WeeklyArchive.shape(doc.get("weekly"))) \
			or (version == VERSION and doc.has("weekly")):
		return false
	var game_version: Variant = doc.get("game_version")
	return game_version is String and game_version.length() in range(1, 41) \
		and doc.get("world_id") == campaign.get("campaign_id") \
		and doc.get("created_at") == campaign.get("created_at") \
		and valid_date(doc.get("created_at")) and valid_date(doc.get("updated_at")) \
		and TerritoryCampaign.bounded_integer(doc.get("generation"), 1, 9_000_000_000) \
		and valid_presentation(doc.get("presentation"), world) \
		and valid_external(doc.get("external"), campaign)


static func valid_presentation(view: Variant, world: WorldDefinition) -> bool:
	if not view is Dictionary:
		return false
	if view.is_empty():
		return true
	var camera: Variant = view.get("camera")
	if not camera is Dictionary or not camera.get("overview") is bool:
		return false
	var bounds := world.bounds.grow(650.0)
	if not _number_between(camera.get("x"), bounds.position.x, bounds.end.x) \
			or not _number_between(camera.get("y"), bounds.position.y, bounds.end.y) \
			or not _number_between(camera.get("zoom_ratio"), 0.75, 100.0):
		return false
	var layers: Variant = view.get("layers")
	if not layers is Dictionary or layers.size() > LAYERS.size():
		return false
	for key in layers:
		if key not in LAYERS or not layers[key] is bool:
			return false
	var city: Variant = view.get("city")
	var cell: Variant = view.get("cell")
	if not city is String or not cell is String:
		return false
	if not cell.is_empty() and not world.cells_by_id.has(cell):
		return false
	if not city.is_empty() and (not world.cities_by_id.has(city) or world.cities_by_id[city]["cell_id"] != cell):
		return false
	return view.get("reduced_motion") is bool and view.get("logistics") is bool \
		and TerritoryCampaign.bounded_integer(view.get("quantity"), 1, TerritoryCampaign.MAX_BATCH)


static func valid_external(external: Variant, campaign: Dictionary) -> bool:
	if not external is Dictionary or not external.get("receipts") is Dictionary:
		return false
	var cursor: Variant = external.get("cursor")
	var last: Variant = external.get("last_success_at")
	var operations: Variant = campaign.get("operation_ids")
	if not cursor is String or cursor.length() > 512 or (last != "" and not valid_date(last)) or not operations is Dictionary:
		return false
	var receipts: Dictionary = external["receipts"]
	for id in receipts:
		var receipt: Variant = receipts[id]
		if not TerritoryCampaign.valid_id(id) or not receipt is Dictionary or receipt.get("kind") not in EVENT_KINDS \
				or not valid_date(receipt.get("received_at")) or not receipt.get("operation_id") is String \
				or not operations.has(receipt["operation_id"]):
			return false
	return true


static func add_receipt(external: Dictionary, event_id: String, kind: String,
		operation_id: String, received_at: String, campaign: Dictionary) -> Dictionary:
	if not TerritoryCampaign.valid_id(event_id) or kind not in EVENT_KINDS or not valid_date(received_at) \
			or not campaign["operation_ids"].has(operation_id) or external["receipts"].has(event_id):
		return {}
	var result := external.duplicate(true)
	result["receipts"][event_id] = {"kind": kind, "operation_id": operation_id, "received_at": received_at}
	return result


static func valid_date(value: Variant) -> bool:
	if not value is String or value.length() != 20 or not value.ends_with("Z"):
		return false
	for index in value.length():
		if index in [4, 7, 10, 13, 16, 19]:
			if value[index] != {4:"-", 7:"-", 10:"T", 13:":", 16:":", 19:"Z"}[index]:
				return false
		elif not value[index].is_valid_int():
			return false
	var year := int(value.substr(0, 4))
	var month := int(value.substr(5, 2))
	var day := int(value.substr(8, 2))
	if year < 1970 or month < 1 or month > 12 or int(value.substr(11, 2)) > 23 \
			or int(value.substr(14, 2)) > 59 or int(value.substr(17, 2)) > 59:
		return false
	var days := [31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
	if month == 2 and year % 4 == 0 and (year % 100 != 0 or year % 400 == 0):
		days[1] = 29
	return day >= 1 and day <= days[month - 1]


static func _number_between(value: Variant, minimum: float, maximum: float) -> bool:
	return (value is float or value is int) and is_finite(float(value)) and value >= minimum and value <= maximum
