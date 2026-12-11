class_name CampaignPreview
extends Node
## Synthetic presentation snapshots. A prefix of the prepared geography order owns land.

signal changed(previous_count: int, count: int)
signal animation_changed

const STATES := [5, 40, 80, 160]
const DURATION := 1.55
const RESOURCES := {
	5: [460, 780, 310, 120],
	40: [1280, 2160, 860, 390],
	80: [2980, 3980, 1670, 650],
	160: [6080, 7560, 3640, 1210],
}

var count := 5
var previous_count := 5
var elapsed := DURATION
var reduced_motion := false
var _rank: Dictionary = {}


func configure(order: Array[String]) -> void:
	for index in order.size():
		_rank[order[index]] = index


func set_snapshot(next: int) -> void:
	if next not in STATES or next == count:
		return
	previous_count = count
	count = next
	elapsed = DURATION if reduced_motion else 0.0
	changed.emit(previous_count, count)
	animation_changed.emit()


func retreat() -> void:
	var index := STATES.find(count)
	if index > 0:
		set_snapshot(STATES[index - 1])


func set_reduced_motion(enabled: bool) -> void:
	reduced_motion = enabled
	if enabled and animating():
		elapsed = DURATION
		animation_changed.emit()


func controls(id: String) -> bool:
	return int(_rank.get(id, STATES.back())) < count


func animating() -> bool:
	return elapsed < DURATION


func progress() -> float:
	return clampf(elapsed / DURATION, 0.0, 1.0)


func _process(delta: float) -> void:
	if animating():
		elapsed = minf(elapsed + delta, DURATION)
		animation_changed.emit()
