class_name WeeklyFixtures
extends RefCounted

const LABELS := ["Рост владений", "Нейтральная неделя", "Территориальные потери", "Гибкий день"]


static func close(period: Dictionary, profile: int, id: String) -> Dictionary:
	var adverse := profile == 2
	var days: Array = []
	for index in 7:
		days.append({"score": -0.5 if adverse and index < 5 else 1.0,
			"calories": 2100, "protein_g": 120, "flex": profile == 3 and index == 6})
	return {"kind": "week_close", "id": id, "week": period["week"], "monday": period["starts_on"],
		"synthetic": true, "status": "frozen" if profile == 1 else "active",
		"days": days, "training_score": -0.5 if adverse else 1.0,
		"validated_sets": WeeklyModel.GROUP_PLAN.duplicate(), "cardio": not adverse}
