class_name WeeklyModel
extends RefCounted
## Owner formulas over supplied synthetic scores. Classification of source data is separate.

const WINDOW := 12
const CORE := 5
const MAP_SIZE := 160
const DAILY_TARGET := 2100
const WEEKLY_THRESHOLD := 16170
const FLEX_THRESHOLD := 5000
const FLEX_INTERVAL := 10
const GROUP_PLAN := {"back":12, "chest":12, "legs":13, "shoulders":6, "biceps":4, "triceps":5, "abs":6}
const DAY_SECONDS := 86400


static func evaluate(days: Array, training: Variant, sets: Variant, first_day: int, next_flex: int,
		threshold_exceeded: Variant = null) -> Dictionary:
	var supplied := threshold_exceeded is bool
	if days.size() != 7 or not _score(training) or not sets is Dictionary or sets.size() != GROUP_PLAN.size():
		return {}
	var counted := 0
	for group: String in GROUP_PLAN:
		if not TerritoryCampaign.bounded_integer(sets.get(group), 0, 10000):
			return {}
		counted += mini(int(sets[group]), GROUP_PLAN[group])
	var scored: Array[float] = []
	var report_days: Array[Dictionary] = []
	var calories := 0
	var damage := maxf(0.0, -float(training))
	var bad := false
	var last_flex := -1
	for index in days.size():
		var day: Variant = days[index]
		if not day is Dictionary or not day.get("flex") is bool:
			return {}
		if supplied and (not day.get("neutral") is bool or (day["neutral"] and not day["flex"])):
			return {}
		if not supplied and (not TerritoryCampaign.bounded_integer(day.get("calories"), 0, 1000000) \
				or not TerritoryCampaign.bounded_integer(day.get("protein_g"), 0, 1000000)):
			return {}
		var date_index := first_day + index
		var entry := {"date":date(date_index), "calories":null if supplied else int(day["calories"]),
			"protein_g":null if supplied else int(day["protein_g"]), "flex": bool(day["flex"]), "score":null}
		if day["flex"]:
			if date_index < next_flex:
				return {}
			next_flex = date_index + FLEX_INTERVAL
			last_flex = date_index
		# A flex day above the threshold is evaluated as an ordinary bad day.
		var neutral: bool = day["neutral"] if supplied else day["flex"] and day["calories"] <= FLEX_THRESHOLD
		if neutral:
			calories += DAILY_TARGET
		else:
			var score: Variant = day.get("score")
			if not _score(score) or (day["flex"] and score >= 0):
				return {}
			entry["score"] = float(score)
			scored.append(float(score))
			if not supplied:
				calories += int(day["calories"])
			damage += maxf(0.0, -float(score))
			bad = bad or score < 0.0
		report_days.append(entry)
	var nutrition := mean(scored)
	return {"N":nutrition, "T":float(training), "Q":0.5 * (nutrition + float(training)), "D":damage,
		"bad":bad or (threshold_exceeded if supplied else calories > WEEKLY_THRESHOLD), "nutrition_days":report_days,
		"weekly_calories":null if supplied else calories, "evaluated_days":scored.size(), "validated_sets":sets.duplicate(),
		"volume":float(counted) / 58.0, "cardio":false, "next_flex_day":next_flex,
		"last_flex_day":last_flex}


static func rated_limit(rolling: float) -> int:
	var ratio := clampf(rolling / 0.90, 0.0, 1.0)
	return _floor(CORE + (MAP_SIZE - CORE) * ratio * ratio)


static func quota(nutrition: float, training: float, bad: bool) -> int:
	return 0 if bad else _floor(20.0 * maxf(0.0, minf(nutrition, training)))


static func retained(damage: float) -> float:
	return maxf(0.5, 1.0 - 0.10 * damage)


static func damage_losses(holdings: int, damage: float) -> int:
	var peripheral := maxi(0, holdings - CORE)
	return mini(_floor(0.12 * damage * peripheral + 0.5), peripheral / 2)


static func over_limit_losses(holdings: int, limit: int) -> int:
	return (maxi(0, holdings - limit) + 1) / 2


static func whole_units(value: float) -> int:
	return _floor(value)


static func mean(values: Array) -> float:
	var sum := 0.0
	for value in values:
		sum += float(value)
	return sum / values.size() if not values.is_empty() else 0.0


static func date(day: int) -> String:
	return Time.get_date_string_from_unix_time(day * DAY_SECONDS)


static func _score(value: Variant) -> bool:
	return (value is int or value is float) and is_finite(float(value)) and value >= -1.0 and value <= 1.0


static func _floor(value: float) -> int:
	# Stabilize exact integer boundaries from the decimal scores represented as floats.
	var integer := roundf(value)
	return int(integer) if absf(value - integer) <= 0.000000001 else floori(value)
