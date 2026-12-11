class_name EconomyFixtures
extends RefCounted
## Deterministic, synthetic profiles shared by the sandbox and the balance simulations.

const PROFILES := {
	"ideal": "Полный план", "stable": "Стабильный план", "average": "Средний план",
	"interruptions": "С перерывами", "rest": "Запланированный отдых", "illness": "Болезнь",
	"leave": "Отпуск", "missing": "Нет данных", "pending": "Ожидание подтверждения",
	"flex": "Праздник ханства", "partial": "Частичное питание", "below": "Ниже диапазона",
}


static func event(day: int, profile: String) -> Dictionary:
	var weekday := (day - 1) % 7
	var week := (day - 1) / 7 + 1
	var status := "active"
	var nutrition := "goal"
	var strength := 0
	var cardio := false
	var confirmed := true
	match profile:
		"ideal":
			nutrition = "goal" if weekday == 6 else "protein"
			strength = [0, 30, 50, 65, 85, 100, 100][weekday]
			cardio = weekday == 4
		"stable":
			nutrition = ["goal", "goal", "partial", "goal", "protein", "goal", "partial"][weekday]
			strength = [0, 20, 30, 50, 65, 80, 80][weekday]
			cardio = weekday == 5
		"average", "interruptions":
			nutrition = ["partial", "goal", "incomplete", "partial", "goal", "partial", "missing"][weekday]
			strength = [0, 15, 25, 30, 45, 60, 60][weekday]
			cardio = weekday == 5 and week % 2 == 0
			if profile == "interruptions" and week % 4 in [2, 3] and weekday < 4:
				status = "leave" if week % 4 == 2 else "illness"
		"rest", "illness", "leave", "missing", "pending":
			status = profile
			nutrition = "missing" if profile != "pending" else "pending"
			confirmed = profile not in ["missing", "pending"]
		"flex", "partial":
			nutrition = profile
		"below":
			nutrition = "below_range"
		_:
			status = "missing"
			confirmed = false
	return {
		"id": "synthetic-day-%d" % day, "kind": "development", "at": date_for(day),
		"reason": "Синтетический профиль · " + PROFILES.get(profile, "Нет данных"),
		"synthetic": true, "day": day, "status": status, "nutrition": nutrition,
		"strength_pct": strength, "cardio": cardio, "confirmed": confirmed,
	}


static func date_for(day: int) -> String:
	var base := Time.get_unix_time_from_datetime_string("2027-01-01T12:00:00")
	return Time.get_datetime_string_from_unix_time(base + (day - 1) * 86400) + "Z"
