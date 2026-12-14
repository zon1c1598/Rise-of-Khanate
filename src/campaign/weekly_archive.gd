class_name WeeklyArchive
extends RefCounted
## The persisted weekly journal is replayable from a validated balance-D checkpoint.

const FORMAT := 1
const RESOURCE_COLUMNS := ["start", "earned", "passive", "building", "capture", "damage", "other", "overflow", "end"]


static func open(engine: WeeklyCampaign, base: Dictionary, monday: String) -> Dictionary:
	var snapshot := engine.open(base, monday)
	if snapshot.is_empty():
		return {}
	snapshot.erase("campaign")
	return {"version": FORMAT, "base": base, "monday": monday, "snapshot": snapshot,
		"actions": [], "archive": []}


static func snapshot(campaign: Dictionary, weekly: Dictionary) -> Dictionary:
	var result: Dictionary = weekly["snapshot"].duplicate()
	result["campaign"] = campaign
	return result


static func append(weekly: Dictionary, candidate: Dictionary, action: Dictionary) -> Dictionary:
	var result := weekly.duplicate()
	result["snapshot"] = candidate.duplicate()
	result["snapshot"].erase("campaign")
	result["actions"] = weekly["actions"].duplicate()
	result["actions"].append(action.duplicate(true))
	var reports: Array = weekly["archive"].duplicate()
	record_report(reports, candidate, action["kind"] == "week_close")
	result["archive"] = reports
	return result


static func record_report(archive: Array, candidate: Dictionary, closing: bool) -> void:
	var report: Dictionary = candidate["reports"].back().duplicate(true)
	if closing:
		report["previous_K"] = WeeklyModel.CORE if archive.is_empty() else archive.back()["K"]
	else:
		report["previous_K"] = archive.back()["previous_K"]
	report["resource_rows"] = resource_rows(report, candidate["campaign"]["economy"]["ledger"])
	if closing:
		archive.append(report)
	else:
		archive[archive.size() - 1] = report


static func shape(weekly: Variant) -> bool:
	return weekly is Dictionary and weekly.get("version") == FORMAT \
		and weekly.get("base") is Dictionary and weekly.get("monday") is String \
		and weekly.get("snapshot") is Dictionary and weekly.get("actions") is Array \
		and weekly.get("archive") is Array and weekly["archive"].size() <= weekly["actions"].size()


static func replay(engine: WeeklyCampaign, state: Dictionary, weekly: Variant) -> Dictionary:
	if not shape(weekly):
		return {}
	var current := engine.open(weekly["base"], weekly["monday"])
	if current.is_empty():
		return {}
	var archive: Array = []
	for action: Variant in weekly["actions"]:
		if not action is Dictionary:
			return {}
		var result := engine.apply(current, action)
		if not result["ok"]:
			return {}
		current = result["snapshot"]
		record_report(archive, current, action["kind"] == "week_close")
	var replayed: Dictionary = current["campaign"]
	current.erase("campaign")
	if not same_record(state, replayed) or not same_record(weekly["snapshot"], current) \
			or not same_record(weekly["archive"], archive):
		return {}
	var verified: Dictionary = weekly.duplicate()
	verified["snapshot"] = current
	verified["archive"] = archive
	return {"state": replayed, "weekly": verified}


## JSON erases typed array information and can round a binary real at its last decimal.
## Counts and identifiers are still compared exactly, and loaded state comes from replay.
static func same_record(expected: Variant, loaded: Variant) -> bool:
	if expected is Dictionary and loaded is Dictionary:
		if expected.size() != loaded.size():
			return false
		for key: Variant in expected:
			if not loaded.has(key) or not same_record(expected[key], loaded[key]):
				return false
		return true
	if expected is Array and loaded is Array:
		if expected.size() != loaded.size():
			return false
		for index in expected.size():
			if not same_record(expected[index], loaded[index]):
				return false
		return true
	if expected is float and loaded is float:
		return absf(expected - loaded) <= 1e-12
	return expected == loaded


static func resource_rows(report: Dictionary, ledger: Array) -> Dictionary:
	var rows := {}
	for resource: String in EconomyRules.RESOURCES:
		var row := {}
		for column: String in RESOURCE_COLUMNS:
			row[column] = 0
		row["start"] = report["start"]["resources"][resource]
		row["end"] = report["end"]["resources"][resource]
		rows[resource] = row
	for index in range(report["ledger_start"], ledger.size()):
		var entry: Dictionary = ledger[index]
		var kind: String = entry["kind"]
		for resource: String in EconomyRules.RESOURCES:
			var amount: int = entry["delta"][resource]
			var row: Dictionary = rows[resource]
			row["overflow"] += int(entry.get("overflow", {}).get(resource, 0))
			if amount > 0:
				var passive := kind in ["weekly_passive", "weekly_buildings"] or kind.begins_with("weekly_fortress:")
				row["passive" if passive else "earned"] += amount
			elif amount < 0:
				var bucket: String = {"construction": "building", "capture": "capture", "weekly_damage": "damage"}.get(kind, "other")
				row[bucket] -= amount
	return rows
