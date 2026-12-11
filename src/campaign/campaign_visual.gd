class_name CampaignVisual
extends Node
## Time-based presentation of an ownership change. State and payments live elsewhere.

signal changed(previous_count: int, count: int)
signal animation_changed

const DURATION := 1.9
const RECENT_DURATION := 2.0

var count := 0
var previous_count := 0
var elapsed := DURATION + RECENT_DURATION
var duration := 0.95
var reduced_motion := false
var owned: Dictionary = {}
var before: Dictionary = {}
var common: Dictionary = {}
var difference: Array[String] = []
var _animation_index: Dictionary = {}


func reset(ids: Array) -> void:
	owned = _ownership_set(ids)
	before = owned
	common = owned
	count = owned.size()
	previous_count = count
	difference.clear()
	_animation_index.clear()
	elapsed = duration + RECENT_DURATION
	changed.emit(count, count)
	animation_changed.emit()


func present(ids: Array, affected: Array) -> void:
	var next := _ownership_set(ids)
	before = owned
	owned = next
	previous_count = count
	count = owned.size()
	common = {}
	for id in before:
		if owned.has(id):
			common[id] = true
	difference.assign(affected)
	_animation_index.clear()
	for index in difference.size():
		_animation_index[difference[index]] = index
	elapsed = duration + RECENT_DURATION if reduced_motion else 0.0
	changed.emit(previous_count, count)
	animation_changed.emit()


func set_reduced_motion(enabled: bool) -> void:
	reduced_motion = enabled
	if enabled and (animating() or showing_recent()):
		elapsed = duration + RECENT_DURATION
		animation_changed.emit()


func controls(id: String) -> bool:
	return owned.has(id)


func animating() -> bool:
	return elapsed < duration


func progress() -> float:
	return clampf(elapsed / duration, 0.0, 1.0)


func showing_recent() -> bool:
	return count > previous_count and elapsed >= duration and elapsed < duration + RECENT_DURATION


func recent_intensity() -> float:
	return 1.0 - smoothstep(duration, duration + RECENT_DURATION, elapsed)


func phase_for(id: String) -> float:
	var offset := float(_animation_index.get(id, 0)) / maxf(difference.size(), 1.0)
	return smoothstep(offset * 0.36, offset * 0.36 + 0.62, progress())


func visual_control(id: String) -> float:
	var controlled := controls(id)
	if not animating() or controlled == before.has(id):
		return float(controlled)
	var phase := phase_for(id)
	return smoothstep(0.37, 0.90, phase) if controlled else 1.0 - smoothstep(0.08, 0.81, phase)


func _process(delta: float) -> void:
	if animating() or showing_recent():
		elapsed = minf(elapsed + delta, duration + RECENT_DURATION)
		animation_changed.emit()


static func _ownership_set(ids: Array) -> Dictionary:
	var result := {}
	for id: String in ids:
		result[id] = true
	return result
