class_name CampaignPreview
extends Node
## Synthetic presentation snapshots. A prefix of the prepared geography order owns land.

signal changed(previous_count: int, count: int)
signal animation_changed

const STATES := [5, 40, 80, 160]
const DURATION := 1.9
const RECENT_DURATION := 2.0
const RESOURCES := {
	5: [460, 780, 310, 120],
	40: [1280, 2160, 860, 390],
	80: [2980, 3980, 1670, 650],
	160: [6080, 7560, 3640, 1210],
}

var count := 5
var previous_count := 5
var elapsed := DURATION + RECENT_DURATION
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
	elapsed = DURATION + RECENT_DURATION if reduced_motion else 0.0
	changed.emit(previous_count, count)
	animation_changed.emit()


func retreat() -> void:
	var index := STATES.find(count)
	if index > 0:
		set_snapshot(STATES[index - 1])


func set_reduced_motion(enabled: bool) -> void:
	reduced_motion = enabled
	if enabled and (animating() or showing_recent()):
		elapsed = DURATION + RECENT_DURATION
		animation_changed.emit()


func controls(id: String) -> bool:
	return int(_rank.get(id, STATES.back())) < count


func animating() -> bool:
	return elapsed < DURATION


func progress() -> float:
	return clampf(elapsed / DURATION, 0.0, 1.0)


func showing_recent() -> bool:
	return count > previous_count and elapsed >= DURATION and elapsed < DURATION + RECENT_DURATION


func recent_intensity() -> float:
	return 1.0 - smoothstep(DURATION, DURATION + RECENT_DURATION, elapsed)


func cell_phase(index: int) -> float:
	var lower := mini(count, previous_count)
	var offset := float(index - lower) / maxf(absf(count - previous_count), 1.0)
	var delay := offset * 0.36 if count > previous_count else (1.0 - offset) * 0.36
	return smoothstep(delay, delay + 0.62, progress())


func visual_control(id: String) -> float:
	var rank: int = _rank.get(id, STATES.back())
	var owned := rank < count
	if not animating() or owned == (rank < previous_count):
		return float(owned)
	var phase := cell_phase(rank)
	return smoothstep(0.37, 0.90, phase) if owned else 1.0 - smoothstep(0.08, 0.81, phase)


func _process(delta: float) -> void:
	if animating() or showing_recent():
		elapsed = minf(elapsed + delta, DURATION + RECENT_DURATION)
		animation_changed.emit()
